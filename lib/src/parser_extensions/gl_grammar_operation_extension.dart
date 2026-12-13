import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_argument.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_queries.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/token_info.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_aggregate_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_native_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_sort_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';

enum GLOperationKind {
  findMany,
  findOne,
  count,
  exists,
  insertOne,
  insertMany,
  updateMany,
  upsert,
  deleteMany,

  /// Updates one document and returns it.
  updateOne,

  /// Deletes one document and returns it.
  deleteOne,

  /// Groups the documents of an entity and computes values over each group.
  aggregate,

  /// A command written in the schema.
  native
}

/// What the generated options of an operation offer.
enum GLOperationOptions { none, sort, paging }

/// A `Query` or `Mutation` field that reads or writes an entity.
class GLDataOperation {
  final GLField field;
  final GLOperationKind kind;
  final GLTypeDefinition entity;
  final GLArgumentDefinition? filter;
  final GLArgumentDefinition? patch;

  /// The filter of an aggregation's result, applied after the grouping.
  final GLArgumentDefinition? having;

  /// Set for [GLOperationKind.aggregate].
  final GLAggregateOperation? aggregate;

  /// The input of an insert: one document, or a list of them.
  final GLArgumentDefinition? document;

  /// The operation throws at runtime when its filter ends up empty.
  final bool rejectsEmptyFilter;

  /// Set for [GLOperationKind.native].
  final GLNativeOperation? native;

  /// The patch can change elements of a list in place, which needs a filter for each.
  final bool editsElements;

  const GLDataOperation(this.field, this.kind, this.entity,
      {this.filter,
      this.patch,
      this.having,
      this.aggregate,
      this.document,
      this.rejectsEmptyFilter = false,
      this.native,
      this.editsElements = false});

  /// Names the values of a `distinct` in the message when one has the wrong type; null for any other operation.
  String? get valuesPath => native?.command == GLNativeCommand.distinct ? field.name.token : null;

  /// What the operation returns: a native write returns what the built mutation of its kind does.
  GLOperationKind get resultKind => native?.writesAs ?? kind;

  /// `setOnInsert` only means something when the operation can insert.
  bool get rejectsSetOnInsert => patch != null && kind != GLOperationKind.upsert;

  GLOperationOptions get options {
    switch (kind) {
      case GLOperationKind.findMany:
        return GLOperationOptions.paging;
      case GLOperationKind.findOne:
      case GLOperationKind.updateOne:
      case GLOperationKind.deleteOne:
        return GLOperationOptions.sort;
      case GLOperationKind.aggregate:
        return aggregate!.grouped ? GLOperationOptions.paging : GLOperationOptions.none;
      default:
        return GLOperationOptions.none;
    }
  }
}

/// A member of an input an insert takes, and the stored field it fills.
class GLDocumentMember {
  final GLField field;
  final GLField target;
  final String storedName;

  const GLDocumentMember(this.field, this.target, this.storedName);
}

/// How an input written as a document, or one nested in it, is stored: as the entity or embedded type [target], or, for
/// an input of a native write, as its own fields say, with no target.
class GLDocumentShape {
  final GLTypeDefinition? target;
  final List<GLDocumentMember> members;

  const GLDocumentShape(this.target, this.members);

  /// Some member is stored as columns, so the document is flattened once it is built.
  bool get hasColumns => members.any((m) => m.storedName.startsWith(columnsKeyMarker));
}

/// The generated, never declared, options class of a data field: a sort (pairs of a value of [sortFields] and a
/// direction, in call order), and a limit and a skip when [paging].
class GLOptionsType {
  final String name;
  final GLEnumDefinition sortFields;
  final bool paging;

  /// The options take the IANA name of the time zone the dates of the groups are cut in.
  final bool timezone;

  /// The `[stored path, direction]` pairs a sort ends with, so that equal sort keys still have one order.
  final List<List<Object>> tieBreakers;

  const GLOptionsType(this.name, this.sortFields,
      {required this.paging, this.timezone = false, this.tieBreakers = const []});
}

const _guardedKinds = {
  GLOperationKind.updateMany,
  GLOperationKind.upsert,
  GLOperationKind.deleteMany,
  GLOperationKind.updateOne,
  GLOperationKind.deleteOne,
};

enum _Role { filter, patch, document }

class _Argument {
  final GLArgumentDefinition definition;
  final _Role role;
  final GLTypeDefinition entity;

