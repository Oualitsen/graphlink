import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/model/token_info.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';

enum GLPatchOperator {
  inc,
  mul,
  min,
  max,
  push,
  pushAll,
  addToSet,
  pull,
  pullAll,
  pop,
  unset,
  setOnInsert,
  update,
  updateAll;

  String get memberName => name;

  /// Changes elements in place: written as paths into them, not as one operator on the list.
  bool get isElementEdit => this == update || this == updateAll;
}

enum GLPatchMemberKind { set, update, nested, replace, unset }

/// What a member of a `@glPatch` input stands for.
class GLPatchMember {
  final GLPatchMemberKind kind;
  final GLField entityField;
  final String storedName;

  /// The keys, inside the object, of an embedded object kept as columns: replace and unset write them one by one. Empty otherwise.
  final List<String> columnKeys;

  /// The `xUpdate` member this one also stands for, on a target with unions, and the update type it takes then.
  final GLPatchMember? alternative;
  final GLType? alternativeType;

  const GLPatchMember(this.kind,
      {required this.entityField,
      required this.storedName,
      this.columnKeys = const [],
      this.alternative,
      this.alternativeType});
}

/// The end of a list that `pop` removes from.
enum GLPopPosition { first, last }

const popPositionEnumName = 'GLPopFrom';

const _popPositions = {'FIRST': GLPopPosition.first, 'LAST': GLPopPosition.last};

const _numericOperators = [GLPatchOperator.inc, GLPatchOperator.mul];
const _boundOperators = [GLPatchOperator.min, GLPatchOperator.max];
const _listUpdateOperators = [
  GLPatchOperator.push,
  GLPatchOperator.pushAll,
  GLPatchOperator.addToSet,
  GLPatchOperator.pull,
  GLPatchOperator.pullAll,
  GLPatchOperator.pop,
];

enum GLDataInputKind { filter, comparison, geoComparison, geoCompanion, patch, update, edit }

extension GLGrammarPatchExtension on GLParser {
  GLDataInputKind? dataInputKindOf(GLInputDefinition input) {
    if (geoCompanionOperatorOf(input) != null) return GLDataInputKind.geoCompanion;
    if (generatedComparisonTypes.contains(input)) {
      return isGeoComparisonType(input) ? GLDataInputKind.geoComparison : GLDataInputKind.comparison;
    }
    if (input.hasDirective(glFilter)) return GLDataInputKind.filter;
    if (generatedEditTypes.contains(input)) return GLDataInputKind.edit;
    if (generatedUpdateTypes.containsKey(input)) return GLDataInputKind.update;
    if (input.hasDirective(glPatch)) return GLDataInputKind.patch;
    return null;
  }

  Iterable<GLInputDefinition> get patchInputs => inputs.values.where((i) => i.hasDirective(glPatch));

  GLPatchMember? patchMemberOf(GLField field) => patchMembers[field];

  GLPatchOperator? patchOperatorOf(GLField field) => patchOperators[field];

  GLPopPosition? popPositionOf(GLEnumValue value) => popPositions[value];

  /// Whether [patch] can change the elements of a list in place, itself or through a merged object.
  bool hasElementEdits(GLInputDefinition patch) => _editsElements(patch, {});

  bool _editsElements(GLInputDefinition patch, Set<GLInputDefinition> visited) {
    if (!visited.add(patch)) return false;
    return patch.fields.any((field) {
      final member = patchMemberOf(field);
      if (member == null) return false;
      if (member.kind == GLPatchMemberKind.nested && _editsElements(inputs[field.type.token]!, visited)) return true;
      final update = member.kind == GLPatchMemberKind.update ? field.type : member.alternativeType;
      return update != null &&
          (inputs[update.token]?.fields.any((f) => patchOperatorOf(f) == GLPatchOperator.update) ?? false);
    });
  }

  /// Validates the `@glPatch` inputs and, for database output, adds their generated members and update types.
  void processPatches() {
    final declared = patchInputs.toList();
    if (declared.isEmpty) return;
    final targets = {for (final type in [...entityTypes, ...embeddedTypes]) type.token: type};
    for (final input in declared) {
      if (input.hasDirective(glFilter)) {
        throw ParseException('${input.token}: an input cannot be both $glFilter and $glPatch', info: input.tokenInfo);
      }
      final target = _patchTargetOf(input, targets);
      final fields = {for (final field in input.fields) field: _patchedFieldOf(input, field, target)};
      _rejectUpdateCollisions(input, fields);
      if (storeSerialization) _expandPatch(input, fields);
    }
  }

  String _patchTargetName(GLInputDefinition input) =>
      input.getDirectiveByName(glPatch)!.getArgValueAsString(glPatchEntityArg)!;

