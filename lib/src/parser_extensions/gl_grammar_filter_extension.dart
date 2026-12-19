import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/model/token_info.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_geo_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';

enum GLFilterOperator {
  eq('eq'),
  ne('ne'),
  gt('gt'),
  gte('gte'),
  lt('lt'),
  lte('lte'),
  isIn('in'),
  notIn('nin'),
  isNull('isNull'),
  regex('regex'),
  regexOptions('regexOptions'),
  all('all'),
  size('size');

  final String memberName;

  const GLFilterOperator(this.memberName);
}

enum GLFilterMemberKind { equality, operators, nested, and, or, not }

/// The geospatial operators of a geo comparison type (`GLPointFilter`). `near` and the `$geoWithin`
/// shapes are the legacy-pair set; `nearSphere` / `within` / `intersects` are GeoJSON-only.
enum GLGeoFilterOperator {
  near('near'),
  nearSphere('nearSphere'),
  withinBox('withinBox'),
  withinPolygon('withinPolygon'),
  withinCircle('withinCircle'),
  within('within'),
  intersects('intersects');

  final String memberName;

  const GLGeoFilterOperator(this.memberName);
}

/// What a member of a `@glFilter` input stands for.
class GLFilterMember {
  final GLFilterMemberKind kind;

  /// The filtered field of the entity; null for `and` / `or` / `not`.
  final GLField? entityField;
  final String? storedName;

  /// A nested filter on a list: one element must match all of it.
  final bool elementMatch;

  /// The comparison type an equality member also takes, on a target with unions.
  final GLType? operatorType;

  const GLFilterMember(this.kind, {this.entityField, this.storedName, this.elementMatch = false, this.operatorType});
}

const _textOperators = [
  GLFilterOperator.eq,
  GLFilterOperator.ne,
  GLFilterOperator.isIn,
  GLFilterOperator.notIn,
  GLFilterOperator.regex,
  GLFilterOperator.regexOptions,
  GLFilterOperator.isNull,
];
const _orderedOperators = [
  GLFilterOperator.eq,
  GLFilterOperator.ne,
  GLFilterOperator.gt,
  GLFilterOperator.gte,
  GLFilterOperator.lt,
  GLFilterOperator.lte,
  GLFilterOperator.isIn,
  GLFilterOperator.notIn,
  GLFilterOperator.isNull,
];
const _booleanOperators = [GLFilterOperator.eq, GLFilterOperator.ne, GLFilterOperator.isNull];
const _equalityOperators = [
  GLFilterOperator.eq,
  GLFilterOperator.ne,
  GLFilterOperator.isIn,
  GLFilterOperator.notIn,
  GLFilterOperator.isNull,
];
const _listOperators = [GLFilterOperator.all, GLFilterOperator.size];

const _textTypes = {'String', 'ID'};

const _logicalMembers = {'and': GLFilterMemberKind.and, 'or': GLFilterMemberKind.or, 'not': GLFilterMemberKind.not};

extension GLGrammarFilterExtension on GLParser {
  Iterable<GLInputDefinition> get filterInputs => inputs.values.where((i) => i.hasDirective(glFilter));

  GLFilterMember? filterMemberOf(GLField field) => filterMembers[field];

  GLFilterOperator? filterOperatorOf(GLField field) => filterOperators[field];

  GLGeoFilterOperator? geoFilterOperatorOf(GLField field) => geoFilterOperators[field];

  /// A comparison type whose members are geospatial operators (`GLPointFilter`).
  bool isGeoComparisonType(GLInputDefinition input) =>
      input.fields.isNotEmpty && input.fields.every((f) => geoFilterOperators.containsKey(f));

  /// The geospatial operator a generated companion input holds operands for, if it is one.
  GLGeoFilterOperator? geoCompanionOperatorOf(GLInputDefinition input) => geoCompanionOperators[input];

  /// Whether [input] is a geo comparison or companion generated for a GeoJSON (type-level) geometry.
  bool isGeoJsonComparison(GLInputDefinition input) => geoComparisonIsGeoJson[input] ?? false;

  bool isGeoJsonCompanion(GLInputDefinition input) => geoCompanionIsGeoJson[input] ?? false;

  /// The member of the same comparison type that [member] only means something with, if any.
  GLField? requiredMemberOf(GLInputDefinition input, GLField member) {
    if (filterOperators[member] != GLFilterOperator.regexOptions) return null;
    final regexes = input.fields.where((f) => filterOperators[f] == GLFilterOperator.regex);
    return regexes.isEmpty ? null : regexes.first;
  }