  const _Argument(this.definition, this.role, this.entity);
}

class _Signature {
  final GLField field;
  final String path;
  final GLTypeDefinition entity;
  final Map<_Role, _Argument> arguments;

  const _Signature(this.field, this.path, this.entity, this.arguments);

  _Argument? get filter => arguments[_Role.filter];
  _Argument? get patch => arguments[_Role.patch];
  _Argument? get document => arguments[_Role.document];

  Never fail(String message) => throw ParseException('$path: $message', info: field.name);
}

extension GLGrammarOperationExtension on GLParser {
  GLDataOperation? dataOperationOf(GLField field) => dataOperations[field];

  /// Null when the operation takes no options. Shared by every selection of the field.
  GLOptionsType? optionsTypeOf(GLDataOperation operation) => optionsTypes[operation.field];

  /// Works out what each `@glData` field does, for database output. The other fields belong to the API.
  void classifyOperations() {
    if (!storeSerialization) return;
    final nativeInputs = <MapEntry<String, GLInputDefinition>>[];
    for (final type in [GLQueryType.query, GLQueryType.mutation]) {
      final root = types[schema.getByQueryType(type)];
      if (root == null) continue;
      for (final field in root.fields.where((f) => f.hasDirective(glData))) {
        if (isNative(field)) {
          final path = '${root.token}.${field.name.token}';
          final entity = _targetOf(path, field);
          final native = nativeOperationOf(field, path, entity, query: type == GLQueryType.query);
          dataOperations[field] = GLDataOperation(field, GLOperationKind.native, entity,
              native: native, rejectsEmptyFilter: native.command.isWrite && !field.hasDirective(glAllowEmptyFilter));
          for (final argument in field.arguments) {
            final input = inputs[argument.type.firstType.token];
            if (input != null) nativeInputs.add(MapEntry(path, input));
          }
          continue;
        }
        if (isAggregateField(field)) {
          final operation =
              classifyAggregate(root.token, field, _targetOf('${root.token}.${field.name.token}', field), query: type == GLQueryType.query);
          dataOperations[field] = operation;
          _addOptionsType(field, operation, (message) =>
              throw ParseException('${root.token}.${field.name.token}: $message', info: field.name));
          continue;
        }
        final signature = _signatureOf(root.token, field);
        final operation = type == GLQueryType.query ? _query(signature) : _mutation(signature);
        _checkEmptyFilterDirective(signature, operation);
        dataOperations[field] = operation;
        _addOptionsType(field, operation, signature.fail);
      }
    }
    // After every other operation, so that an input with a second role is seen.
    for (final used in nativeInputs) {
      _addNativeInput(used.key, used.value);
    }
  }

  /// An input of a native write describes its own stored form, so it can be nothing else.
  void _addNativeInput(String path, GLInputDefinition input) {
    final existing = documentShapes[input];
    if (existing != null && existing.target == null) return;
    Never fail(String message, [TokenInfo? info]) => throw ParseException('$path: $message', info: info ?? input.tokenInfo);

    final directive = input.getDirectiveByName(glFilter) ?? input.getDirectiveByName(glPatch);
    final other = directive != null
        ? 'a ${directive.token} input'
        : existing == null
            ? null
            : 'stored as ${existing.target!.token} by an insert or a patch';
    if (other != null) {
      fail('${input.token} is written by this native write and is also $other, which stores it under other names: '
          'declare a second input');
    }
    final members = <GLDocumentMember>[];
    final names = <String>{};
    documentShapes[input] = GLDocumentShape(null, members);
    for (final field in input.fields) {
      final member = '${input.token}.${field.name.token}';
      final rename = field.getDirectiveByName(glField);
      if (rename != null &&
          (rename.getArgValue(glFieldStorageArg) != null || rename.getArgValue(glFieldPrefixArg) != null)) {
        fail('$member: $glField on an input takes only a name', field.name);
      }
      final stored = rename?.getArgValueAsString(glFieldNameArg) ?? field.name.token;
      if (!isValidStoredName(stored)) fail("$member: stored name '$stored' is not allowed", field.name);
      if (!names.add(stored)) fail("$member: stored name '$stored' is already used", field.name);
      for (final skip in [glSkipOnClient, glSkipOnServer]) {
        if (field.hasDirective(skip)) fail('$member: $skip is not allowed on what the data layer writes', field.name);
      }
      validateStoreCodec(input.token, field);
      members.add(GLDocumentMember(field, field, stored));
      final nested = inputs[field.type.firstType.token];
      if (nested != null) _addNativeInput(path, nested);
    }
  }


