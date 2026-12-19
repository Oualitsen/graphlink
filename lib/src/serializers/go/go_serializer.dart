import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/serializers/go/go_data_serializer.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_geo_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/serializers/gl_mapping_serializer.dart';
import 'package:graphlink/src/model/scalar_codec.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_defaults_extension.dart';
import 'package:graphlink/src/graphql_string_literal.dart';
import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/go_code_gen_utils.dart';
import 'package:graphlink/src/model/gl_class_model.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_error.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_interface_definition.dart';
import 'package:graphlink/src/model/gl_rest_discriminator.dart';
import 'package:graphlink/src/model/gl_token.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/gl_token_with_fields.dart';
import 'package:graphlink/src/parser_extensions/gl_validation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';
import 'package:graphlink/src/serializers/gl_serializer.dart';
import 'package:graphlink/src/serializers/go/go_mapping_serializer.dart';

const _importBySelector = {
  'json': 'encoding/json',
  'fmt': 'fmt',
  'reflect': 'reflect',
  'context': 'context',
  'http': 'net/http',
  'sync': 'sync',
  'atomic': 'sync/atomic',
  'time': 'time',
  'bytes': 'bytes',
  'strings': 'strings',
  'strconv': 'strconv',
  'io': 'io',
  'errors': 'errors',
  'hex': 'encoding/hex',
  'sha256': 'crypto/sha256',
  'rand': 'math/rand',
  'sort': 'sort',
  'url': 'net/url',
  'multipart': 'mime/multipart',
  'textproto': 'net/textproto',
  'os': 'os',
  'big': 'math/big',
  'math': 'math',
  'fnv': 'hash/fnv',
  'filepath': 'path/filepath',
  'mime': 'mime',
  'websocket': 'github.com/coder/websocket',
  'uuid': 'github.com/google/uuid',
  'regexp': 'regexp',
};

const _jsonTypeReaders = {
  'String': 'glString',
  'Int': 'glInt',
  'Double': 'glFloat64',
  'Bool': 'glBool',
  'Map': 'glMapAny',
  'List': 'glListAny',
};

const _jsonTypeGoTypes = {
  'String': 'string',
  'Int': 'int',
  'Double': 'float64',
  'Bool': 'bool',
  'Map': 'map[string]any',
  'List': '[]any',
};

class GoSerializer extends GLSerializer {
  @override
  late final GLMappingSerializer mapping = GoMappingSerializer(this);

  final codeGenUtils = GoCodeGenUtils();

  final String packageName;

  @override
  Map<String, String> get defaultTypeMap => const {
        'ID': 'string',
        'String': 'string',
        'Float': 'float64',
        'Int': 'int',
        'Boolean': 'bool',
        'Null': 'any',
        'Long': 'int64',
        'gqlMapStrObj': 'map[string]any',
        'dynamicValue': 'any',
        'void': '',
      };

  GoSerializer(
    super.grammar, {
    this.packageName = 'graphlink',
    super.typeMapOverrides = const {},
    super.importPrefix = '',
  });

  // ── Types ──────────────────────────────────────────────────────────────────

  bool isInterfaceLike(String token) =>
      grammar.interfaces.containsKey(token) ||
      grammar.projectedInterfaces.containsKey(token) ||
      grammar.unions.containsKey(token);

  String _baseTypeName(GLType def) {
    final token = def.token;
    return getTypeNameFromGQExternal(token) ?? resolveCodeName(token);
  }

  /// True for Go types whose zero value already encodes "absent".
  bool _isNilable(GLType def) {
    if (def is GLListType || def is GLMapType) return true;
    final name = _baseTypeName(def);
    return name == 'any' || name.startsWith('map[') || name.startsWith('[]') || isInterfaceLike(def.token);
  }

  bool usesPointer(GLType def) => def.nullable && !_isNilable(def);

  @override
  String serializeType(GLType def) {
    if (def is GLVoidType) return '';
    final base = nonPointerType(def);
    return usesPointer(def) ? '*$base' : base;
  }

  String nonPointerType(GLType def) {
    if (def is GLMapType) return 'map[${serializeType(def.keyType)}]${serializeType(def.valueType)}';
    if (def is GLListType) return '[]${serializeType(def.inlineType)}';
    return _baseTypeName(def);
  }

  @override
  String stringLiteral(String value) =>
      '"${escapeStringBody(value, quote: '"', control: (unit) => '\\x${unit.toRadixString(16).padLeft(2, '0')}')}"';

  @override
  String serializeFieldDeprecation(GLField field) {
    if (!field.isDeprecated) return '';
    final reason = (field.deprecationReason ?? 'No longer supported').replaceAll(RegExp(r'[\r\n]+'), ' ');
    return '// Deprecated: $reason\n';
  }

