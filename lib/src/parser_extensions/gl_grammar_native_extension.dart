import 'dart:convert';
import 'dart:io';

import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_argument.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_queries.dart';
import 'package:graphlink/src/model/gl_store_dialect.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_aggregate_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_native_write_types_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';

enum GLNativeCommand {
  find,
  aggregate,
  distinct,
  count,
  update,
  delete,
  findAndModify;

  bool get isWrite => this == update || this == delete || this == findAndModify;
}

/// A data operation whose command is written in the schema. [template] is the command with its slots as `glSlot` nodes.
class GLNativeOperation {
  final GLNativeCommand command;
  final Map<String, Object?> template;

  /// The built mutation whose result a write returns; null for a read.
  final GLOperationKind? writesAs;

  /// The arguments that sit where MongoDB reads an expression: the binder wraps their value in `$literal`.
  final Set<String> expressionSlots;

  /// The tag an argument is written with when a field of another number type takes it (an `Int` written to a `Long`).
  final Map<String, GLStoreTag> slotTags;

  const GLNativeOperation(this.command, this.template,
      {this.writesAs, this.expressionSlots = const {}, this.slotTags = const {}});

  GLStoreTag? tagOf(GLArgumentDefinition argument) => slotTags[argument.token.replaceFirst(r'$', '')];

  bool get returnsDocuments =>
      command == GLNativeCommand.find ||
      command == GLNativeCommand.aggregate ||
      command == GLNativeCommand.findAndModify;

  /// The key holding the one statement of an `update` or `delete`.
  String? get statementKey => _statementKeys[command];

  /// Where the filter and the update of a write are: in its statement, or in the command itself.
  Map<String, Object?> get statement =>
      statementKey == null ? template : (template[statementKey] as List).single as Map<String, Object?>;

  String get filterKey => command == GLNativeCommand.findAndModify ? 'query' : 'q';

  /// Null when the command changes no document: a delete, or a findAndModify that removes.
  String? get updateKey {
    if (command == GLNativeCommand.update) return 'u';
    return command == GLNativeCommand.findAndModify && template['remove'] != true ? 'update' : null;
  }
}

const _statementKeys = {GLNativeCommand.update: 'updates', GLNativeCommand.delete: 'deletes'};

const _statementAllowedKeys = {
  GLNativeCommand.update: {'q', 'u', 'multi', 'upsert', 'arrayFilters'},
  GLNativeCommand.delete: {'q', 'limit'},
};

const _booleanFlags = ['multi', 'upsert', 'remove', 'new'];

const _expressionStages = {
  r'$set', r'$addFields', r'$project', r'$replaceRoot', r'$replaceWith', r'$redact', r'$group', r'$sortByCount',
};

const _valueStages = {r'$match', r'$sort', r'$limit', r'$skip', r'$sample', r'$densify'};

const _nameStages = {r'$count', r'$unwind', r'$unset'};

const _codePlaces = {
  r'$function': {'body'},
  r'$accumulator': {'init', 'accumulate', 'merge', 'finalize'},
};

class _NullableStep {
  final String label;
  final GLType type;

  const _NullableStep(this.label, this.type);
}

const _insertingOperators = {
  r'$set', r'$setOnInsert', r'$push', r'$addToSet', r'$inc', r'$min', r'$max', r'$mul', r'$currentDate',
};

const _replacingStages = {r'$replaceRoot', r'$replaceWith', r'$project'};

const _allowedKeys = {
  GLNativeCommand.find: {'find', 'filter', 'sort', 'projection', 'limit', 'skip'},
  GLNativeCommand.aggregate: {'aggregate', 'pipeline', 'cursor', 'allowDiskUse'},
  GLNativeCommand.distinct: {'distinct', 'key', 'query'},
  GLNativeCommand.count: {'count', 'query', 'limit', 'skip'},
  GLNativeCommand.update: {'update', 'updates'},
  GLNativeCommand.delete: {'delete', 'deletes'},
  GLNativeCommand.findAndModify: {
    'findAndModify', 'query', 'sort', 'update', 'remove', 'new', 'upsert', 'fields', 'arrayFilters',
  },
};

const _renamedTags = {
  r'$oid': r'$glOid',
  r'$date': r'$glDate',
  r'$numberDecimal': r'$glDecimal',
  r'$numberLong': r'$glLong',
  r'$numberInt': r'$glInt',
  r'$numberDouble': r'$glDouble',
};

const _unsupportedTags = {
  r'$binary', r'$regularExpression', r'$timestamp', r'$minKey',
  r'$maxKey', r'$code', r'$uuid',
};

const _writingStages = {r'$out', r'$merge'};

extension GLGrammarNativeExtension on GLParser {
  bool isNative(GLField field) {
    final directive = field.getDirectiveByName(glData);
    return directive != null &&
        (directive.getArgValue(glDataNativeArg) != null || directive.getArgValue(glDataNativeFileArg) != null);
  }