  GLTypeDefinition _patchTargetOf(GLInputDefinition input, Map<String, GLTypeDefinition> targets) {
    final name = _patchTargetName(input);
    final target = targets[name];
    if (target == null) {
      throw ParseException("${input.token}: '$name' is not an entity or embedded type", info: input.tokenInfo);
    }
    return target;
  }

  GLField _patchedFieldOf(GLInputDefinition input, GLField field, GLTypeDefinition target) {
    final path = '${input.token}.${field.name.token}';
    Never fail(String message) => throw ParseException('$path: $message', info: field.name);

    final entityField = target.getFieldByName(field.name.token) ?? fail('no such field on ${target.token}');
    if (isResolved(entityField)) fail('a resolved field cannot be patched');
    final entityPath = '${target.token}.${field.name.token}';
    if (entityField.hasDirective(glId)) fail('the $glId field cannot be patched');
    final token = entityField.type.firstType.token;
    if (types.containsKey(token)) {
      if (entityField.type.isList) {
        final element = inputs[field.type.firstType.token];
        if (!field.type.isList || element == null || _isFilterOrPatchInput(element)) {
          fail('a list of embedded documents is replaced whole: declare a list of inputs shaped like $token');
        }
        checkDocumentValue(fail, '${input.token}.${field.name.token}', field.type, entityField.type, entityPath, {});
        return entityField;
      }
      final nested = inputs[field.type.token];
      final shape = 'needs a $glPatch input of $token or an input shaped like $token';
      if (field.type.isList || nested == null || nested.hasDirective(glFilter)) fail(shape);
      if (!nested.hasDirective(glPatch)) {
        checkDocument(fail, nested, types[token]!, {});
      } else if (_patchTargetName(nested) != token) {
        fail(shape);
      } else if (entityField.type.nullable) {
        _requireComplete(fail, nested, types[token]!, entityPath);
      }
      return entityField;
    }
    var declared = field.type;
    var stored = entityField.type;
    while (declared is GLListType && stored is GLListType) {
      declared = declared.type;
      stored = stored.type;
      if (declared.nullable && !stored.nullable) fail('the elements of $entityPath are non-null');
    }
    if (stored is GLListType) fail('declare the whole list: $entityPath is a list');
    if (declared is GLListType) fail('$entityPath is not a list');
    if (declared.token != stored.token) fail('$entityPath is a ${stored.token}');
    return entityField;
  }

  bool _isFilterOrPatchInput(GLInputDefinition input) => input.hasDirective(glFilter) || input.hasDirective(glPatch);

  bool _isEmbedded(GLField entityField) => types.containsKey(entityField.type.firstType.token);

  bool _hasUpdateMember(GLField field, GLField entityField) {
    final type = entityField.type;
    if (type is GLListType && _isEmbedded(entityField)) return field.type.nullable;
    if (_isEmbedded(entityField)) return field.type.nullable && type.nullable;
    final nestedList = type is GLListType && type.type is GLListType;
    return field.type.nullable && !nestedList;
  }

  List<String> _columnKeysOf(GLField entityField) {
    if (columnsPrefixOf(entityField) == null) return const [];
    return storedKeysOf(types[entityField.type.token]!).keys.toList();
  }

  /// The first required member of [type] that [patch] does not set as non-null, as `Type.member`; null when none.
  String? firstUnsetRequiredMember(GLInputDefinition patch, GLTypeDefinition type) {
    for (final member in storedFieldsOf(type)) {
      if (member.type.nullable || isResolved(member)) continue;
      final given = patch.getFieldByName(member.name.token);
      final name = '${type.token}.${member.name.token}';
      if (given == null || given.type.nullable) return name;
      final nested = inputs[given.type.token];
      if (nested != null && nested.hasDirective(glPatch)) {
        final inner = firstUnsetRequiredMember(nested, types[member.type.token]!);
        if (inner != null) return inner;
      }
    }
    return null;
  }

  /// A merge into an optional object may find none, and writes only what it names: it must name every required member.
  void _requireComplete(Never Function(String) fail, GLInputDefinition patch, GLTypeDefinition type, String path) {
    final missing = firstUnsetRequiredMember(patch, type);
    if (missing != null) {
      fail('$path is optional, so a merge into it must set every required member as non-null: ${patch.token} lacks $missing');
    }
  }

  String _updateMemberName(GLField field) => '${field.name.token}Update';

  void _rejectUpdateCollisions(GLInputDefinition input, Map<GLField, GLField> fields) {
    for (final entry in fields.entries) {
      final field = entry.key;
      if (!_hasUpdateMember(field, entry.value)) continue;
      final other = input.getFieldByName(_updateMemberName(field));
      if (other != null) {
        throw ParseException(
            "${input.token}.${other.name.token}: '${other.name.token}' is generated for '${field.name.token}'",
            info: other.name);
      }
    }
  }