  @override
  String serializeEnumValueDeprecation(GLEnumValue value) {
    if (!value.isDeprecated) return '';
    final reason = (value.deprecationReason ?? 'No longer supported').replaceAll(RegExp(r'[\r\n]+'), ' ');
    return '// Deprecated: $reason';
  }

  // ── Enums ──────────────────────────────────────────────────────────────────

  String enumConstantName(GLEnumDefinition def, GLEnumValue value) => '${def.codeName}${value.codeName.firstUp}';

  @override
  String doSerializeEnumDefinition(GLEnumDefinition def) {
    final name = def.codeName;
    final unknown = def.unknownValue;
    final known = def.values;
    final constants = def.allValues.map(doSerializeEnumValueFor(def)).join('\n');
    final knownNames = known.map((v) => enumConstantName(def, v)).join(', ');
    final toJson = codeGenUtils.createMethod(
      receiver: 'v $name',
      methodName: 'ToJson',
      returnType: '(string, error)',
      statements: [
        if (known.isNotEmpty)
          codeGenUtils.ifStatement(
            condition: 'v == ${knownNames.split(', ').join(' || v == ')}',
            ifBlockStatements: ['return string(v), nil'],
          ),
        'return "", fmt.Errorf("$name %q cannot be serialized", string(v))',
      ],
    );
    final fromJson = codeGenUtils.createMethod(
      methodName: '${name}FromJson',
      arguments: ['value any'],
      returnType: '($name, error)',
      statements: [
        's, err := glString(value)',
        codeGenUtils.ifStatement(condition: 'err != nil', ifBlockStatements: ['return "", err']),
        if (known.isNotEmpty)
          codeGenUtils.switchStatement(
            expression: '$name(s)',
            cases: [GoCaseBranch(caseValue: knownNames, statement: 'return $name(s), nil')],
          ),
        if (unknown != null)
          'return ${enumConstantName(def, unknown)}, nil'
        else
          'return "", fmt.Errorf("invalid $name: %s", s)',
      ],
    );
    final marshal = codeGenUtils.createMethod(
      receiver: 'v $name',
      methodName: 'MarshalJSON',
      returnType: '([]byte, error)',
      statements: [
        's, err := v.ToJson()',
        codeGenUtils.ifStatement(condition: 'err != nil', ifBlockStatements: ['return nil, err']),
        'return json.Marshal(s)',
      ],
    );
    final unmarshal = codeGenUtils.createMethod(
      receiver: 'v *$name',
      methodName: 'UnmarshalJSON',
      returnType: 'error',
      arguments: ['data []byte'],
      statements: [
        'value, err := glParseJson(data)',
        codeGenUtils.ifStatement(condition: 'err != nil', ifBlockStatements: ['return err']),
        codeGenUtils.ifStatement(condition: 'value == nil', ifBlockStatements: ['return nil']),
        'decoded, err := ${name}FromJson(value)',
        codeGenUtils.ifStatement(condition: 'err != nil', ifBlockStatements: ['return err']),
        '*v = decoded',
        'return nil',
      ],
    );
    return [
      'type $name string',
      'const (\n${constants.identGo()}\n)',
      toJson,
      fromJson,
      marshal,
      unmarshal,
      if (grammar.hasStoreForm(def)) ..._enumStoreFunctions(def),
    ].join('\n\n');
  }

  List<String> _enumStoreFunctions(GLEnumDefinition def) {
    final name = def.codeName;
    final unknown = def.unknownValue;
    return [
      codeGenUtils.createMethod(receiver: 'v $name', methodName: 'ToStore', returnType: '(string, error)', statements: [
        'result, err := v.ToJson()',
        'return result, glInvalidErr(err)',
      ]),
      codeGenUtils.createMethod(
        methodName: '${name}FromStore',
        arguments: ['value any'],
        returnType: '($name, error)',
        statements: [
          'result, err := ${name}FromJson(value)',
          codeGenUtils.ifStatement(condition: 'err != nil', ifBlockStatements: ['return "", glDecodeErr(err)']),
          if (unknown != null)
            codeGenUtils.ifStatement(
              condition: 'result == ${enumConstantName(def, unknown)}',
              ifBlockStatements: ['return "", glDecode("unknown $name value in the stored document: %v", value)'],
            ),
          'return result, nil',
        ],
      ),
    ];
  }

  String Function(GLEnumValue) doSerializeEnumValueFor(GLEnumDefinition def) => (value) {
        final deprecation = serializeEnumValueDeprecation(value);
        final line = '${enumConstantName(def, value)} ${def.codeName} = ${stringLiteral(value.value.token)}';
        return deprecation.isEmpty ? line : '$deprecation\n$line';
      };

