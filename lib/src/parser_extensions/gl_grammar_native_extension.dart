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
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_aggregate_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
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

  const GLNativeOperation(this.command, this.template, {this.writesAs, this.expressionSlots = const {}});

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
  r'$set', r'$addFields', r'$project', r'$group', r'$replaceRoot', r'$replaceWith', r'$redact', r'$bucket',
};

const _replacingStages = {r'$replaceRoot', r'$replaceWith'};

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

const _unsupportedTags = {
  r'$numberLong', r'$numberInt', r'$numberDouble', r'$binary', r'$regularExpression', r'$timestamp', r'$minKey',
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
    final slots = <String>{};
    _collectSlots(template, slots, fail);
    if (command.isWrite) _checkWrite(field, command, template, fail);
    final names = {for (final argument in field.arguments) _nameOf(argument)};
    for (final slot in slots) {
      if (!names.contains(slot)) fail("the slot '$slot' is not an argument of the field");
    }
    for (final argument in field.arguments) {
      _checkArgument(argument, command, fail);
      if (!slots.contains(_nameOf(argument))) fail("the argument '${_nameOf(argument)}' is not used by any slot");
    }
    final writesAs = _checkResult(field, command, template, fail);
    final projection = template[command == GLNativeCommand.findAndModify ? 'fields' : 'projection'];
    if ((command == GLNativeCommand.find || command == GLNativeCommand.findAndModify) && projection is Map) {
      _checkProjection(field, entity, projection, fail);
    }
    final expressionSlots = <String>{};
    final marked = _markExpressions(template, command, expressionSlots) as Map<String, Object?>;
    return GLNativeOperation(command, marked, writesAs: writesAs, expressionSlots: expressionSlots);
  }

  /// Marks the slots in an expression place, where a string starting with `$` would be read as a field path.
  Object? _markExpressions(Object? node, GLNativeCommand command, Set<String> found) {
    Object? walk(Object? node, bool expression) {
      if (node is Map) {
        if (node.length == 1 && node.containsKey(glSlotKey)) {
          if (!expression) return node;
          found.add(node[glSlotKey] as String);
          return {...node, glLiteralKey: true};
        }
        return {
          for (final entry in node.entries)
            entry.key as String: walk(entry.value, expression || entry.key == r'$expr')
        };
      }
      if (node is List) return [for (final element in node) walk(element, expression)];
      return node;
    }

    final template = node as Map<String, Object?>;
    final marked = {...template};
    final statement = _statementKeys[command];
    if (command == GLNativeCommand.aggregate && template['pipeline'] is List) {
      marked['pipeline'] = [
        for (final stage in template['pipeline'] as List)
          if (stage is Map)
            {
              for (final entry in stage.entries)
                entry.key as String: walk(entry.value, _expressionStages.contains(entry.key) || entry.key == r'$expr')
            }
          else
            stage
      ];
      return marked;
    }
    if (command == GLNativeCommand.findAndModify && template['update'] is List) {
      marked['update'] = walk(template['update'], true);
    }
    for (final key in template.keys) {
      if (key == 'update' && command == GLNativeCommand.findAndModify && template['update'] is List) continue;
      if (key == statement) {
        marked[key] = [
          for (final one in template[key] as List)
            {
              for (final entry in (one as Map).entries)
                entry.key as String: walk(entry.value, entry.key == 'u' && entry.value is List)
            }
        ];
      } else if (key != 'pipeline') {
        marked[key] = walk(template[key], false);
      }
    }
    return marked;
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
    if (node is Map) return {for (final entry in node.entries) entry.key as String: _withSlots(entry.value)};
    if (node is List) return [for (final element in node) _withSlots(element)];
    return node;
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
        if (_unsupportedTags.contains(key)) {
          fail("'$key' is not supported in a native command yet; use \$oid, \$date or \$numberDecimal");
        }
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