  void _addOptionsType(GLField field, GLDataOperation operation, Never Function(String) fail) {
    if (operation.options == GLOperationOptions.none) return;
    final method = field.name.token;
    final name = 'GL${method[0].toUpperCase()}${method.substring(1)}Options';
    final declared = getTokenByKey(name);
    if (declared != null) throw ParseException("'$name' is the name of a generated type", info: declared.tokenInfo);
    if (optionsTypes.values.any((o) => o.name == name)) fail("another operation already needs the name '$name'");
    optionsTypes[field] = GLOptionsType(name, enums[sortFieldEnumName(operation.aggregate?.resultType ?? operation.entity)]!,
        paging: operation.options == GLOperationOptions.paging,
        timezone: operation.aggregate?.usesTimeZone ?? false,
        tieBreakers: [
          for (final path in _tieBreakerPaths(operation)) [path, store.dialect.sortDirection(GLSortOrder.ascending)]
        ]);
  }

  /// What is unique in a result: the id of a document, the keys of a group.
  List<String> _tieBreakerPaths(GLDataOperation operation) {
    final aggregate = operation.aggregate;
    if (aggregate != null) return [for (final key in aggregate.keys) key.resultField.name.token];
    return [storedNameOf(idFieldOf(operation.entity))];
  }

  /// The stored paths a document must get when an operation inserts it: what the entity declares non-null, but the id.
  List<String> requiredStoredPathsOf(GLTypeDefinition entity) => [
        for (final field in storedFieldsOf(entity))
          if (!field.type.nullable && !field.hasDirective(glId) && !isColumns(field)) storedNameOf(field)
      ];

  bool _isEntityName(String name) {
    final type = types[name];
    return type != null && isEntity(type);
  }

  GLTypeDefinition _targetOf(String path, GLField field) {
    final name = field.getDirectiveByName(glData)?.getArgValueAsString(glDataEntityArg);
    final info = field.name;
    if (name == null) throw ParseException('$path: $glData needs the entity it targets: $glData(entity: "...")', info: info);
    if (!_isEntityName(name)) throw ParseException("$path: $glData(entity: \"$name\") is not an entity", info: info);
    return types[name]!;
  }

  _Signature _signatureOf(String root, GLField field) {
    final path = '$root.${field.name.token}';
    final entity = _targetOf(path, field);
    final arguments = <_Role, _Argument>{};
    for (final definition in field.arguments) {
      final argument = _argumentOf(path, field, entity, definition);
      if (arguments.containsKey(argument.role)) {
        throw ParseException('$path: only one ${argument.role.name} argument is allowed', info: definition.tokenInfo);
      }
      arguments[argument.role] = argument;
    }
    return _Signature(field, path, entity, arguments);
  }

  _Argument _argumentOf(String path, GLField field, GLTypeDefinition target, GLArgumentDefinition definition) {
    Never fail(String message) =>
        throw ParseException('$path(${definition.token.replaceFirst(r'$', '')}): $message', info: definition.tokenInfo);

    final input = inputs[definition.type.firstType.token];
    final directive = input?.getDirectiveByName(glFilter) ?? input?.getDirectiveByName(glPatch);
    if (input != null && directive != null) {
      final role = directive.token == glFilter ? _Role.filter : _Role.patch;
      if (definition.type.isList) fail('a ${role.name} cannot be a list');
      final name = directive.getArgValueAsString(role == _Role.filter ? glFilterEntityArg : glPatchEntityArg)!;
      if (!_isEntityName(name)) fail("'${input.token}' targets '$name', which is not an entity");
      return _Argument(definition, role, types[name]!);
    }
    if (input == null) {
      fail('a data operation takes only $glFilter, $glPatch and document inputs, not ${definition.type.firstType.token}');
    }
    final type = definition.type;
    if (type is GLListType && type.type is GLListType) fail('documents cannot be nested lists');
    return _Argument(definition, _Role.document, target);
  }