  @override
  String doSerializeEnumValue(GLEnumValue value) => value.codeName;

  // ── Fields ─────────────────────────────────────────────────────────────────

  @override
  String doSerializeField(GLField def, bool immutable, bool isTypeField, {bool isOverride = false}) =>
      '${def.codeName} ${serializeType(def.type)} `json:"${def.name.token}"`';

  List<GLField> serializableFields(dynamic def) =>
      (def.getSerializableFields(grammar.mode) as List<GLField>).where((f) => serializeField(f, true, true).isNotEmpty).toList();

  String _fieldLines(List<GLField> fields, {bool omitEmpty = false}) => fields.map((f) {
        final line = serializeField(f, true, true).trimRight();
        return omitEmpty ? line.replaceFirst('`json:"${f.name.token}"`', '`json:"${f.name.token},omitempty"`') : line;
      }).join('\n');

  // ── Inputs ─────────────────────────────────────────────────────────────────

  @override
  String doSerializeInputDefinition(GLInputDefinition def) {
    final fields = serializableFields(def);
    final withDefaults = fields.where((f) => f.initialValue != null).toList();
    return [
      codeGenUtils.structDecl(def.codeName, [_fieldLines(fields)]),
      if (withDefaults.isNotEmpty) _constructorWithDefaults(def.codeName, withDefaults),
      ..._jsonBlocks(def, def.codeName, fields, omitUnset: def.isOneOf),
      ...GoDataSerializer(this).inputMethods(def),
      ...generateMappingMethods(def),
    ].join('\n\n');
  }

  String _constructorWithDefaults(String name, List<GLField> withDefaults) {
    final assignments = withDefaults
        .map((f) => '${f.codeName}: ${serializeDefaultLiteral(f.type, f.initialValue)},')
        .join('\n');
    return codeGenUtils.createMethod(
      methodName: 'New$name',
      returnType: name,
      statements: ['return $name{\n${assignments.identGo()}\n}'],
    );
  }

  // ── Types & interfaces ─────────────────────────────────────────────────────

  Set<String> allInterfaceTokens(GLTypeDefinition def) {
    final result = <String>{};
    void visit(String token) {
      if (!result.add(token)) return;
      final iface = grammar.interfaces[token] ?? grammar.projectedInterfaces[token];
      iface?.interfaceNames.forEach((n) => visit(n.token));
    }

    for (var n in def.interfaceNames) {
      visit(n.token);
    }
    return result;
  }

  GLInterfaceDefinition? _interfaceFor(String token) =>
      grammar.interfaces[token] ?? grammar.projectedInterfaces[token];

  @override
  String doSerializeTypeDefinition(GLTypeDefinition def) {
    if (def is GLInterfaceDefinition) return _serializeInterface(def);
    final name = def.codeName;
    final fields = serializableFields(def);
    final blocks = <String>[
      codeGenUtils.structDecl(name, [_fieldLines(fields)]),
    ];
    final getters = <String>{};
    for (final token in allInterfaceTokens(def)) {
      final iface = _interfaceFor(token);
      final ifaceName = iface?.codeName ?? resolveCodeName(token);
      blocks.add(codeGenUtils.createMethod(receiver: 'v $name', methodName: 'Is$ifaceName'));
      if (iface == null) continue;
      for (final f in serializableFields(iface)) {
        final own = fields.where((o) => o.name.token == f.name.token).firstOrNullGl;
        if (own == null || !getters.add(f.name.token)) continue;
        blocks.add(_getter(name, own, f));
      }
    }
    blocks.addAll(_jsonBlocks(def, name, fields, typename: def.jsonTypeName));
    if (grammar.isGeoType(def)) blocks.addAll(_geoJsonStoreBlocks(def, name));
    if (!grammar.isGeoType(def) && grammar.isStoreType(def)) {
      blocks.addAll(_storeBlocks(def.token, name, fields.where((f) => !grammar.isResolved(f)).toList(), fields));
    }
    final identity = def.getIdentityFields(grammar);
    if (identity.isNotEmpty) blocks.add(_equals(name, fields, identity));
    blocks.addAll(generateMappingMethods(def));
    return blocks.join('\n\n');
  }