  /// The filter or update type [member] takes besides its value; null for a member of one type.
  GLType? unionTypeOf(GLField member) => filterMembers[member]?.operatorType ?? patchMembers[member]?.alternativeType;

  /// Validates the `@glFilter` inputs and, for database output, adds their generated members and comparison types.
  void processFilters() {
    final declared = filterInputs.toList();
    if (declared.isEmpty) return;
    final targets = {for (final type in [...entityTypes, ...embeddedTypes]) type.token: type};
    for (final input in declared) {
      final target = _targetOf(input, targets);
      final fields = {for (final field in input.fields) field: _entityFieldOf(input, field, target)};
      _rejectCollisions(input, fields);
      if (storeSerialization) _expand(input, fields);
    }
  }

  String _filterTargetName(GLInputDefinition input) =>
      input.getDirectiveByName(glFilter)!.getArgValueAsString(glFilterEntityArg)!;

  GLTypeDefinition _targetOf(GLInputDefinition input, Map<String, GLTypeDefinition> targets) {
    final name = _filterTargetName(input);
    final target = targets[name];
    if (target == null) {
      throw ParseException("${input.token}: '$name' is not an entity or embedded type", info: input.tokenInfo);
    }
    return target;
  }

  GLField _entityFieldOf(GLInputDefinition input, GLField field, GLTypeDefinition target) {
    final path = '${input.token}.${field.name.token}';
    Never fail(String message) => throw ParseException('$path: $message', info: field.name);

    final entityField = target.getFieldByName(field.name.token) ?? fail('no such field on ${target.token}');
    if (isResolved(entityField)) fail('a resolved field cannot be filtered');
    if (isGeoValueField(entityField)) {
      final matches = isGeoField(entityField)
          ? field.type is GLListType &&
              listDepthOf(field.type) == listDepthOf(entityField.type) &&
              field.type.firstType.token == entityField.type.firstType.token
          : field.type.token == entityField.type.token;
      if (!matches) {
        fail('declare the whole geometry value of ${target.token}.${entityField.name.token}');
      }
      return entityField;
    }
    var type = entityField.type;
    if (type is GLListType) {
      type = type.type;
      if (type is GLListType) fail('nested lists cannot be filtered');
    }
    if (field.type is GLListType) fail('declare the element type of a list field, not a list');
    final token = type.token;
    if (types.containsKey(token)) {
      final nested = inputs[field.type.token];
      if (nested == null || !nested.hasDirective(glFilter) || _filterTargetName(nested) != token) {
        fail('needs a $glFilter input of $token');
      }
    } else if (field.type.token != token) {
      fail('${target.token}.${field.name.token} is a $token');
    }
    return entityField;
  }

  bool _isNested(GLField entityField) => types.containsKey(entityField.type.firstType.token);

  bool _hasOperatorMember(GLField field, GLField entityField) => !_isNested(entityField) && field.type.nullable;

  String _operatorMemberName(GLField field) => '${field.name.token}Filter';

  void _rejectCollisions(GLInputDefinition input, Map<GLField, GLField> fields) {
    for (final entry in fields.entries) {
      final field = entry.key;
      final entityField = entry.value;
      final name = field.name.token;
      if (_logicalMembers.containsKey(name)) {
        throw ParseException("${input.token}.$name: '$name' is a generated member", info: field.name);
      }
      if (!_hasOperatorMember(field, entityField)) continue;
      final other = input.getFieldByName(_operatorMemberName(field));
      if (other != null) {
        throw ParseException("${input.token}.${other.name.token}: '${other.name.token}' is generated for '$name'",
            info: other.name);
      }
    }
  }

