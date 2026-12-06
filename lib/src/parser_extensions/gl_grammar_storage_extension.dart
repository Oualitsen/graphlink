import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';

/// How a stored field is laid out in its document.
enum GLStorage {
  /// One field holding the object as a sub-document.
  document,

  /// The members of the object are fields of the parent, named with a prefix.
  columns,
}

/// Marks the key of a `toStore` entry whose value is a map to put into the parent under a prefix. No stored name can
/// contain a dot, so it never collides with one.
const columnsKeyMarker = '.columns.';

extension GLGrammarStorageExtension on GLParser {
  GLStorage storageOf(GLField field) {
    final value = field.getDirectiveByName(glField)?.getArgValueAsString(glFieldStorageArg);
    return value == 'COLUMNS' ? GLStorage.columns : GLStorage.document;
  }

  bool isColumns(GLField field) => storageOf(field) == GLStorage.columns;

  /// The prefix of the fields of [field] in the parent document, null unless it is stored as columns.
  String? columnsPrefixOf(GLField field) {
    if (!isColumns(field)) return null;
    return field.getDirectiveByName(glField)?.getArgValueAsString(glFieldPrefixArg) ?? '${storedNameOf(field)}_';
  }

  /// What the stored name of a member of the object [field] holds starts with, after the path of its parent.
  String nestedStoredPrefixOf(GLField field) => columnsPrefixOf(field) ?? '${storedNameOf(field)}.';

  /// The key a `toStore` entry of [field] is written under.
  String storedKeyOf(GLField field) {
    final prefix = columnsPrefixOf(field);
    return prefix == null ? storedNameOf(field) : '$columnsKeyMarker$prefix';
  }

  /// Whether [type] has a field stored as columns.
  bool hasColumns(GLTypeDefinition type) => storedFieldsOf(type).any(isColumns);

  /// Every key a document of [type] holds, with the path of the field that owns it.
  Map<String, String> storedKeysOf(GLTypeDefinition type, {Set<GLTypeDefinition>? visiting}) {
    final seen = visiting ?? {};
    if (!seen.add(type)) {
      throw ParseException("${type.token}: stored as columns inside itself", info: type.tokenInfo);
    }
    final keys = <String, String>{};
    for (final field in storedFieldsOf(type)) {
      final path = '${type.token}.${field.name.token}';
      final prefix = columnsPrefixOf(field);
      if (prefix == null) {
        _addKey(keys, storedNameOf(field), path, field);
        continue;
      }
      final inner = storedKeysOf(types[field.type.token]!, visiting: seen);
      for (final entry in inner.entries) {
        _addKey(keys, '$prefix${entry.key}', entry.value, field);
      }
    }
    seen.remove(type);
    return keys;
  }

  void _addKey(Map<String, String> keys, String key, String path, GLField field) {
    final other = keys[key];
    if (other != null) throw ParseException("$path: stored name '$key' is already used by $other", info: field.name);
    keys[key] = path;
  }

  void validateStorage(GLTypeDefinition type, GLField field) {
    final directive = field.getDirectiveByName(glField);
    final storage = directive?.getArgValueAsString(glFieldStorageArg);
    final prefix = directive?.getArgValueAsString(glFieldPrefixArg);
    final path = '${type.token}.${field.name.token}';
    if (storage == null && prefix == null) return;
    final embedded = types[field.type.firstType.token];
    if (embedded == null || isEntity(embedded)) {
      throw ParseException('$path: $glFieldStorageArg only applies to fields of an embedded type', info: field.name);
    }
    if (storage != 'COLUMNS') {
      if (prefix != null) throw ParseException('$path: $glFieldPrefixArg needs $glFieldStorageArg: COLUMNS', info: field.name);
      return;
    }
    if (field.type.isList) throw ParseException('$path: COLUMNS cannot store a list', info: field.name);
    if (field.type.nullable && !_hasRequiredMember(embedded, {})) {
      throw ParseException(
          '$path: an optional COLUMNS field needs a required member in ${embedded.token}, or its columns cannot tell null '
          'from an object with every member missing',
          info: field.name);
    }
  }

  bool _hasRequiredMember(GLTypeDefinition type, Set<GLTypeDefinition> visiting) {
    if (!visiting.add(type)) return false;
    return storedFieldsOf(type).any((f) {
      if (f.type.nullable) return false;
      final nested = isColumns(f) ? types[f.type.token] : null;
      return nested == null || _hasRequiredMember(nested, visiting);
    });
  }
}