  String _getter(String typeName, GLField own, GLField declared) {
    final ownType = serializeType(own.type);
    final declaredType = serializeType(declared.type);
    final accessor = 'v.${own.codeName}';
    final String body;
    if (ownType == declaredType) {
      body = 'return $accessor';
    } else if (declaredType == '*$ownType') {
      body = 'copied := $accessor\nreturn &copied';
    } else if (ownType == '*$declaredType') {
      body = '${codeGenUtils.ifStatement(
            condition: '$accessor == nil',
            ifBlockStatements: ['var zero $declaredType', 'return zero'],
          )}\nreturn *$accessor';
    } else {
      body = 'return $accessor';
    }
    return codeGenUtils.createMethod(
      receiver: 'v $typeName',
      methodName: 'Get${declared.codeName}',
      returnType: declaredType,
      statements: [body],
    );
  }

  String _equals(String name, List<GLField> fields, Set<String> identityWireNames) {
    final names = identityWireNames
        .map((wire) => fields.where((f) => f.name.token == wire).firstOrNullGl?.codeName)
        .whereType<String>()
        .toList();
    if (names.isEmpty) return '';
    return codeGenUtils.createMethod(
      receiver: 'v $name',
      methodName: 'Equals',
      arguments: ['other $name'],
      returnType: 'bool',
      statements: ['return ${names.map((n) => 'reflect.DeepEqual(v.$n, other.$n)').join(' && ')}'],
    );
  }

  // ── Polymorphic decoding ───────────────────────────────────────────────────

  bool isPolymorphic(GLType type) => _isPolymorphic(type);

  bool _isPolymorphic(GLType type) {
    if (type is GLMapType) return false;
    final inner = type.inlineType;
    if (type is GLListType) return _isPolymorphic(inner);
    return isInterfaceLike(type.token);
  }

  String decoderFor(GLType type) {
    if (type is GLListType) {
      final elem = serializeType(type.inlineType);
      return 'func(r json.RawMessage) ([]$elem, error) {\n'
          '\treturn glDecodeList(r, ${decoderFor(type.inlineType).identGo().trimLeft()})\n'
          '}';
    }
    return 'unmarshal${resolveCodeName(type.token)}';
  }

  // ── Explicit ToJson / FromJson ─────────────────────────────────────────────

  List<String> _jsonBlocks(GLTokenWithFields def, String name, List<GLField> fields, {String? typename, bool omitUnset = false}) {
    final owner = def.token;
    return [
        if (emitsToJson(def)) _toJsonMethod(owner, name, fields, typename: typename, omitUnset: omitUnset),
        if (emitsFromJson(def)) _fromJsonFunction(owner, name, fields),
        if (emitsToJson(def)) codeGenUtils.createMethod(
          receiver: 'v $name',
          methodName: 'MarshalJSON',
          returnType: '([]byte, error)',
          statements: [
            'm, err := v.ToJson()',
            codeGenUtils.ifStatement(condition: 'err != nil', ifBlockStatements: ['return nil, err']),
            'return m.MarshalJSON()',
          ],
        ),
        if (emitsFromJson(def)) codeGenUtils.createMethod(
          receiver: 'v *$name',
          methodName: 'UnmarshalJSON',
          arguments: ['data []byte'],
          returnType: 'error',
          statements: [
            'value, err := glParseJson(data)',
            codeGenUtils.ifStatement(condition: 'err != nil', ifBlockStatements: ['return err']),
            codeGenUtils.ifStatement(condition: 'value == nil', ifBlockStatements: ['return nil']),
            'decoded, err := glObject(${name}FromJson)(value)',
            codeGenUtils.ifStatement(condition: 'err != nil', ifBlockStatements: ['return err']),
            '*v = decoded',
            'return nil',
          ],
        ),
      ];
  }

  // `toStore` / `fromStore` reuse the JSON walk with the stored keys and tags.
  bool _storing = false;
  GLStoreTag? _tag;

  List<String> _storeBlocks(String owner, String name, List<GLField> stored, List<GLField> fields) {
    _storing = true;
    try {
      return [_toJsonMethod(owner, name, stored), _fromJsonFunction(owner, name, fields)];
    } finally {
      _storing = false;
    }
  }

  List<String> _geoJsonStoreBlocks(GLTypeDefinition def, String name) {
    final owner = def.token;
    final coordinates = def.fields.single;
    final typeName = grammar.geoJsonTypeName(grammar.geoKindOfType(def)!);
    _storing = true;
    try {
      return [_geoJsonToStore(owner, name, coordinates, typeName), _fromJsonFunction(owner, name, [coordinates])];
    } finally {
      _storing = false;
    }
  }

  String _geoJsonToStore(String owner, String name, GLField coordinates, String typeName) {
    final key = stringLiteral(_wireKeyOf(coordinates));
    final access = 'v.${coordinates.codeName}';
    final encoder = _forField(coordinates, () => _encoder(coordinates.type));
    final statements = <String>[
      'm.Set("type", ${stringLiteral(typeName)})',
      if (encoder == null)
        'm.Set($key, $access)'
      else ...[
        codeGenUtils.ifStatement(
          condition: 'value, err = $encoder($access); err != nil',
          ifBlockStatements: ['return JsonObject{}, glFieldError(${stringLiteral(owner)}, $key, err)'],
        ),
        'm.Set($key, value)',
      ],
    ];
    return codeGenUtils.createMethod(
      receiver: 'v $name',
      methodName: 'ToStore',
      returnType: '(JsonObject, error)',
      statements: [
        codeGenUtils.constDecl('m', 'NewJsonObject()'),
        if (encoder != null) ...['var value any', 'var err error'],
        ...statements,
        'return m, nil',
      ],
    );
  }

  T _forField<T>(GLField field, T Function() build, {GLStoreTag? tag}) {
    _tag = _storing ? tag ?? grammar.storeTagOf(field) : null;
    try {
      return build();
    } finally {
      _tag = null;
    }
  }

  String _wireKeyOf(GLField field) {
    if (!_storing) return field.name.token;
    return grammar.columnsPrefixOf(field) ?? grammar.storedNameOf(field);
  }

  bool _storesColumns(GLField field) => _storing && grammar.isColumns(field);

  String _toJsonMethod(String owner, String name, List<GLField> fields, {String? typename, bool omitUnset = false}) {
    final statements = <String>[
      if (typename != null) 'm.Set("__typename", ${stringLiteral(typename)})',
    ];
    var needsConversion = false;
    for (final f in fields) {
      final key = stringLiteral(_wireKeyOf(f));
      final access = 'v.${f.codeName}';
      final encoder = _forField(f, () => _encoder(f.type));
      final List<String> set;
      if (encoder == null) {
        set = ['m.Set($key, $access)'];
      } else {
        needsConversion = true;
        set = [
          codeGenUtils.ifStatement(
            condition: 'value, err = $encoder($access); err != nil',
            ifBlockStatements: ['return JsonObject{}, glFieldError(${stringLiteral(owner)}, $key, err)'],
          ),
          _storesColumns(f) ? 'GLStoreSetColumns(&m, $key, value)' : 'm.Set($key, value)',
        ];
      }
      if (omitUnset) {
        statements.add(codeGenUtils.ifStatement(condition: '$access != nil', ifBlockStatements: set));
      } else {
        statements.addAll(set);
      }
    }
    return codeGenUtils.createMethod(
      receiver: 'v $name',
      methodName: _storing ? 'ToStore' : 'ToJson',
      returnType: '(JsonObject, error)',
      statements: [
        codeGenUtils.constDecl('m', 'NewJsonObject()'),
        if (needsConversion) ...['var value any', 'var err error'],
        ...statements,
        'return m, nil',
      ],
    );
  }

  String serializeErrorDefinition(GLErrorDefinition def) {
    final type = def.type;
    final name = type.codeName;
    final fields = serializableFields(type);
    const base = 'GraphLinkDomainError';
    final decoding = [
      for (final f in fields)
        codeGenUtils.ifStatement(
          condition: 'v.${f.codeName}, err = ${_decoder(f.type)}(m[${stringLiteral(f.name.token)}]); err != nil',
          ifBlockStatements: ['return nil, glFieldError(${stringLiteral(name)}, ${stringLiteral(f.name.token)}, err)'],
        ),
    ];
    return assembleFile([
      codeGenUtils.structDecl(name, [base, if (fields.isNotEmpty) _fieldLines(fields)]),
      codeGenUtils.createMethod(
        receiver: 'v *$name',
        methodName: 'Error',
        returnType: 'string',
        statements: [
          codeGenUtils.ifStatement(
            condition: 'v.Message == ""',
            ifBlockStatements: ['return ${stringLiteral(name)}'],
          ),
          'return ${stringLiteral('$name: ')} + v.Message',
        ],
      ),
      codeGenUtils.createMethod(
        methodName: '${name}FromJson',
        arguments: ['m map[string]any', 'message string'],
        returnType: '(*$name, error)',
        statements: [
          'v := &$name{$base: $base{Message: message}}',
          if (fields.isNotEmpty) 'var err error',
          ...decoding,
          'return v, nil',
        ],
      ),
    ].join('\n\n'));
  }

  List<String> _requiredFieldChecks(String owner, String name, List<GLField> fields) {
    return [
      for (final field in fields)
        if (!field.type.nullable && field.initialValue == null && !_storesColumns(field))
          codeGenUtils.ifStatement(
            condition: 'm[${stringLiteral(_wireKeyOf(field))}] == nil',
            ifBlockStatements: [
              'return $name{}, ${_storing ? 'glStoreFieldError' : 'glFieldError'}(${stringLiteral(owner)}, ${stringLiteral(_wireKeyOf(field))}, glErrNull)',
            ],
          ),
    ];
  }

  String _fromJsonFunction(String owner, String name, List<GLField> fields) {
    final statements = <String>[];
    for (final f in fields) {
      final key = stringLiteral(_wireKeyOf(f));
      var decoder = _forField(f, () => _decoder(f.type));
      if (f.initialValue != null && !f.type.nullable) decoder = 'glNilable($decoder)';
      final source = _storesColumns(f) ? 'GLStoreColumns${f.type.nullable ? 'OrNull' : ''}(m, $key)' : 'm[$key]';
      statements.add(codeGenUtils.ifStatement(
        condition: 'v.${f.codeName}, err = $decoder($source); err != nil',
        ifBlockStatements: ['return $name{}, ${_storing ? 'glStoreFieldError' : 'glFieldError'}(${stringLiteral(owner)}, $key, err)'],
      ));
    }
    return codeGenUtils.createMethod(
      methodName: _storing ? '${name}FromStore' : '${name}FromJson',
      arguments: ['m map[string]any'],
      returnType: '($name, error)',
      statements: [
        ..._requiredFieldChecks(owner, name, fields),
        'var v $name',
        if (fields.isNotEmpty) 'var err error',
        ...statements,
        'return v, nil',
      ],
    );
  }

  @override
  String scalarFromJson(GLScalarCodec codec, String json, {required bool nullable, GLImportSink? context}) => codec.decode(json);

  @override
  String scalarToJson(GLScalarCodec codec, String value, {required bool nullable}) => codec.encode(value);

  String _decoder(GLType type) {
    final base = _baseDecoder(type);
    if (!type.nullable) return base;
    return usesPointer(type) ? 'glPtr($base)' : 'glNilable($base)';
  }

  String _baseDecoder(GLType type) {
    if (type is! GLMapType && type is GLListType) return 'glList(${_decoder(type.inlineType)})';
    final tag = _tag;
    final decoder = _leafDecoder(type);
    return tag == null ? decoder : 'glStoreRead(GLStore${tag.read.firstUp}, $decoder)';
  }

  String _leafDecoder(GLType type) {
    if (type is GLMapType) return 'glViaJson[${nonPointerType(type)}]';
    final token = type.token;
    final codec = fromJsonCodecOf(type);
    if (codec != null) {
      final jsonType = codec.jsonType;
      if (jsonType != null) {
        return 'glThen(${_jsonTypeReaders[jsonType]}, func(v ${_jsonTypeGoTypes[jsonType]}) ${_baseTypeName(type)} { return ${scalarFromJson(codec, 'v', nullable: false)} })';
      }
      return 'func(v any) (${_baseTypeName(type)}, error) { return ${scalarFromJson(codec, 'v', nullable: false)}, nil }';
    }
    if (grammar.isEnum(token)) return '${resolveCodeName(token)}${_storing ? 'FromStore' : 'FromJson'}';
    if (isInterfaceLike(token)) return '${resolveCodeName(token)}FromJson';
    if (grammar.isProjectableType(token)) return 'glObject(${resolveCodeName(token)}${_storing ? 'FromStore' : 'FromJson'})';
    final goType = _baseTypeName(type);
    switch (goType) {
      case 'string':
        return 'glString';
      case 'int':
        return 'glInt';
      case 'int64':
        return 'glInt64';
      case 'float64':
        return 'glFloat64';
      case 'bool':
        return 'glBool';
      case 'any':
        return 'glAny';
    }
    return 'glViaJson[$goType]';
  }

  // Go reports failures as values, so both expressions are calls returning `(value, error)`
  // built from the same nullable-aware decoder/encoder combinators; a type that needs no
  // conversion encodes to the bare value.
  @override
  String toJsonExpr(GLType type, String value, {int depth = 0, GLImportSink? context}) {
    final encoder = _encoder(type);
    return encoder == null ? value : '$encoder($value)';
  }

  @override
  String fromJsonExpr(GLType type, String json, {int depth = 0, GLImportSink? context}) => '${_decoder(type)}($json)';

  /// The encoder of [type] in store form, with the tag of [field]; null when the value is stored as it is.
  String? storeEncoder(GLType type, {GLField? field, GLStoreTag? tag}) => _inStore(field, () => _encoder(type), tag: tag);

  /// The decoder of [type] in store form, with the tag of [field].
  String storeDecoder(GLType type, {GLField? field}) => _inStore(field, () => _decoder(type));

  T _inStore<T>(GLField? field, T Function() build, {GLStoreTag? tag}) {
    _storing = true;
    try {
      return field == null ? build() : _forField(field, build, tag: tag);
    } finally {
      _storing = false;
    }
  }

  String? _encoder(GLType type) {
    if (type is GLMapType) return null;
    String? base;
    if (type is GLListType) {
      final element = _encoder(type.inlineType);
      if (element == null) return null;
      return 'glEncList($element)';
    }
    final token = type.token;
    final codec = toJsonCodecOf(type);
    if (codec != null) {
      base = 'func(v ${_baseTypeName(type)}) (any, error) { return ${scalarToJson(codec, 'v', nullable: false)}, nil }';
    } else if (grammar.isEnum(token)) {
      base = '${_storing ? 'glEncStoreEnum' : 'glEncEnum'}[${resolveCodeName(token)}]';
    } else if (isInterfaceLike(token) || grammar.isProjectableType(token)) {
      base = '${_storing ? 'glEncStore' : 'glEncObject'}[${resolveCodeName(token)}]';
    }
    final tag = _tag;
    if (tag != null) base = 'glStoreWrite(GLStore${tag.write.firstUp}, ${base ?? 'glEncSelf[${_baseTypeName(type)}]'})';
    if (base == null) return null;
    return usesPointer(type) ? 'glEncPtr($base)' : base;
  }

  String _serializeInterface(GLInterfaceDefinition interface) {
    final name = interface.codeName;
    final fields = serializableFields(interface);
    final parents = interface.interfaces.map((e) => e.codeName).toList();
    final members = <String>[
      ...parents,
      'Is$name()',
      if (emitsToJson(interface)) 'ToJson() (JsonObject, error)',
      ...fields.map((f) => 'Get${f.codeName}() ${serializeType(f.type)}'),
    ];
    final blocks = <String>[codeGenUtils.interfaceDecl(name, members)];
    final implementations = interface.getSerializableImplementations(mode);
    if (emitsFromJson(interface) && implementations.isNotEmpty) {
      blocks.add(interface.syntheticImplementation != null
          ? serializeSyntheticInterfaceFromJson(interface)
          : _dispatchFunction(name, implementations, grammar.restDiscriminators[interface.token]));
    }
    return blocks.join('\n\n');
  }

  @override
  String serializeSyntheticInterfaceFromJson(GLInterfaceDefinition interface) {
    final name = interface.codeName;
    return [
      codeGenUtils.createMethod(
        methodName: '${name}FromJson',
        arguments: ['value any'],
        returnType: '($name, error)',
        statements: ['return glObject(${interface.syntheticImplementation!.codeName}FromJson)(value)'],
      ),
      _unmarshalWrapper(name),
    ].join('\n\n');
  }

  String _unmarshalWrapper(String name) => codeGenUtils.createMethod(
        methodName: 'unmarshal$name',
        arguments: ['data json.RawMessage'],
        returnType: '($name, error)',
        statements: [
          codeGenUtils.ifStatement(condition: 'glIsNull(data)', ifBlockStatements: ['return nil, nil']),
          'value, err := glParseJson(data)',
          codeGenUtils.ifStatement(condition: 'err != nil', ifBlockStatements: ['return nil, err']),
          'return ${name}FromJson(value)',
        ],
      );

  String _dispatchFunction(String name, Set<GLTypeDefinition> implementations, [GLRestDiscriminator? discriminator]) {
    String wire(GLTypeDefinition impl) => impl.derivedFromType?.tokenInfo.token ?? impl.tokenInfo.token;
    GoCaseBranch branch(String value, GLTypeDefinition impl) =>
        GoCaseBranch(caseValue: stringLiteral(value), statement: 'return ${impl.codeName}FromJson(m)');
    final typenameCases = [for (final impl in implementations) branch(wire(impl), impl)];
    final statements = <String>[
      codeGenUtils.ifStatement(condition: 'value == nil', ifBlockStatements: ['return nil, glErrNull']),
      'm, ok := value.(map[string]any)',
      codeGenUtils.ifStatement(
        condition: '!ok',
        ifBlockStatements: ['return nil, fmt.Errorf("expected an object, got %T", value)'],
      ),
      if (discriminator == null)
        codeGenUtils.switchStatement(
          expression: 'glStringOf(m["__typename"])',
          cases: typenameCases,
          defaultStatements: [
            'return nil, fmt.Errorf("Invalid type %s. %s does not implement $name or not defined", glStringOf(m["__typename"]), glStringOf(m["__typename"]))',
          ],
        )
      else ...[
        codeGenUtils.switchStatement(expression: 'glStringOf(m["__typename"])', cases: typenameCases),
        'discriminator := glStringOf(m[${stringLiteral(discriminator.field)}])',
        codeGenUtils.switchStatement(
          expression: 'discriminator',
          cases: [for (final impl in implementations) branch(discriminator.valueByType[wire(impl)] ?? wire(impl), impl)],
          defaultStatements: [
            'return nil, fmt.Errorf(${stringLiteral('Cannot decode $name: unknown or missing "${discriminator.field}" value (%s)')}, discriminator)',
          ],
        ),
      ],
    ];
    return [
      codeGenUtils.createMethod(
        methodName: '${name}FromJson',
        arguments: ['value any'],
        returnType: '($name, error)',
        statements: statements,
      ),
      _unmarshalWrapper(name),
    ].join('\n\n');
  }

  // ── Default literals ───────────────────────────────────────────────────────

  @override
  String serializeDefaultLiteral(GLType type, Object? value, {bool needsConst = false}) {
    if (value == null) return 'nil';
    final literal = _literalFor(type, value);
    return usesPointer(type) ? 'Ptr[${nonPointerType(type)}]($literal)' : literal;
  }

  String _literalFor(GLType type, Object value) {
    if (value is bool || value is int || value is double) return '$value';
    if (value is List) {
      final innerType = type.inlineType;
      final items = value.map((e) => serializeDefaultLiteral(innerType, e)).join(', ');
      return '${nonPointerType(type)}{$items}';
    }
    if (value is Map) {
      final inputDef = grammar.inputs[type.token];
      final args = grammar.completeInputDefault(type.token, value).entries.map((e) {
        final field = inputDef?.fields.firstWhere((f) => f.name.token == e.key);
        final fieldType = field?.type ?? type;
        final key = field?.codeName ?? e.key;
        return '$key: ${serializeDefaultLiteral(fieldType, e.value)}';
      }).join(', ');
      return '${resolveCodeName(type.token)}{$args}';
    }
    if (value is String) {
      final enumDef = grammar.enums[type.token];
      if (enumDef != null) {
        return '${enumDef.codeName}${grammar.enumConstantName(type.token, value).firstUp}';
      }
      return stringLiteral(decodeGraphqlString(value));
    }
    return stringLiteral('$value');
  }

  // ── @glMapsTo ──────────────────────────────────────────────────────────────

  static const _buildConstraintSuffixes = {
    'aix', 'android', 'darwin', 'dragonfly', 'freebsd', 'hurd', 'illumos', 'ios', 'js', 'linux', 'nacl', 'netbsd',
    'openbsd', 'plan9', 'solaris', 'wasip1', 'windows', 'zos', '386', 'amd64', 'arm', 'arm64', 'loong64', 'mips',
    'mipsle', 'mips64', 'mips64le', 'ppc64', 'ppc64le', 'riscv64', 's390x', 'wasm', 'test',
  };

  String fileStem(String codeName) {
    final stem = codeName.toSnakeCaseWords();
    final last = stem.split('_').last;
    return _buildConstraintSuffixes.contains(last) ? '${stem}_gl' : stem;
  }

  @override
  String getFileNameFor(GLToken token) => '${fileStem(resolveCodeName(token.token))}.go';

  @override
  String serializeImportToken(GLToken token) => '';

  @override
  String serializeImport(String import) => import;

  @override
  String serializeWithImport(GLToken token, String data) => assembleFile(data);

  Set<String> _importsFor(String body) {
    final imports = <String>{};
    for (final match in RegExp(r'(?<![\w.$"])([a-z][a-z0-9]*)\.[A-Za-z]').allMatches(body)) {
      final path = _importBySelector[match.group(1)];
      if (path != null) imports.add(path);
    }
    return imports;
  }

  String assembleFile(String body, {Set<String> extraImports = const {}}) {
    final imports = {..._importsFor(body), ...extraImports}.toList()..sort();
    final importBlock = imports.isEmpty
        ? ''
        : imports.length == 1
            ? 'import "${imports.first}"\n\n'
            : 'import (\n${imports.map((i) => '"$i"').join('\n').identGo()}\n)\n\n';
    return 'package $packageName\n\n$importBlock${body.trim()}\n';
  }

  @override
  String serializeGlClass(GLClassModel theClass, {bool withImports = true}) {
    if (!withImports) return theClass.body.trim();
    final extra = theClass.imports.map(_unquoteImport).where((i) => i.isNotEmpty).toSet();
    return assembleFile(theClass.body, extraImports: extra);
  }

  String _unquoteImport(String line) {
    final match = RegExp(r'"([^"]+)"').firstMatch(line);
    return match?.group(1) ?? '';
  }
}

extension _FirstOrNullGl<T> on Iterable<T> {

  T? get firstOrNullGl => isEmpty ? null : first;
}
