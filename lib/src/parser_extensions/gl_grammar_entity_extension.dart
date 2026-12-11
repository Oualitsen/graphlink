import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_native_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';

const mongoIdName = '_id';

const _storeMembers = {'toStore', 'fromStore', 'to_store', 'from_store', 'ToStore'};
final _validStoredName = RegExp(r'^[^.$"' "'" r'\\\x00-\x1f]+$');

extension GLGrammarEntityExtension on GLParser {
  Iterable<GLTypeDefinition> get entityTypes => types.values.where(isEntity);

  bool isEntity(GLTypeDefinition type) => type.hasDirective(glEntity);

  /// The non-entity object types reachable through the stored fields of the entities, and the ones native operations return.
  Set<GLTypeDefinition> get embeddedTypes {
    final results = nativeResultTypes;
    final embedded = <GLTypeDefinition>{...results};
    final pending = [...entityTypes, ...results];
    while (pending.isNotEmpty) {
      for (final field in storedFieldsOf(pending.removeLast())) {
        final type = types[field.type.firstType.token];
        if (type != null && !isEntity(type) && embedded.add(type)) pending.add(type);
      }
    }
    return embedded;
  }

  String collectionNameOf(GLTypeDefinition entity) =>
      entity.getDirectiveByName(glEntity)?.getArgValueAsString(glEntityNameArg) ?? entity.token;

  GLField idFieldOf(GLTypeDefinition entity) => entity.fields.firstWhere((f) => f.hasDirective(glId));

  bool isValidStoredName(String name) => _validStoredName.hasMatch(name);

  String storedNameOf(GLField field) {
    if (field.hasDirective(glId)) return mongoIdName;
    return field.getDirectiveByName(glField)?.getArgValueAsString(glFieldNameArg) ?? field.name.token;
  }

  void validateEntities() {
    _rejectRenamedInputs();
    final embedded = embeddedTypes;
    final resolvedPlain = resolvedPlainTypes;
    if (storeSerialization) storeTypes = {...entityTypes, ...embedded, ...resolvedPlain};
    // A generated resolver reads the id of its target, so every id is checked first.
    [...types.values, ...interfaces.values].where(isEntity).forEach(_validateId);
    for (final type in [...types.values, ...interfaces.values]) {
      if (isEntity(type)) {
        _validateStoredType(type, 'an entity');
      } else {
        if (!nativeResultTypes.contains(type)) _rejectDirective(type, glId, 'fields of an $glEntity');
        _rejectDirective(type, glResolved, 'fields of an $glEntity');
        if (embedded.contains(type)) {
          _validateStoredType(type, 'an embedded type');
        } else if (resolvedPlain.contains(type)) {
          _rejectDirective(type, glField, 'entity and embedded types');
          _validateStoredType(type, 'a type a resolver returns');
        } else {
          _rejectDirective(type, glField, 'entity and embedded types');
        }
      }
    }
  }

  void _rejectRenamedInputs() {
    final renaming = nativeWriteInputs;
    for (final input in inputs.values.where((i) => !renaming.contains(i))) {
      for (final field in input.fields.where((f) => f.hasDirective(glField))) {
        throw ParseException('${input.token}.${field.name.token}: $glField only applies to the inputs of native writes',
            info: field.name);
      }
    }
  }

  void _validateId(GLTypeDefinition entity) {
    final ids = entity.fields.where((f) => f.hasDirective(glId)).toList();
    if (ids.isEmpty) {
      throw ParseException("Entity '${entity.token}' needs a field marked $glId", info: entity.tokenInfo);
    }
    if (ids.length > 1) {
      throw ParseException("Entity '${entity.token}' has more than one $glId field", info: ids[1].name);
    }
    final id = ids.single;
    if (id.type.nullable) {
      throw ParseException('${_pathOf(entity, id)}: $glId needs a non-null field', info: id.name);
    }
    if (id.hasDirective(glField)) {
      throw ParseException('${_pathOf(entity, id)}: $glField cannot rename the $glId field', info: id.name);
    }
  }

  void _validateStoredType(GLTypeDefinition type, String kind) {
    final storedNames = <String, GLField>{};
    // The @glId field claims `_id` first, so the error points at the field that collides with it.
    final idFirst = [...type.fields.where((f) => f.hasDirective(glId)), ...type.fields.where((f) => !f.hasDirective(glId))];
    for (final field in idFirst) {
      final path = _pathOf(type, field);
      if (field.arguments.isNotEmpty) {
        throw ParseException('$path: fields of $kind cannot have arguments', info: field.name);
      }
      if (_storeMembers.contains(field.name.token)) {
        throw ParseException("$path: '${field.name.token}' is the name of a generated method", info: field.name);
      }
      if (isResolved(field)) {
        validateResolvedField(type, field);
        continue;
      }
      final token = field.type.firstType.token;
      if (interfaces.containsKey(token) || unions.containsKey(token)) {
        throw ParseException("$path: '$token' is an interface or union, which cannot be stored", info: field.name);
      }
      final target = types[token];
      if (target != null && target.isExternal) {
        throw ParseException("$path: '$token' is $glExternal, which cannot be stored", info: field.name);
      }
      if (target != null && isEntity(target)) {
        throw ParseException("$path: '${target.token}' is an entity, store its id or mark the field $glResolved", info: field.name);
      }
      validateStorage(type, field);
      final columnsPrefix = columnsPrefixOf(field);
      if (columnsPrefix != null) {
        if (!_validStoredName.hasMatch(columnsPrefix)) {
          throw ParseException("$path: column prefix '$columnsPrefix' is not allowed: it cannot be empty or contain . \$ \\ quotes or control characters",
              info: field.name);
        }
        continue;
      }
      final storedName = storedNameOf(field);
      if (!_validStoredName.hasMatch(storedName)) {
        throw ParseException(
            "$path: stored name '$storedName' is not allowed: it cannot be empty or contain . \$ \\ quotes or control characters",
            info: field.name);
      }
      if (storeSerialization) validateStoreCodec(type.token, field);
      final other = storedNames[storedName];
      if (other != null) {
        throw ParseException("$path: stored name '$storedName' is already used by ${_pathOf(type, other)}", info: field.name);
      }
      storedNames[storedName] = field;
    }
    if (hasColumns(type)) storedKeysOf(type);
    _rejectOverwrittenNames(type, storedNames);
  }

  /// A resolved value is put into the stored document under the field's name.
  void _rejectOverwrittenNames(GLTypeDefinition type, Map<String, GLField> storedNames) {
    for (final field in type.fields.where(isResolved)) {
      final other = storedNames[field.name.token];
      if (other != null) {
        throw ParseException(
            "${_pathOf(type, field)}: ${_pathOf(type, other)} is stored as '${field.name.token}', which the resolved value would overwrite",
            info: field.name);
      }
    }
  }

  void _rejectDirective(GLTypeDefinition type, String directive, String allowed) {
    for (final field in type.fields.where((f) => f.hasDirective(directive))) {
      throw ParseException('${_pathOf(type, field)}: $directive only applies to $allowed', info: field.name);
    }
  }

  String _pathOf(GLTypeDefinition type, GLField field) => '${type.token}.${field.name.token}';
}