  void _expand(GLInputDefinition input, Map<GLField, GLField> fields) {
    final members = <GLField>[];
    GLField add(GLField field, GLFilterMember member) {
      filterMembers[field] = member;
      members.add(field);
      return field;
    }

    for (final entry in fields.entries) {
      final field = entry.key;
      final entityField = entry.value;
      if (isGeoValueField(entityField)) {
        _expandGeoField(field, entityField, add);
        continue;
      }
      final storedName = storedNameOf(entityField);
      final nested = _isNested(entityField);
      final comparison = _hasOperatorMember(field, entityField)
          ? _named(_comparisonType(field.type.token, entityField.type.isList, field).token)
          : null;
      final merged = comparison != null && _mergesValue(field.type.token);
      add(
          field,
          GLFilterMember(nested ? GLFilterMemberKind.nested : GLFilterMemberKind.equality,
              entityField: entityField,
              storedName: storedName,
              elementMatch: nested && entityField.type.isList,
              operatorType: merged ? comparison : null));
      if (comparison == null || merged) continue;
      add(_member(field.name.ofNewName(_operatorMemberName(field)), comparison),
          GLFilterMember(GLFilterMemberKind.operators, entityField: entityField, storedName: storedName));
    }
    for (final entry in _logicalMembers.entries) {
      final name = entry.key;
      final kind = entry.value;
      final self = _named(input.token, nullable: kind == GLFilterMemberKind.not);
      add(_member(TokenInfo.ofString(name), kind == GLFilterMemberKind.not ? self : GLListType(self, true)),
          GLFilterMember(kind));
    }
    input.replaceFields(members);
  }

  void _expandGeoField(GLField field, GLField entityField, GLField Function(GLField, GLFilterMember) add) {
    final storedName = storedNameOf(entityField);
    add(field, GLFilterMember(GLFilterMemberKind.equality, entityField: entityField, storedName: storedName));
    if (!field.type.nullable) return;
    final kind = geoKindOfValueField(entityField);
    if (kind != GLGeometryKind.point) {
      throw ParseException('${field.name.token}: geo filtering of ${kind?.name ?? 'this shape'} is not supported yet',
          info: field.name);
    }
    final comparison = _geoComparisonType(entityField, field);
    add(_member(field.name.ofNewName(_operatorMemberName(field)), _named(comparison.token)),
        GLFilterMember(GLFilterMemberKind.operators, entityField: entityField, storedName: storedName));
  }

  String _geoFilterTypeName(GLGeometryKind kind) {
    final name = kind.name;
    return 'GL${name[0].toUpperCase()}${name.substring(1)}Filter';
  }

  GLInputDefinition _geoComparisonType(GLField entityField, GLField usedBy) {
    final geoJson = isGeoFieldType(entityField);
    final kind = geoKindOfValueField(entityField)!;
    final name = _geoFilterTypeName(kind);
    final existing = inputs[name];
    if (existing != null && generatedComparisonTypes.contains(existing)) {
      if (geoComparisonIsGeoJson[existing] != geoJson) {
        throw ParseException("'$name' is generated for both legacy and GeoJSON ${kind.name} — filter the same "
            'geometry kind in one form only', info: usedBy.name);
      }
      return existing;
    }
    if (getTokenByKey(name) != null) {
      throw ParseException("'$name' is the name of a generated type", info: getTokenByKey(name)!.tokenInfo);
    }
    final operators = geoJson
        ? const [
            GLGeoFilterOperator.near,
            GLGeoFilterOperator.nearSphere,
            GLGeoFilterOperator.within,
            GLGeoFilterOperator.intersects,
          ]
        : const [
            GLGeoFilterOperator.near,
            GLGeoFilterOperator.withinBox,
            GLGeoFilterOperator.withinPolygon,
            GLGeoFilterOperator.withinCircle,
          ];
    final fields = [
      for (final operator in operators)
        _member(TokenInfo.ofString(operator.memberName),
            _named(_geoCompanion(operator, entityField.type, usedBy, geoJson).token)),
    ];
    for (var i = 0; i < fields.length; i++) {
      geoFilterOperators[fields[i]] = operators[i];
    }
    final input = GLInputDefinition(
        directives: [], name: usedBy.name.ofNewName(name), declaredName: name, fields: fields, extension: false);
    generatedComparisonTypes.add(input);
    geoComparisonIsGeoJson[input] = geoJson;
    return inputs[name] = input;
  }

  GLInputDefinition _geoCompanion(GLGeoFilterOperator operator, GLType geometry, GLField usedBy, bool geoJson) {
    final name = 'GL${operator.memberName[0].toUpperCase()}${operator.memberName.substring(1)}';
    final existing = inputs[name];
    if (existing != null && generatedComparisonTypes.contains(existing)) {
      if (geoCompanionIsGeoJson[existing] != geoJson) {
        throw ParseException("'$name' is generated for both legacy and GeoJSON geometry", info: usedBy.name);
      }
      return existing;
    }
    if (getTokenByKey(name) != null) {
      throw ParseException("'$name' is the name of a generated type", info: getTokenByKey(name)!.tokenInfo);
    }
    final point = GLType.makeNonNull(geometry);
    final fields = _geoCompanionFields(operator, point);
    final input = GLInputDefinition(
        directives: [], name: usedBy.name.ofNewName(name), declaredName: name, fields: fields, extension: false);
    generatedComparisonTypes.add(input);
    geoCompanionOperators[input] = operator;
    geoCompanionIsGeoJson[input] = geoJson;
    return inputs[name] = input;
  }