  Iterable<GLField> get _nativeFields => [
        for (final type in [GLQueryType.query, GLQueryType.mutation])
          ...?types[schema.getByQueryType(type)]?.fields.where(isNative)
      ];

  /// The non-entity object types the native fields return: they are stored types too.
  Set<GLTypeDefinition> get nativeResultTypes => {
        ...aggregateResultTypes,
        for (final field in _nativeFields)
          if (types[field.type.firstType.token] != null &&
              !glWriteResultTypes.contains(field.type.firstType.token) &&
              !isEntity(types[field.type.firstType.token]!))
            types[field.type.firstType.token]!
      };

  /// The inputs native writes take, and the ones nested in them.
  Set<GLInputDefinition> get nativeWriteInputs {
    final found = <GLInputDefinition>{};
    final pending = <GLField>[];
    void add(String name) {
      final input = inputs[name];
      if (input != null && found.add(input)) pending.addAll(input.fields);
    }

    for (final field in types[schema.getByQueryType(GLQueryType.mutation)]?.fields.where(isNative) ?? const <GLField>[]) {
      for (final argument in field.arguments) {
        add(argument.type.firstType.token);
      }
    }
    while (pending.isNotEmpty) {
      add(pending.removeLast().type.firstType.token);
    }
    return found;
  }

  /// The enums native operations take, which are written in their stored form.
  Set<GLEnumDefinition> get nativeArgumentEnums => {
        for (final field in _nativeFields)
          for (final argument in field.arguments)
            if (enums[argument.type.firstType.token] != null) enums[argument.type.firstType.token]!
      };

  GLNativeOperation nativeOperationOf(GLField field, String path, GLTypeDefinition entity, {required bool query}) {
    Never fail(String message) => throw ParseException('$path: $message', info: field.name);

    final template = _templateOf(field, fail);
    final command = _commandOf(template, fail);
    if (command.isWrite && query) fail("'${command.name}' writes: declare it on Mutation");
    if (!command.isWrite && !query) fail("'${command.name}' reads: declare it on Query");
    if (!command.isWrite && field.hasDirective(glAllowEmptyFilter)) {
      fail('$glAllowEmptyFilter does not apply to a native read');
    }
    final collection = template[command.name];
    if (collection != collectionNameOf(entity)) {
      fail("the command ${command.isWrite ? 'writes' : 'reads'} '$collection', and ${entity.token} is stored in "
          "'${collectionNameOf(entity)}'");
    }
    if (command == GLNativeCommand.distinct && _hasSlot(template['key'])) {
      fail('an argument cannot name a field or a collection (distinct.key); write it in the command');
    }
    final slots = <String>{};
    _collectSlots(template, slots, fail);
    if (command.isWrite) {
      _checkWrite(field, command, template, fail);
      final statement = _statementKeys[command] == null ? template : (template[_statementKeys[command]] as List).single as Map<String, Object?>;
      if (command != GLNativeCommand.delete && statement['upsert'] == true) {
        _requireInsertableNative(field, entity, command, statement, fail);
      }
    }
    final names = {for (final argument in field.arguments) _nameOf(argument)};
    final roots = {for (final slot in slots) slot.split('.').first};
    final stored = <String, String>{};
    for (final slot in slots) {
      if (!names.contains(slot.split('.').first)) fail("the slot '$slot' is not an argument of the field");
      stored[slot] = _storedSlot(field, slot, fail);
    }
    for (final argument in field.arguments) {
      _checkArgument(argument, command, fail);
      if (!roots.contains(_nameOf(argument))) fail("the argument '${_nameOf(argument)}' is not used by any slot");
    }
    final writesAs = _checkResult(field, command, template, fail);
    final projection = template[command == GLNativeCommand.findAndModify ? 'fields' : 'projection'];
    if ((command == GLNativeCommand.find || command == GLNativeCommand.findAndModify) && projection is Map) {
      _checkProjection(field, entity, projection, fail);
    }
    var written = template;
    var slotTags = const <String, GLStoreTag>{};
    if (command.isWrite && command != GLNativeCommand.delete) {
      final update = _updateOf(command, template);
      slotTags = requireReadableNativeWrite(field, entity, update, fail);
      if (update != null) written = _withStatementKey(command, template, _updateKey(command), tagNumberLiterals(field, entity, update));
      final statement = _statementOf(command, template);
      if (statement['upsert'] == true) {
        final filterKey = command == GLNativeCommand.findAndModify ? 'query' : 'q';
        written = _withStatementKey(command, written, filterKey, tagUpsertFilter(field, entity, statement[filterKey]));
      }
    }
    final expressionSlots = <String>{};
    final marked = _markExpressions(field, written, command, expressionSlots, fail) as Map<String, Object?>;
    return GLNativeOperation(command, _renameSlots(marked, stored) as Map<String, Object?>,
        writesAs: writesAs,
        expressionSlots: {for (final slot in expressionSlots) stored[slot] ?? slot},
        slotTags: slotTags);
  }