  void _expandPatch(GLInputDefinition input, Map<GLField, GLField> fields) {
    final members = <GLField>[];
    GLPatchMember memberOf(GLPatchMemberKind kind, GLField entityField, [GLPatchMember? alternative, GLType? type]) {
      final embeddedKeys = kind == GLPatchMemberKind.replace || kind == GLPatchMemberKind.unset;
      return GLPatchMember(kind,
          entityField: entityField,
          storedName: storedNameOf(entityField),
          columnKeys: embeddedKeys ? _columnKeysOf(entityField) : const [],
          alternative: alternative,
          alternativeType: type);
    }

    void add(GLField field, GLPatchMember member) {
      patchMembers[field] = member;
      members.add(field);
    }

    for (final entry in fields.entries) {
      final field = entry.key;
      final entityField = entry.value;
      final embedded = _isEmbedded(entityField);
      final merges = embedded && inputs[field.type.firstType.token]!.hasDirective(glPatch);
      final kind = !embedded ? GLPatchMemberKind.set : (merges ? GLPatchMemberKind.nested : GLPatchMemberKind.replace);
      if (!_hasUpdateMember(field, entityField)) {
        add(field, memberOf(kind, entityField));
        continue;
      }
      final type = _namedType(_updateType(entityField, field).token);
      final update = memberOf(
          embedded && !entityField.type.isList ? GLPatchMemberKind.unset : GLPatchMemberKind.update, entityField);
      if (_mergesUpdate(field)) {
        add(field, memberOf(kind, entityField, update, type));
        continue;
      }
      add(field, memberOf(kind, entityField));
      add(_patchField(field.name.ofNewName(_updateMemberName(field)), type), update);
    }
    input.replaceFields(members);
  }

  bool _mergesUpdate(GLField field) {
    if (field.type.isList) return unionSupport.mergesLists;
    final token = field.type.token;
    if (inputs.containsKey(token)) return unionSupport.mergesObjects;
    return enums.containsKey(token) ? unionSupport.mergesEnums : unionSupport.mergesScalar(token);
  }

  /// A non-null entity field gets a type without `unset`, which would leave the document undecodable.
  GLInputDefinition _updateType(GLField entityField, GLField usedBy) {
    if (entityField.type.isList && _isEmbedded(entityField)) return _embeddedListUpdateType(entityField, usedBy);
    final list = entityField.type.isList;
    final required = !entityField.type.nullable;
    final valueType = entityField.type.firstType.token;
    final name = 'GL${valueType[0].toUpperCase()}${valueType.substring(1)}'
        '${list ? 'List' : ''}${required ? 'Required' : ''}Update';
    final embedded = types.containsKey(valueType);
    final shape = '$valueType $list $required';
    final existing = inputs[name];
    if (existing != null && generatedUpdateTypes.containsKey(existing)) {
      if (generatedUpdateTypes[existing] == shape) return existing;
      throw ParseException("Two patched types need the generated name '$name'", info: usedBy.name);
    }
    _rejectDeclared(name);
    final operators = [
      if (embedded) ...[GLPatchOperator.unset] else ...[
        if (list) ..._listUpdateOperators else ..._scalarUpdateOperators(valueType),
        if (!required) GLPatchOperator.unset,
        GLPatchOperator.setOnInsert,
      ],
    ];
    final fields = [
      for (final operator in operators)
        _patchField(TokenInfo.ofString(operator.memberName), _updateOperandType(operator, valueType, list, usedBy))
    ];
    for (var i = 0; i < fields.length; i++) {
      patchOperators[fields[i]] = operators[i];
    }
    final input = GLInputDefinition(
        directives: [], name: usedBy.name.ofNewName(name), declaredName: name, fields: fields, extension: false);
    generatedUpdateTypes[input] = shape;
    return inputs[name] = input;
  }

  /// The only input of [role] for [type]; null when there is none or more than one.
  String? _onlyInputFor(String type, String role, String entityArg) {
    final found = [
      for (final input in inputs.values)
        if (input.getDirectiveByName(role)?.getArgValueAsString(entityArg) == type) input.token
    ];
    return found.length == 1 ? found.single : null;
  }