  GLDataOperation _query(_Signature s) {
    if (s.patch != null || s.document != null) s.fail('a query takes a $glFilter input or nothing');
    final type = s.field.type;
    final returned = type.firstType.token;
    if (glWriteResultTypes.contains(returned)) s.fail('$returned is the result of a mutation');
    final filter = s.filter;
    final entity = s.entity;
    _requireSameEntity(s, filter, entity);
    if (returned == entity.token) {
      if (type is GLListType) {
        if (type.type is GLListType) s.fail('a query cannot return nested lists');
        return GLDataOperation(s.field, GLOperationKind.findMany, entity, filter: filter?.definition);
      }
      if (!type.nullable) s.fail('$returned must be nullable: null means nothing matched');
      return GLDataOperation(s.field, GLOperationKind.findOne, entity, filter: filter?.definition);
    }
    final kind = const {'Int': GLOperationKind.count, 'Long': GLOperationKind.count, 'Boolean': GLOperationKind.exists}[
        returned];
    if (kind == null || type.isList) {
      s.fail('a data query on ${entity.token} returns [${entity.token}!]!, ${entity.token}, Int, Long or Boolean');
    }
    return GLDataOperation(s.field, kind, entity, filter: filter?.definition);
  }

  GLDataOperation _mutation(_Signature s) {
    if (s.document != null) return _insert(s);
    final filter = s.filter;
    final patch = s.patch;
    if (filter == null) {
      s.fail(patch == null ? 'a data mutation needs an input' : 'a $glPatch input needs a $glFilter input');
    }
    final entity = s.entity;
    _requireSameEntity(s, filter, entity);
    _requireSameEntity(s, patch, entity);
    final returned = s.field.type.firstType.token;
    if (s.field.type.isList) s.fail('a mutation with a filter cannot return a list');
    final GLOperationKind kind;
    if (returned == entity.token) {
      if (!s.field.type.nullable) s.fail('$returned must be nullable: null means nothing matched');
      kind = patch == null ? GLOperationKind.deleteOne : GLOperationKind.updateOne;
    } else if (patch == null) {
      if (returned != glDeleteResult) {
        s.fail('a mutation with only a filter deletes: return $glDeleteResult (every match) or ${entity.token} (one). '
            'To insert, take an input shaped like ${entity.token}');
      }
      kind = GLOperationKind.deleteMany;
    } else if (returned == glUpdateResult) {
      kind = GLOperationKind.updateMany;
    } else if (returned == glUpsertResult) {
      kind = GLOperationKind.upsert;
      _requireInsertable(s, entity, inputs[filter.definition.type.firstType.token]!,
          inputs[patch.definition.type.firstType.token]!);
    } else {
      s.fail('an update returns $glUpdateResult, $glUpsertResult or ${entity.token}');
    }
    return GLDataOperation(s.field, kind, entity,
        filter: filter.definition,
        patch: patch?.definition,
        editsElements: patch != null && hasElementEdits(inputs[patch.definition.type.token]!),
        rejectsEmptyFilter: !s.field.hasDirective(glAllowEmptyFilter));
  }

  /// An upsert that finds nothing inserts the filter's equalities and what the patch sets: every required field needs a source.
  void _requireInsertable(_Signature s, GLTypeDefinition entity, GLInputDefinition filter, GLInputDefinition patch) {
    final covered = <GLField>{};
    for (final field in patch.fields) {
      final member = patchMemberOf(field);
      if (member == null) continue;
      final alternative = member.alternative;
      if (_covers(member, field.type) || (alternative != null && _covers(alternative, member.alternativeType!))) {
        covered.add(member.entityField);
      }
    }
    for (final field in filter.fields) {
      final member = filterMemberOf(field);
      if (member != null && member.kind == GLFilterMemberKind.equality && member.entityField != null) {
        covered.add(member.entityField!);
      }
    }
    for (final field in storedFieldsOf(entity)) {
      if (field.type.nullable || field.hasDirective(glId) || covered.contains(field)) continue;
      s.fail('an upsert can insert, and ${entity.token}.${field.name.token} is required: set it in ${patch.token} with a '
          'non-null field or setOnInsert, or filter on it');
    }
  }

  /// True when [member], of type [type], always gives its entity field a value on insert.
  bool _covers(GLPatchMember member, GLType type) {
    switch (member.kind) {
      case GLPatchMemberKind.update:
        return inputs[type.token]!.fields.any((f) => patchOperatorOf(f) == GLPatchOperator.setOnInsert);
      case GLPatchMemberKind.set:
      case GLPatchMemberKind.replace:
        return !type.nullable;
      case GLPatchMemberKind.nested:
        final target = types[member.entityField.type.firstType.token]!;
        return !type.nullable && firstUnsetRequiredMember(inputs[type.token]!, target) == null;
      case GLPatchMemberKind.unset:
        return false;
    }
  }

