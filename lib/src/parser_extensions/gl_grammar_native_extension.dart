import 'dart:convert';
import 'dart:io';

import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_argument.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_queries.dart';
import 'package:graphlink/src/model/gl_store_dialect.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';

enum GLNativeCommand { find, aggregate, distinct, count }

/// A data operation whose command is written in the schema. [template] is the command with its slots as `glSlot` nodes.
class GLNativeOperation {
  final GLNativeCommand command;
  final Map<String, Object?> template;

  const GLNativeOperation(this.command, this.template);

  bool get returnsDocuments => command == GLNativeCommand.find || command == GLNativeCommand.aggregate;
}

const _allowedKeys = {
  GLNativeCommand.find: {'find', 'filter', 'sort', 'projection', 'limit', 'skip'},
  GLNativeCommand.aggregate: {'aggregate', 'pipeline', 'cursor', 'allowDiskUse'},
  GLNativeCommand.distinct: {'distinct', 'key', 'query'},
  GLNativeCommand.count: {'count', 'query', 'limit', 'skip'},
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

  /// The non-entity object types the native fields of `Query` return: they are stored types too.
  Set<GLTypeDefinition> get nativeResultTypes {
    final root = types[schema.getByQueryType(GLQueryType.query)];
    return {
      for (final field in root?.fields ?? const <GLField>[])
        if (isNative(field) && types[field.type.firstType.token] != null && !isEntity(types[field.type.firstType.token]!))
          types[field.type.firstType.token]!
    };
  }

  GLNativeOperation nativeOperationOf(GLField field, String path, GLTypeDefinition entity, {required bool query}) {
    Never fail(String message) => throw ParseException('$path: $message', info: field.name);

    if (!query) fail('a native operation is read-only: declare it on Query');
    if (field.hasDirective(glAllowEmptyFilter)) fail('$glAllowEmptyFilter does not apply to a native operation');
    final template = _templateOf(field, fail);
    final command = _commandOf(template, fail);
    final collection = template[command.name];
    if (collection != collectionNameOf(entity)) {
      fail("the command reads '$collection', and ${entity.token} is stored in '${collectionNameOf(entity)}'");
    }
    final slots = <String>{};
    _collectSlots(template, slots, fail);
    final names = {for (final argument in field.arguments) _nameOf(argument)};
    for (final slot in slots) {
      if (!names.contains(slot)) fail("the slot '$slot' is not an argument of the field");
    }
    for (final argument in field.arguments) {
      _checkArgument(argument, fail);
      if (!slots.contains(_nameOf(argument))) fail("the argument '${_nameOf(argument)}' is not used by any slot");
    }
    _checkResult(field, command, fail);
    if (command == GLNativeCommand.find && template['projection'] is Map) {
      _checkProjection(field, entity, template['projection'] as Map, fail);
    }
    return GLNativeOperation(command, template);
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
    if (command.isEmpty) fail("the command starts with '$first': use find, aggregate, distinct or count");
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
        if (_writingStages.contains(key)) fail("'$key' writes: a native operation is read-only");
        if (key == glSlotKey) fail('a slot is the only key of its object: {"$glSlotKey": "argument"}');
        _collectSlots(entry.value, slots, fail);
      }
    } else if (node is List) {
      for (final element in node) {
        _collectSlots(element, slots, fail);
      }
    }
  }

  void _checkArgument(GLArgumentDefinition argument, Never Function(String) fail) {
    final token = argument.type.firstType.token;
    if (inputs.containsKey(token) || types.containsKey(token) || interfaces.containsKey(token) || unions.containsKey(token)) {
      fail("the argument '${_nameOf(argument)}' is $token: a native argument is a scalar, an enum or a list of them");
    }
  }

  void _checkResult(GLField field, GLNativeCommand command, Never Function(String) fail) {
    final token = field.type.firstType.token;
    final isObject = types.containsKey(token);
    switch (command) {
      case GLNativeCommand.find:
      case GLNativeCommand.aggregate:
        if (!isObject) fail('${command.name} returns an object type or a list of one, not $token');
        break;
      case GLNativeCommand.distinct:
        if (isObject || !field.type.isList) fail('distinct returns a list of scalars or enums, not ${field.type.token}');
        break;
      case GLNativeCommand.count:
        if (field.type.isList || (token != 'Int' && token != 'Long')) fail('count returns Int or Long, not $token');
        break;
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