  Map<String, Object?> _statementOf(GLNativeCommand command, Map<String, Object?> template) =>
      _statementKeys[command] == null ? template : (template[_statementKeys[command]] as List).single as Map<String, Object?>;

  String _updateKey(GLNativeCommand command) => command == GLNativeCommand.findAndModify ? 'update' : 'u';

  Object? _updateOf(GLNativeCommand command, Map<String, Object?> template) =>
      _statementOf(command, template)[_updateKey(command)];

  Map<String, Object?> _withStatementKey(GLNativeCommand command, Map<String, Object?> template, String key, Object? value) {
    final statements = _statementKeys[command];
    if (statements == null) return {...template, key: value};
    final statement = (template[statements] as List).single as Map<String, Object?>;
    return {
      ...template,
      statements: [
        {...statement, key: value}
      ]
    };
  }

  /// The binder reads a dotted slot in the stored form of its argument, so the slot is written with stored names.
  String _storedSlot(GLField field, String slot, Never Function(String) fail) {
    final parts = slot.split('.');
    if (parts.length == 1) return slot;
    var type = field.arguments.firstWhere((a) => _nameOf(a) == parts.first).type;
    var label = parts.first;
    final result = [parts.first];
    for (final part in parts.skip(1)) {
      final input = type.isList ? null : inputs[type.firstType.token];
      if (input == null) fail("the slot '$slot': '$label' is not an input object");
      final matches = input.fields.where((f) => f.name.token == part);
      if (matches.isEmpty) fail("the slot '$slot': ${input.token} has no field '$part'");
      type = matches.first.type;
      label = part;
      result.add(storedNameOf(matches.first));
    }
    return result.join('.');
  }

  Object? _renameSlots(Object? node, Map<String, String> stored) {
    if (node is Map) {
      if (node.containsKey(glSlotKey)) return {...node, glSlotKey: stored[node[glSlotKey]] ?? node[glSlotKey]};
      return {for (final entry in node.entries) entry.key as String: _renameSlots(entry.value, stored)};
    }
    if (node is List) return [for (final element in node) _renameSlots(element, stored)];
    return node;
  }