  /// `push`, `pushAll`, `pop`, `pullAll` take the input the patch declares; `pull` takes the only filter of the type.
  /// `update` and `updateAll` need that filter and the only patch of the type.
  GLInputDefinition _embeddedListUpdateType(GLField entityField, GLField usedBy) {
    final element = usedBy.type.firstType.token;
    final elementType = entityField.type.firstType.token;
    final required = !entityField.type.nullable;
    final filter = _onlyInputFor(elementType, glFilter, glFilterEntityArg);
    final patch = filter == null ? null : _onlyInputFor(elementType, glPatch, glPatchEntityArg);
    final name = 'GL${element[0].toUpperCase()}${element.substring(1)}List${required ? 'Required' : ''}Update';
    final shape = '$element $filter $patch $required';
    final existing = inputs[name];
    if (existing != null && generatedUpdateTypes.containsKey(existing)) {
      if (generatedUpdateTypes[existing] == shape) return existing;
      throw ParseException("Two patched types need the generated name '$name'", info: usedBy.name);
    }
    _rejectDeclared(name);
    final operands = <GLPatchOperator, GLType>{
      GLPatchOperator.push: _namedType(element),
      GLPatchOperator.pushAll: GLListType(_namedType(element, nullable: false), true),
      GLPatchOperator.pop: _popType(usedBy.name),
      GLPatchOperator.pullAll: GLListType(_namedType(element, nullable: false), true),
      if (filter != null) GLPatchOperator.pull: _namedType(filter),
      if (patch != null) ...{
        GLPatchOperator.update: _namedType(_editType(elementType, filter!, patch, usedBy).token),
        GLPatchOperator.updateAll: _namedType(patch),
      },
      if (!required) GLPatchOperator.unset: _namedType('Boolean'),
    };
    final fields = [
      for (final entry in operands.entries) _patchField(TokenInfo.ofString(entry.key.memberName), entry.value)
    ];
    for (var i = 0; i < fields.length; i++) {
      patchOperators[fields[i]] = operands.keys.elementAt(i);
    }
    final input = GLInputDefinition(
        directives: [], name: usedBy.name.ofNewName(name), declaredName: name, fields: fields, extension: false);
    generatedUpdateTypes[input] = shape;
    if (!required) optionalListUpdates.add(input);
    return inputs[name] = input;
  }

  /// The operand of `update`: which elements, and what changes in them.
  GLInputDefinition _editType(String elementType, String filter, String patch, GLField usedBy) {
    final name = 'GL${elementType[0].toUpperCase()}${elementType.substring(1)}Edit';
    final existing = inputs[name];
    if (existing != null && generatedEditTypes.contains(existing)) return existing;
    _rejectDeclared(name);
    final input = GLInputDefinition(
        directives: [],
        name: usedBy.name.ofNewName(name),
        declaredName: name,
        fields: [
          _patchField(TokenInfo.ofString('filter'), _namedType(filter, nullable: false)),
          _patchField(TokenInfo.ofString('patch'), _namedType(patch, nullable: false)),
        ],
        extension: false);
    generatedEditTypes.add(input);
    generatedUpdateTypes[input] = elementType;
    return inputs[name] = input;
  }

  GLType _popType(TokenInfo origin) {
    _addPopEnum(origin);
    return _namedType(popPositionEnumName);
  }

  List<GLPatchOperator> _scalarUpdateOperators(String valueType) {
    if (enums.containsKey(valueType)) return const [];
    return [
      if (valueKindOf(valueType)?.isNumber ?? false) ..._numericOperators,
      if (isOrderedToken(valueType)) ..._boundOperators,
    ];
  }

  GLType _updateOperandType(GLPatchOperator operator, String valueType, bool list, GLField usedBy) {
    GLType listOfValues() => GLListType(_namedType(valueType, nullable: false), true);
    switch (operator) {
      case GLPatchOperator.pushAll:
      case GLPatchOperator.pullAll:
        return listOfValues();
      case GLPatchOperator.pop:
        _addPopEnum(usedBy.name);
        return _namedType(popPositionEnumName);
      case GLPatchOperator.unset:
        return _namedType('Boolean');
      case GLPatchOperator.setOnInsert:
        return list ? listOfValues() : _namedType(valueType);
      default:
        return _namedType(valueType);
    }
  }

  void _addPopEnum(TokenInfo origin) {
    if (popPositions.isNotEmpty) return;
    _rejectDeclared(popPositionEnumName);
    final values = {
      for (final entry in _popPositions.entries)
        GLEnumValue(value: TokenInfo.ofString(entry.key), documentation: null, directives: []): entry.value
    };
    popPositions.addAll(values);
    final definition = GLEnumDefinition(
        token: origin.ofNewName(popPositionEnumName), values: values.keys, directives: [], extension: false);
    generatedStoreOnlyEnums.add(definition);
    enums[popPositionEnumName] = definition;
  }

  void _rejectDeclared(String name) {
    final declared = getTokenByKey(name);
    if (declared != null) {
      throw ParseException("'$name' is the name of a generated type", info: declared.tokenInfo);
    }
  }

  GLType _namedType(String token, {bool nullable = true}) => GLType(TokenInfo.ofString(token), nullable);

  GLField _patchField(TokenInfo name, GLType type) => GLField(name: name, type: type, arguments: [], directives: []);
}