  void _requireSameEntity(_Signature s, _Argument? argument, GLTypeDefinition entity) {
    if (argument != null && argument.entity != entity) {
      s.fail('the ${argument.role.name} is for ${argument.entity.token}, not ${entity.token}');
    }
  }

  GLDataOperation _insert(_Signature s) {
    final document = s.document!;
    if (s.arguments.length > 1) s.fail('an insert takes only its document input');
    final entity = s.entity;
    final many = document.definition.type.isList;
    final id = entity.fields.firstWhere((f) => f.hasDirective(glId)).type.token;
    final returned = s.field.type;
    if (returned.isList != many || returned.firstType.token != id) {
      s.fail('an insert returns the id: ${many ? '[$id!]!' : '$id!'}');
    }
    checkDocument(s.fail, inputs[document.definition.type.firstType.token]!, entity, {});
    return GLDataOperation(s.field, many ? GLOperationKind.insertMany : GLOperationKind.insertOne, entity,
        document: document.definition);
  }

  /// Every input field must have a place in [target], and every non-null field of [target] a value.
  void checkDocument(
      Never Function(String) fail, GLInputDefinition input, GLTypeDefinition target, Set<GLInputDefinition> visited) {
    if (!visited.add(input)) return;
    final set = <GLField>{};
    final members = <GLDocumentMember>[];
    for (final field in input.fields) {
      final path = '${input.token}.${field.name.token}';
      final name = field.mapFieldTo(target.token) ?? field.name.token;
      final stored = target.getFieldByName(name) ?? fail('$path: ${target.token} has no field $name');
      if (isResolved(stored)) fail('$path: ${target.token}.$name is resolved, so it cannot be inserted');
      checkDocumentValue(fail, path, field.type, stored.type, '${target.token}.$name', visited);
      if (!field.type.nullable) set.add(stored);
      members.add(GLDocumentMember(field, stored, storedKeyOf(stored)));
    }
    _addDocumentShape(fail, input, GLDocumentShape(target, members));
    for (final field in storedFieldsOf(target)) {
      // Only an `ID` can be generated.
      final generated = field.hasDirective(glId) && field.type.token == 'ID';
      if (!field.type.nullable && !generated && !set.contains(field)) {
        fail('${input.token} must set ${target.token}.${field.name.token} with a non-null field');
      }
    }
    visited.remove(input);
  }

  void _addDocumentShape(Never Function(String) fail, GLInputDefinition input, GLDocumentShape shape) {
    String stored(GLDocumentShape of) =>
        of.members.map((m) => '${m.field.name.token}:${m.storedName}:${storeTagOf(m.target)}').join(',');
    final existing = documentShapes[input];
    if (existing != null && stored(existing) != stored(shape)) {
      fail('${input.token} would be stored differently as ${existing.target!.token} and as ${shape.target!.token}: '
          'declare one input for each');
    }
    documentShapes[input] = shape;
  }

  void checkDocumentValue(
      Never Function(String) fail, String path, GLType given, GLType stored, String storedPath, Set<GLInputDefinition> visited) {
    if (given is GLListType && stored is GLListType) {
      if (given.type.nullable && !stored.type.nullable) fail('$path: the elements of $storedPath are non-null');
      checkDocumentValue(fail, path, given.type, stored.type, storedPath, visited);
      return;
    }
    if (given is GLListType || stored is GLListType) {
      fail('$path: $storedPath is ${stored is GLListType ? 'a list' : 'not a list'}');
    }
    final embedded = types[stored.token];
    if (embedded == null) {
      if (given.token != stored.token) fail('$path: $storedPath is a ${stored.token}');
      return;
    }
    final nested = inputs[given.token];
    if (nested == null) fail('$path: needs an input shaped like ${embedded.token}');
    checkDocument(fail, nested, embedded, visited);
  }

  void _checkEmptyFilterDirective(_Signature s, GLDataOperation operation) {
    if (s.field.hasDirective(glAllowEmptyFilter) && !_guardedKinds.contains(operation.kind)) {
      s.fail('$glAllowEmptyFilter only applies to updates and deletes');
    }
  }
}