  /// Marks the slots in an expression place, where a string starting with `$` would be read as a field path.
  /// A slot in a stage the table does not know is refused; a nullable one inside a list of an expression too.
  Object? _markExpressions(
      GLField field, Map<String, Object?> template, GLNativeCommand command, Set<String> found, Never Function(String) fail) {
    Object? walk(Object? node, {required bool expression, bool inList = false}) {
      if (node is Map) {
        if (node.length == 1 && node.containsKey(glSlotKey)) {
          if (!expression) return node;
          final slot = node[glSlotKey] as String;
          if (inList) _requireNonNull(field, slot, fail);
          found.add(slot);
          return {...node, glLiteralKey: true};
        }
        for (final entry in node.entries) {
          final key = entry.key as String;
          final value = entry.value;
          if (key == r'$where' && _hasSlot(value)) {
            fail('an argument cannot be code (\$where); write the code in the command');
          }
          if (_codePlaces.containsKey(key) && value is Map) {
            for (final part in _codePlaces[key]!) {
              if (_hasSlot(value[part])) fail('an argument cannot be code ($key.$part); write the code in the command');
            }
          }
        }
        return {
          for (final entry in node.entries)
            entry.key as String: walk(entry.value, expression: expression || entry.key == r'$expr', inList: inList)
        };
      }
      if (node is List) return [for (final element in node) walk(element, expression: expression, inList: expression)];
      return node;
    }

    late final Object? Function(Object?) pipeline;

    Never failName(String place) => fail('an argument cannot name a field or a collection ($place); write it in the command');

    Object? keyed(String stage, Object? value,
        {Set<String> expressions = const {}, Set<String> pipelines = const {}, Set<String> names = const {}}) {
      if (value is! Map || _isSlot(value)) {
        if (names.isNotEmpty && _hasSlot(value)) failName(stage);
        return walk(value, expression: false);
      }
      return {
        for (final entry in value.entries)
          entry.key as String: names.contains(entry.key)
              ? (_hasSlot(entry.value) ? failName('$stage.${entry.key}') : entry.value)
              : pipelines.contains(entry.key)
                  ? pipeline(entry.value)
                  : walk(entry.value, expression: expressions.contains(entry.key))
      };
    }

    Object? windowOutput(Object? value) {
      if (value is! Map || _isSlot(value)) return walk(value, expression: true);
      return {
        for (final entry in value.entries)
          entry.key as String: entry.value is Map && !_isSlot(entry.value)
              ? {
                  for (final part in (entry.value as Map).entries)
                    part.key as String: walk(part.value, expression: part.key != 'window')
                }
              : walk(entry.value, expression: true)
      };
    }

    Object? stageValue(String stage, Object? value) {
      if (_expressionStages.contains(stage)) return walk(value, expression: true);
      switch (stage) {
        case r'$bucket':
        case r'$bucketAuto':
          return keyed(stage, value, expressions: {'groupBy', 'output'});
        case r'$facet':
          if (value is! Map || _isSlot(value)) return value;
          return {for (final entry in value.entries) entry.key as String: pipeline(entry.value)};
        case r'$lookup':
          return keyed(stage, value, expressions: {'let'}, pipelines: {'pipeline'}, names: {'from', 'localField', 'foreignField', 'as'});
        case r'$unionWith':
          return keyed(stage, value, pipelines: {'pipeline'}, names: {'coll'});
        case r'$setWindowFields':
          if (value is! Map || _isSlot(value)) return walk(value, expression: false);
          return {
            for (final entry in value.entries)
              entry.key as String: entry.key == 'output'
                  ? windowOutput(entry.value)
                  : walk(entry.value, expression: entry.key == 'partitionBy')
          };
        case r'$graphLookup':
          return keyed(stage, value,
              expressions: {'startWith'},
              names: {'from', 'connectFromField', 'connectToField', 'as', 'depthField'});
        case r'$fill':
          if (value is! Map || _isSlot(value) || value['output'] is! Map) return walk(value, expression: false);
          return {
            ...value,
            'output': {
              for (final entry in (value['output'] as Map).entries)
                entry.key as String: keyed(stage, entry.value, expressions: {'value'})
            }
          };
      }
      if (_nameStages.contains(stage)) return _hasSlot(value) ? failName(stage) : value;
      if (_valueStages.contains(stage)) return walk(value, expression: false);
      if (_hasSlot(value)) fail('an argument in $stage is not supported, write the value in the command');
      return value;
    }

    Object? stage(Object? node) {
      if (node is! Map || _isSlot(node)) return node;
      return {for (final entry in node.entries) entry.key as String: stageValue(entry.key as String, entry.value)};
    }

    pipeline = (node) => node is List ? [for (final one in node) stage(one)] : node;

    final marked = {...template};
    final statement = _statementKeys[command];
    for (final key in template.keys) {
      final value = template[key];
      if (key == 'pipeline' && command == GLNativeCommand.aggregate) {
        marked[key] = pipeline(value);
      } else if (key == 'update' && command == GLNativeCommand.findAndModify && value is List) {
        marked[key] = pipeline(value);
      } else if (key == statement) {
        marked[key] = [
          for (final one in value as List)
            {
              for (final entry in (one as Map).entries)
                entry.key as String: entry.key == 'u' && entry.value is List
                    ? pipeline(entry.value)
                    : walk(entry.value, expression: false)
            }
        ];
      } else {
        marked[key] = walk(value, expression: false);
      }
    }
    return marked;
  }

  bool _hasSlot(Object? node) {
    if (node is Map) return node.containsKey(glSlotKey) || node.values.any(_hasSlot);
    return node is List && node.any(_hasSlot);
  }

  /// The first step of [slot] (an argument, then fields of its input) whose type is nullable.
  _NullableStep? _nullableStep(GLField field, String slot) {
    final parts = slot.split('.');
    var type = field.arguments.firstWhere((a) => _nameOf(a) == parts.first).type;
    for (var i = 0; i < parts.length; i++) {
      if (i > 0) {
        final fields = inputs[type.firstType.token]?.fields ?? const <GLField>[];
        final next = fields.where((f) => f.name.token == parts[i]);
        if (next.isEmpty) return null;
        type = next.first.type;
      }
      if (type.nullable) return _NullableStep(i == 0 ? parts.first : slot, type);
    }
    return null;
  }

  /// A slot inside a list of an expression: null would remove it and move the values after it.
  void _requireNonNull(GLField field, String slot, Never Function(String) fail) {
    final nullable = _nullableStep(field, slot);
    if (nullable == null) return;
    fail('${nullable.label} is nullable and sits inside a list of an expression, where null would remove it and move '
        'the values after it; declare it non-null (${nullable.type.token}!)');
  }