  List<GLField> _geoCompanionFields(GLGeoFilterOperator operator, GLType point) {
    if (operator == GLGeoFilterOperator.near) {
      return [
        _member(TokenInfo.ofString('center'), point),
        _member(TokenInfo.ofString('maxDistance'), _named('Float')),
        _member(TokenInfo.ofString('minDistance'), _named('Float')),
      ];
    }
    if (operator == GLGeoFilterOperator.withinBox) {
      return [
        _member(TokenInfo.ofString('southWest'), point),
        _member(TokenInfo.ofString('northEast'), point),
      ];
    }
    if (operator == GLGeoFilterOperator.withinPolygon) {
      return [_member(TokenInfo.ofString('points'), GLListType(point, false))];
    }
    if (operator == GLGeoFilterOperator.withinCircle) {
      return [
        _member(TokenInfo.ofString('center'), point),
        _member(TokenInfo.ofString('radius'), _named('Float', nullable: false)),
      ];
    }
    if (operator == GLGeoFilterOperator.nearSphere) {
      return [
        _member(TokenInfo.ofString('center'), point),
        _member(TokenInfo.ofString('maxDistance'), _named('Float')),
      ];
    }
    if (operator == GLGeoFilterOperator.within || operator == GLGeoFilterOperator.intersects) {
      return [_member(TokenInfo.ofString('geometry'), point)];
    }
    throw ParseException('${operator.name} is not a generated geo operator');
  }

  bool _mergesValue(String valueType) =>
      enums.containsKey(valueType) ? unionSupport.mergesEnums : unionSupport.mergesScalar(valueType);

  GLInputDefinition _comparisonType(String valueType, bool list, GLField usedBy) {
    final name = 'GL${valueType[0].toUpperCase()}${valueType.substring(1)}${list ? 'List' : ''}Filter';
    final existing = inputs[name];
    if (existing != null && generatedComparisonTypes.contains(existing)) {
      // An enum or scalar named `IntList` takes the name of the filter of an `Int` list.
      if (existing.fields.first.type.token == valueType && existing.hasField('size') == list) return existing;
      throw ParseException("Two filtered types need the generated name '$name'", info: usedBy.name);
    }
    if (getTokenByKey(name) != null) {
      throw ParseException("'$name' is the name of a generated type", info: getTokenByKey(name)!.tokenInfo);
    }
    final operators = [..._operatorsOf(valueType), if (list) ..._listOperators];
    final fields = [
      for (final operator in operators)
        _member(TokenInfo.ofString(operator.memberName), _operandType(operator, valueType))
    ];
    for (var i = 0; i < fields.length; i++) {
      filterOperators[fields[i]] = operators[i];
    }
    final input = GLInputDefinition(
        directives: [], name: usedBy.name.ofNewName(name), declaredName: name, fields: fields, extension: false);
    generatedComparisonTypes.add(input);
    return inputs[name] = input;
  }

  List<GLFilterOperator> _operatorsOf(String valueType) {
    if (_textTypes.contains(valueType)) return _textOperators;
    if (valueType == 'Boolean') return _booleanOperators;
    if (enums.containsKey(valueType)) return _equalityOperators;
    return isOrderedToken(valueType) ? _orderedOperators : _equalityOperators;
  }

  GLType _operandType(GLFilterOperator operator, String valueType) {
    switch (operator) {
      case GLFilterOperator.isIn:
      case GLFilterOperator.notIn:
      case GLFilterOperator.all:
        return GLListType(_named(valueType, nullable: false), true);
      case GLFilterOperator.isNull:
        return _named('Boolean');
      case GLFilterOperator.regex:
      case GLFilterOperator.regexOptions:
        return _named('String');
      case GLFilterOperator.size:
        return _named('Int');
      default:
        return _named(valueType);
    }
  }

  GLType _named(String token, {bool nullable = true}) => GLType(TokenInfo.ofString(token), nullable);

  GLField _member(TokenInfo name, GLType type) => GLField(name: name, type: type, arguments: [], directives: []);
}