  /// An upsert that finds nothing inserts what the update writes and the query's equalities: every required field needs one.
  void _requireInsertableNative(GLField field, GLTypeDefinition entity, GLNativeCommand command,
      Map<String, Object?> statement, Never Function(String) fail) {
    final written = <String>{};
    bool given(Object? value) {
      if (value == null) return false;
      if (value is Map && value.length == 1 && value.containsKey(glSlotKey)) {
        return _nullableStep(field, value[glSlotKey] as String) == null;
      }
      return true;
    }

    bool equality(Object? value) {
      if (value is Map && !_isSlot(value) && value.keys.any((k) => (k as String).startsWith(r'$'))) {
        if (value.containsKey(r'$eq')) return equality(value[r'$eq']);
        return value.keys.every((k) => const {r'$glOid', r'$glDate', r'$glDecimal', r'$glLong', r'$glInt', r'$glDouble'}.contains(k));
      }
      return given(value);
    }

    void addEqualities(Object? query) {
      if (query is! Map || _isSlot(query)) return;
      for (final entry in query.entries) {
        final key = entry.key as String;
        if (key == r'$and' && entry.value is List) {
          (entry.value as List).forEach(addEqualities);
        } else if (!key.startsWith(r'$') && equality(entry.value)) {
          written.add(key);
        }
      }
    }

    addEqualities(statement[command == GLNativeCommand.findAndModify ? 'query' : 'q']);
    final update = statement[command == GLNativeCommand.findAndModify ? 'update' : 'u'];
    void addKeys(Object? keys) {
      if (keys is Map && _isSlot(keys)) {
        final slotType = !(keys[glSlotKey] as String).contains('.') && _nullableStep(field, keys[glSlotKey] as String) == null
            ? field.arguments.where((a) => _nameOf(a) == (keys[glSlotKey] as String).split('.').first)
            : const <GLArgumentDefinition>[];
        final input = slotType.isEmpty ? null : inputs[slotType.first.type.firstType.token];
        for (final inputField in input?.fields ?? const <GLField>[]) {
          if (!inputField.type.nullable) written.add(storedNameOf(inputField));
        }
        return;
      }
      if (keys is! Map) return;
      for (final entry in keys.entries) {
        if (given(entry.value)) written.add(entry.key as String);
      }
    }

    if (update is List) {
      for (final stage in update) {
        if (stage is! Map || _isSlot(stage)) continue;
        for (final entry in stage.entries) {
          if (entry.key == r'$set' || entry.key == r'$addFields') {
            addKeys(entry.value);
          } else {
            fail("cannot tell what an upsert inserts: '${entry.key}' in a pipeline update; use \$set");
          }
        }
      }
    } else if (update is Map) {
      for (final entry in update.entries) {
        if (_insertingOperators.contains(entry.key)) addKeys(entry.value);
      }
    }

    bool covered(String path) => written.any((key) => key == path || path.startsWith('$key.'));
    bool partial(String path) => written.any((key) => key.startsWith('$path.'));

    void need(GLTypeDefinition type, String sub, String columns) {
      for (final stored in storedFieldsOf(type)) {
        final prefix = columnsPrefixOf(stored);
        final target = types[stored.type.firstType.token];
        if (prefix != null) {
          if (!stored.type.nullable) need(target!, sub, '$columns$prefix');
          continue;
        }
        final path = '$sub$columns${storedNameOf(stored)}';
        if (stored.type.nullable || path == mongoIdName || covered(path)) continue;
        if (target != null && !stored.type.isList && partial(path)) {
          need(target, '$path.', '');
          continue;
        }
        fail('an upsert can insert, and ${type.token}.${stored.name.token} (stored as $path) is required: write it in '
            'the update with a non-null value, or put it in the query');
      }
    }

    need(entity, '', '');
  }

  void _checkWrite(GLField field, GLNativeCommand command, Map<String, Object?> template, Never Function(String) fail) {
    var statement = template;
    final statementKey = _statementKeys[command];
    if (statementKey != null) {
      final statements = template[statementKey];
      if (statements is! List || statements.length != 1 || statements.single is! Map || _isSlot(statements.single)) {
        fail("'$statementKey' holds exactly one statement: [ { ... } ]");
      }
      statement = statements.single as Map<String, Object?>;
      final allowed = _statementAllowedKeys[command]!;
      for (final key in statement.keys) {
        if (!allowed.contains(key)) {
          fail("'$key' is not supported in a ${command.name} statement yet (supported: ${allowed.join(', ')})");
        }
      }
      for (final key in ['q', command == GLNativeCommand.update ? 'u' : 'limit']) {
        if (!statement.containsKey(key)) fail("a ${command.name} statement needs '$key'");
      }
    }
    for (final flag in _booleanFlags) {
      if (statement.containsKey(flag) && statement[flag] is! bool) fail("'$flag' is written out as true or false");
    }
    if (command == GLNativeCommand.delete && statement['limit'] != 0 && statement['limit'] != 1) {
      fail("'limit' is 0 or 1, written out: it decides whether one or every match is deleted");
    }
    if (command == GLNativeCommand.findAndModify && template.containsKey('update') == (template['remove'] == true)) {
      fail("a findAndModify has 'update' or \"remove\": true, exactly one");
    }
    final updateKey = command == GLNativeCommand.update ? 'u' : 'update';
    if (command != GLNativeCommand.delete && statement.containsKey(updateKey)) {
      _rejectReplacement(updateKey, statement[updateKey], fail);
    }
    final filterKey = command == GLNativeCommand.findAndModify ? 'query' : 'q';
    final filter = statement[filterKey];
    final empty = filter == null || (filter is Map && filter.isEmpty);
    if (empty && !field.hasDirective(glAllowEmptyFilter)) {
      fail("the filter is empty, so '${command.name}' matches every document: write '$filterKey', or mark the field "
          '$glAllowEmptyFilter');
    }
  }

  bool _isSlot(Object? node) => node is Map && node.containsKey(glSlotKey);

  void _checkTagContent(String key, Object? value, Never Function(String) fail) {
    if (value is Map && value.containsKey(glSlotKey)) return;
    const number = r'^[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?$';
    final text = value is String ? value : null;
    if (key == r'$glLong' && !_isWholeText(value, '-9223372036854775808', '9223372036854775807')) {
      fail('\$glLong takes a whole number between -9223372036854775808 and 9223372036854775807, written as a string');
    }
    if (key == r'$glInt' && !_isWholeText(value, '-2147483648', '2147483647')) {
      fail('\$glInt takes a whole number between -2147483648 and 2147483647, written as a string');
    }
    if (key == r'$glDouble' && !(text != null && RegExp(number).hasMatch(text) && double.parse(text).isFinite)) {
      fail('\$glDouble takes a finite number, written as a string');
    }
    if (key == r'$glDecimal' && !(text != null && RegExp(number).hasMatch(text))) {
      fail('\$glDecimal takes a decimal number, written as a string');
    }
    if (key == r'$glDecimal' && !_fitsDecimal128(text!)) {
      fail('\$glDecimal "$text" does not fit a 128-bit decimal (34 digits)');
    }
    if (key == r'$glOid' && !(text != null && RegExp(r'^[0-9a-fA-F]{24}$').hasMatch(text))) {
      fail('\$glOid takes 24 hexadecimal digits, written as a string');
    }
    if (key == r'$glDate' && !_isStoredDate(value)) {
      fail('\$glDate takes a date as RFC 3339 in upper case with an offset (Z or +hh:mm) and milliseconds at most, '
          'in the calendar, written as a string, or a {"\$glLong": "<milliseconds>"} within the years 0000 to 9999');
    }
  }

  bool _isWholeText(Object? value, String min, String max) {
    final number = value is String && RegExp(r'^-?\d+$').hasMatch(value) ? BigInt.parse(value) : null;
    return number != null && number >= BigInt.parse(min) && number <= BigInt.parse(max);
  }

  void _rejectReplacement(String key, Object? update, Never Function(String) fail) {
    Never replaces(String why) => fail("'$key' would replace the whole document ($why): use operators such as \$set");
    if (update is List) {
      for (final stage in update) {
        if (stage is! Map || _isSlot(stage)) replaces('a stage is written out as an object');
        for (final name in stage.keys) {
          if (_replacingStages.contains(name)) replaces("'$name'");
        }
      }
      return;
    }
    if (update is! Map || _isSlot(update)) replaces('it is an update document or a pipeline, written out');
    for (final name in update.keys) {
      if (!(name as String).startsWith(r'$')) replaces("'$name' is not an operator");
    }
  }

  String _nameOf(GLArgumentDefinition argument) => argument.token.replaceFirst(r'$', '');

  Map<String, Object?> _templateOf(GLField field, Never Function(String) fail) {
    final directive = field.getDirectiveByName(glData)!;
    final inline = directive.getArgValueAsString(glDataNativeArg);
    final file = directive.getArgValueAsString(glDataNativeFileArg);
    if (inline != null && file != null) fail('give $glDataNativeArg or $glDataNativeFileArg, not both');
    var text = inline;
    if (file != null) {
      final declaring = field.name.fileName;
      final base = declaring == null ? '' : File(declaring).parent.path;
      final target = File(base.isEmpty || file.startsWith('/') ? file : '$base/$file');
      if (!target.existsSync()) fail("$glDataNativeFileArg '${target.path}' cannot be read");
      text = target.readAsStringSync();
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(text!);
    } on FormatException catch (e) {
      fail('the native command is not valid JSON: ${e.message}');
    }
    if (decoded is! Map) fail('the native command must be a JSON object');
    return _withSlots(decoded) as Map<String, Object?>;
  }

  /// A node that is only `{"$gl": name}` stays as it is; the others are copied.
  Object? _withSlots(Object? node) {
    final instant = node is Map ? _dateOfMilliseconds(node) : null;
    if (instant != null) return {r'$glDate': instant};
    if (node is Map) return {for (final entry in node.entries) entry.key as String: _withSlots(entry.value)};
    if (node is List) return [for (final element in node) _withSlots(element)];
    return node;
  }

  static const _firstMillisecond = -62135596800000;
  static const _lastMillisecond = 253402300799999;

  /// `{"$glDate": {"$glLong": "<ms>"}}` as the date text every adapter reads; null for anything else.
  String? _dateOfMilliseconds(Map node) {
    final content = node[r'$glDate'];
    if (node.length != 1 || content is! Map || content.length != 1) return null;
    final text = content[r'$glLong'];
    if (text is! String || !RegExp(r'^-?\d+$').hasMatch(text)) return null;
    final milliseconds = BigInt.parse(text);
    if (milliseconds < BigInt.from(_firstMillisecond) || milliseconds > BigInt.from(_lastMillisecond)) return null;
    final date = DateTime.fromMillisecondsSinceEpoch(milliseconds.toInt(), isUtc: true);
    String pad(int value, int width) => value.toString().padLeft(width, '0');
    final fraction = date.millisecond == 0 ? '' : '.${pad(date.millisecond, 3)}';
    return '${pad(date.year, 4)}-${pad(date.month, 2)}-${pad(date.day, 2)}T'
        '${pad(date.hour, 2)}:${pad(date.minute, 2)}:${pad(date.second, 2)}${fraction}Z';
  }

  bool _isStoredDate(Object? value) {
    final parts = value is String
        ? RegExp(r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(\.\d{1,3})?(Z|[+-](\d{2}):(\d{2}))$').firstMatch(value)
        : null;
    if (parts == null) return false;
    int at(int group) => int.parse(parts[group]!);
    final year = at(1), month = at(2), day = at(3);
    final leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
    final lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
    if (year < 1 || month < 1 || month > 12 || day < 1 || day > lengths[month - 1]) return false;
    if (at(4) > 23 || at(5) > 59 || at(6) > 59) return false;
    if (parts[9] != null && (at(9) > 23 || at(10) > 59)) return false;
    final first = year == 1 && month == 1 && day == 1;
    final last = year == 9999 && month == 12 && day == 31;
    if (!first && !last) return true;
    final sign = parts[8]!.startsWith('-') ? -1 : 1;
    final offset = parts[9] == null ? 0 : sign * (at(9) * 60 + at(10));
    final utcMinutes = at(4) * 60 + at(5) - offset;
    return first ? utcMinutes >= 0 : utcMinutes < 1440;
  }

  bool _fitsDecimal128(String text) {
    final match = RegExp(r'^[+-]?(\d*)(?:\.(\d*))?(?:[eE]([+-]?\d+))?$').firstMatch(text);
    if (match == null) return false;
    final fraction = match[2] ?? '';
    final digits = '${match[1]}$fraction'.replaceFirst(RegExp('^0+'), '');
    final exponent = int.tryParse(match[3] ?? '0');
    if (digits.length > 34 || exponent == null) return false;
    final lastDigit = exponent - fraction.length;
    return lastDigit >= -6176 && lastDigit <= 6111;
  }

  GLNativeCommand _commandOf(Map<String, Object?> template, Never Function(String) fail) {
    final first = template.keys.isEmpty ? null : template.keys.first;
    final command = GLNativeCommand.values.where((c) => c.name == first);
    if (command.isEmpty) {
      fail("the command starts with '$first': use find, aggregate, distinct, count, update, delete or findAndModify");
    }
    final allowed = _allowedKeys[command.single]!;
    for (final key in template.keys) {
      if (!allowed.contains(key)) {
        fail("'$key' is not supported in a ${command.single.name} yet (supported: ${allowed.join(', ')})");
      }
    }
    if (template[first] is! String) fail("'$first' must be the name of the collection");
    return command.single;
  }

  void _collectSlots(Object? node, Set<String> slots, Never Function(String) fail) {
    if (node is Map) {
      if (node.length == 1 && node.containsKey(glSlotKey)) {
        final name = node[glSlotKey];
        if (name is! String) fail('a slot names an argument: {"$glSlotKey": "argument"}');
        slots.add(name);
        return;
      }
      for (final entry in node.entries) {
        final key = entry.key as String;
        if (_renamedTags.containsKey(key)) {
          fail("'$key' is MongoDB's name for a value GraphLink writes as '${_renamedTags[key]}': use ${_renamedTags[key]}");
        }
        if (_unsupportedTags.contains(key)) {
          fail("'$key' is not supported in a native command yet; use \$glOid, \$glDate, \$glDecimal, \$glLong, "
              '\$glInt or \$glDouble');
        }
        _checkTagContent(key, entry.value, fail);
        if (_writingStages.contains(key)) {
          fail("'$key' writes to another collection, which a native command cannot do");
        }
        if (key == glSlotKey) fail('a slot is the only key of its object: {"$glSlotKey": "argument"}');
        _collectSlots(entry.value, slots, fail);
      }
    } else if (node is List) {
      for (final element in node) {
        _collectSlots(element, slots, fail);
      }
    }
  }

  void _checkArgument(GLArgumentDefinition argument, GLNativeCommand command, Never Function(String) fail) {
    final type = argument.type;
    final token = type.firstType.token;
    final isObject = types.containsKey(token) || interfaces.containsKey(token) || unions.containsKey(token);
    if (!command.isWrite) {
      if (isObject || inputs.containsKey(token)) {
        fail("the argument '${_nameOf(argument)}' is $token: a native argument is a scalar, an enum or a list of them");
      }
      return;
    }
    if (isObject || (inputs.containsKey(token) && type is GLListType && type.type is GLListType)) {
      fail("the argument '${_nameOf(argument)}' is $token: a native write takes a scalar, an enum, a list of them, "
          'an input or a list of one');
    }
  }

  /// The built mutation whose result a write returns.
  GLOperationKind? _checkResult(
      GLField field, GLNativeCommand command, Map<String, Object?> template, Never Function(String) fail) {
    final token = field.type.firstType.token;
    final isObject = types.containsKey(token) && !glWriteResultTypes.contains(token);

    void returnsResult(String result) {
      if (field.type.isList || token != result) fail('this ${command.name} returns $result, not ${field.type.token}');
    }

    switch (command) {
      case GLNativeCommand.find:
      case GLNativeCommand.aggregate:
        if (!isObject) fail('${command.name} returns an object type or a list of one, not $token');
        return null;
      case GLNativeCommand.distinct:
        if (isObject || !field.type.isList) fail('distinct returns a list of scalars or enums, not ${field.type.token}');
        return null;
      case GLNativeCommand.count:
        if (field.type.isList || (token != 'Int' && token != 'Long')) fail('count returns Int or Long, not $token');
        return null;
      case GLNativeCommand.update:
        final upsert = ((template['updates'] as List).single as Map)['upsert'] == true;
        returnsResult(upsert ? glUpsertResult : glUpdateResult);
        return upsert ? GLOperationKind.upsert : GLOperationKind.updateMany;
      case GLNativeCommand.delete:
        returnsResult(glDeleteResult);
        return GLOperationKind.deleteMany;
      case GLNativeCommand.findAndModify:
        if (!isObject || field.type.isList) fail('findAndModify returns one document: an entity or a stored type');
        if (!field.type.nullable) fail('$token must be nullable: null means nothing matched');
        return template['remove'] == true ? GLOperationKind.deleteOne : GLOperationKind.updateOne;
    }
  }

  /// The projection must keep every stored key the result type needs, so decoding cannot fail on a missing key.
  void _checkProjection(GLField field, GLTypeDefinition entity, Map projection, Never Function(String) fail) {
    final result = types[field.type.firstType.token]!;
    final included = <String>{};
    final excluded = <String>{};
    for (final entry in projection.entries) {
      final value = entry.value;
      final on = value == 1 || value == true;
      final off = value == 0 || value == false;
      if (!on && !off) fail("the projection of '${entry.key}' cannot be checked; use an aggregate");
      (on ? included : excluded).add(entry.key as String);
    }
    if (included.isNotEmpty && excluded.any((key) => key != mongoIdName)) {
      fail('a projection includes or excludes keys, not both');
    }
    final inclusion = included.isNotEmpty;
    final idKept = !excluded.contains(mongoIdName);
    if (inclusion && idKept) included.add(mongoIdName);
    bool covered(String path) => included.any((key) => path == key || path.startsWith('$key.'));
    bool partial(String path) => included.any((key) => key.startsWith('$path.'));
    bool removed(String path) => excluded.any((key) => path == key || path.startsWith('$key.'));

    void need(GLTypeDefinition type, String sub, String columns) {
      for (final stored in storedFieldsOf(type)) {
        final prefix = columnsPrefixOf(stored);
        final target = types[stored.type.firstType.token];
        if (prefix != null) {
          if (!stored.type.nullable) need(target!, sub, '$columns$prefix');
          continue;
        }
        final path = '$sub$columns${storedNameOf(stored)}';
        if (stored.type.nullable) continue;
        if (target != null && !stored.type.isList) {
          if (inclusion && !covered(path) && partial(path)) {
            need(target, '$path.', '');
          } else if (inclusion ? !covered(path) : removed(path)) {
            fail('the projection leaves out ${type.token}.${stored.name.token} (stored as $path), which is required');
          }
          continue;
        }
        if (inclusion ? !covered(path) : removed(path)) {
          fail('the projection leaves out ${type.token}.${stored.name.token} (stored as $path), which is required');
        }
      }
      for (final resolved in type.fields.where(isResolved)) {
        for (final key in resolverOf(resolved)?.keyFields ?? const <GLField>[]) {
          final path = '$sub${storedNameOf(key)}';
          if (inclusion ? !covered(path) : removed(path)) {
            fail('the projection leaves out ${type.token}.${key.name.token} (stored as $path), which the resolver of '
                '${resolved.name.token} needs');
          }
        }
      }
    }

    need(result, '', '');
  }
}
