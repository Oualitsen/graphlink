import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/go_code_gen_utils.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_interface_definition.dart';
import 'package:graphlink/src/model/gl_rest_discriminator.dart';
import 'package:graphlink/src/model/gl_token.dart';
import 'package:graphlink/src/model/gl_token_with_fields.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/scalar_codec.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_geo_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_validation_extension.dart';
import 'package:graphlink/src/serializers/go/go_serializer.dart';
import 'package:graphlink/src/serializers/json_codec.dart';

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

/// The Go conversion functions of types, inputs, enums and interfaces, in the wire form (`ToJson` / `FromJson`) and
/// in the store form (`ToStore` / `FromStore`).
///
/// Go reports failures as values, so a conversion is an encoder or a decoder: a function returning `(value, error)`
/// composed from combinators, not an expression. [toExpr] and [fromExpr] apply them; the expression hooks of the
/// base are not used.
class GoJsonCodec extends GLJsonCodec {
  final GoSerializer serializer;

  GoJsonCodec(this.serializer) : super(serializer);

  GoCodeGenUtils get _utils => serializer.codeGenUtils;

  String _literal(String value) => serializer.stringLiteral(value);

  Never _unsupported() => throw UnsupportedError('Go composes encoders and decoders, see encoder and decoder');

  @override
  String wireKeyOf(GLCodecScope scope, GLField field) =>
      scope.storing ? grammar.columnsPrefixOf(field) ?? grammar.storedNameOf(field) : field.name.token;

  @override
  String listToJson(GLType list, String value, String element, String body, GLImportSink? context) => _unsupported();

  @override
  String listFromJson(GLCodecScope scope, GLType list, String json, String element, String body, GLImportSink? context) =>
      _unsupported();

  @override
  String modelToJson(GLCodecScope scope, GLType type, String value) => _unsupported();

  @override
  String enumFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) => _unsupported();

  @override
  String modelFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) => _unsupported();

  @override
  String plainFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) => _unsupported();

  @override
  String scalarFromJson(GLCodecScope scope, GLScalarCodec codec, String json, {required bool nullable, GLImportSink? context}) =>
      codec.decode(json);

  @override
  String scalarToJson(GLScalarCodec codec, String value, {required bool nullable}) => codec.encode(value);

  @override
  String toExpr(GLType type, String value, {GLCodecScope scope = const GLCodecScope(), int depth = 0, GLImportSink? context}) {
    final encoded = encoder(scope, type);
    return encoded == null ? value : '$encoded($value)';
  }

  @override
  String fromExpr(GLType type, String json, {GLCodecScope scope = const GLCodecScope(), int depth = 0, GLImportSink? context}) =>
      '${decoder(scope, type)}($json)';

  /// The encoder of [type] in store form, with the tag of [field]; null when the value is stored as it is.
  String? storeEncoder(GLType type, {GLField? field, GLStoreTag? tag}) =>
      encoder(field == null ? const GLCodecScope.store() : storeScopeOf(field, tag: tag), type);

  /// The decoder of [type] in store form, with the tag of [field].
  String storeDecoder(GLType type, {GLField? field}) =>
      decoder(field == null ? const GLCodecScope.store() : storeScopeOf(field), type);

  String decoder(GLCodecScope scope, GLType type) {
    final base = _baseDecoder(scope, type);
    if (!type.nullable) return base;
    return serializer.usesPointer(type) ? 'glPtr($base)' : 'glNilable($base)';
  }

  String _baseDecoder(GLCodecScope scope, GLType type) {
    if (type is! GLMapType && type is GLListType) return 'glList(${decoder(scope, type.inlineType)})';
    final tag = scope.tag;
    final leaf = _leafDecoder(scope, type);
    return tag == null ? leaf : 'glStoreRead(GLStore${tag.read.firstUp}, $leaf)';
  }

  String _leafDecoder(GLCodecScope scope, GLType type) {
    if (type is GLMapType) return 'glViaJson[${serializer.nonPointerType(type)}]';
    final token = type.token;
    final codec = serializer.fromJsonCodecOf(type);
    final baseName = serializer.baseTypeName(type);
    if (codec != null) {
      final jsonType = codec.jsonType;
      final decoded = scalarFromJson(scope, codec, 'v', nullable: false);
      if (jsonType != null) {
        return 'glThen(${_jsonTypeReaders[jsonType]}, func(v ${_jsonTypeGoTypes[jsonType]}) $baseName { return $decoded })';
      }
      return 'func(v any) ($baseName, error) { return $decoded, nil }';
    }
    final suffix = scope.storing ? 'FromStore' : 'FromJson';
    final name = serializer.resolveCodeName(token);
    if (grammar.isEnum(token)) return '$name$suffix';
    if (serializer.isInterfaceLike(token)) return '${name}FromJson';
    if (grammar.isProjectableType(token)) return 'glObject($name$suffix)';
    switch (baseName) {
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
    return 'glViaJson[$baseName]';
  }

  String? encoder(GLCodecScope scope, GLType type) {
    if (type is GLMapType) return null;
    if (type is GLListType) {
      final element = encoder(scope, type.inlineType);
      return element == null ? null : 'glEncList($element)';
    }
    String? base;
    final token = type.token;
    final codec = serializer.toJsonCodecOf(type);
    if (codec != null) {
      base = 'func(v ${serializer.baseTypeName(type)}) (any, error) { return ${scalarToJson(codec, 'v', nullable: false)}, nil }';
    } else if (grammar.isEnum(token)) {
      base = '${scope.storing ? 'glEncStoreEnum' : 'glEncEnum'}[${serializer.resolveCodeName(token)}]';
    } else if (serializer.isInterfaceLike(token) || grammar.isProjectableType(token)) {
      base = '${scope.storing ? 'glEncStore' : 'glEncObject'}[${serializer.resolveCodeName(token)}]';
    }
    final tag = scope.tag;
    if (tag != null) base = 'glStoreWrite(GLStore${tag.write.firstUp}, ${base ?? 'glEncSelf[${serializer.baseTypeName(type)}]'})';
    if (base == null) return null;
    return serializer.usesPointer(type) ? 'glEncPtr($base)' : base;
  }

  String toMethod(String owner, String name, List<GLField> fields,
      {String? typename, bool omitUnset = false, GLCodecScope scope = const GLCodecScope()}) {
    final statements = <String>[
      if (typename != null) 'm.Set("__typename", ${_literal(typename)})',
    ];
    var needsConversion = false;
    for (final f in fields) {
      final key = _literal(wireKeyOf(scope, f));
      final access = 'v.${f.codeName}';
      final encoded = encoder(forField(scope, f), f.type);
      final List<String> set;
      if (encoded == null) {
        set = ['m.Set($key, $access)'];
      } else {
        needsConversion = true;
        set = [
          _utils.ifStatement(
            condition: 'value, err = $encoded($access); err != nil',
            ifBlockStatements: ['return JsonObject{}, glFieldError(${_literal(owner)}, $key, err)'],
          ),
          storesColumns(scope, f) ? 'GLStoreSetColumns(&m, $key, value)' : 'm.Set($key, value)',
        ];
      }
      if (omitUnset) {
        statements.add(_utils.ifStatement(condition: '$access != nil', ifBlockStatements: set));
      } else {
        statements.addAll(set);
      }
    }
    return _utils.createMethod(
      receiver: 'v $name',
      methodName: scope.storing ? 'ToStore' : 'ToJson',
      returnType: '(JsonObject, error)',
      statements: [
        _utils.constDecl('m', 'NewJsonObject()'),
        if (needsConversion) ...['var value any', 'var err error'],
        ...statements,
        'return m, nil',
      ],
    );
  }

  List<String> _requiredFieldChecks(GLCodecScope scope, String owner, String name, List<GLField> fields) => [
        for (final field in fields)
          if (!field.type.nullable && field.initialValue == null && !storesColumns(scope, field))
            _utils.ifStatement(
              condition: 'm[${_literal(wireKeyOf(scope, field))}] == nil',
              ifBlockStatements: [
                'return $name{}, ${scope.storing ? 'glStoreFieldError' : 'glFieldError'}(${_literal(owner)}, ${_literal(wireKeyOf(scope, field))}, glErrNull)',
              ],
            ),
      ];

  String fromMethod(String owner, String name, List<GLField> fields, {GLCodecScope scope = const GLCodecScope()}) {
    final statements = <String>[];
    for (final f in fields) {
      final key = _literal(wireKeyOf(scope, f));
      var decoded = decoder(forField(scope, f), f.type);
      if (f.initialValue != null && !f.type.nullable) decoded = 'glNilable($decoded)';
      final source = storesColumns(scope, f) ? 'GLStoreColumns${f.type.nullable ? 'OrNull' : ''}(m, $key)' : 'm[$key]';
      statements.add(_utils.ifStatement(
        condition: 'v.${f.codeName}, err = $decoded($source); err != nil',
        ifBlockStatements: ['return $name{}, ${scope.storing ? 'glStoreFieldError' : 'glFieldError'}(${_literal(owner)}, $key, err)'],
      ));
    }
    return _utils.createMethod(
      methodName: scope.storing ? '${name}FromStore' : '${name}FromJson',
      arguments: ['m map[string]any'],
      returnType: '($name, error)',
      statements: [
        ..._requiredFieldChecks(scope, owner, name, fields),
        'var v $name',
        if (fields.isNotEmpty) 'var err error',
        ...statements,
        'return v, nil',
      ],
    );
  }

  /// The conversion functions of a type or input: its wire functions, the `json` package hooks, then the ones of the
  /// store. [fields] is what the wire functions cover.
  List<String> methodsOf(GLTokenWithFields def, List<GLField> fields) {
    final name = (def as dynamic).codeName as String;
    final owner = def.token;
    return [
      if (serializer.emitsToJson(def))
        toMethod(owner, name, fields,
            typename: def is GLTypeDefinition ? def.jsonTypeName : null, omitUnset: def is GLInputDefinition && def.isOneOf),
      if (serializer.emitsFromJson(def)) fromMethod(owner, name, fields),
      if (serializer.emitsToJson(def)) _marshalJson(name),
      if (serializer.emitsFromJson(def)) _unmarshalJson(name),
      ..._storeMethodsOf(def, fields, owner, name),
    ];
  }

  String _marshalJson(String name) => _utils.createMethod(
        receiver: 'v $name',
        methodName: 'MarshalJSON',
        returnType: '([]byte, error)',
        statements: [
          'm, err := v.ToJson()',
          _utils.ifStatement(condition: 'err != nil', ifBlockStatements: ['return nil, err']),
          'return m.MarshalJSON()',
        ],
      );

  String _unmarshalJson(String name) => _utils.createMethod(
        receiver: 'v *$name',
        methodName: 'UnmarshalJSON',
        arguments: ['data []byte'],
        returnType: 'error',
        statements: [
          'value, err := glParseJson(data)',
          _utils.ifStatement(condition: 'err != nil', ifBlockStatements: ['return err']),
          _utils.ifStatement(condition: 'value == nil', ifBlockStatements: ['return nil']),
          'decoded, err := glObject(${name}FromJson)(value)',
          _utils.ifStatement(condition: 'err != nil', ifBlockStatements: ['return err']),
          '*v = decoded',
          'return nil',
        ],
      );

  List<String> _storeMethodsOf(GLTokenWithFields def, List<GLField> fields, String owner, String name) {
    const store = GLCodecScope.store();
    switch (storeKindOf(def)) {
      case GLStoreKind.entity:
        return [
          toMethod(owner, name, fields.where((f) => !grammar.isResolved(f)).toList(), scope: store),
          fromMethod(owner, name, fields, scope: store),
        ];
      case GLStoreKind.geo:
        final coordinates = (def as GLTypeDefinition).fields.single;
        return [
          _geoToStore(owner, name, coordinates, grammar.geoJsonTypeName(grammar.geoKindOfType(def)!)),
          fromMethod(owner, name, [coordinates], scope: store),
        ];
      case GLStoreKind.document:
      case GLStoreKind.none:
        return const [];
    }
  }

  String _geoToStore(String owner, String name, GLField coordinates, String typeName) {
    const store = GLCodecScope.store();
    final key = _literal(wireKeyOf(store, coordinates));
    final access = 'v.${coordinates.codeName}';
    final encoded = encoder(forField(store, coordinates), coordinates.type);
    final statements = <String>[
      'm.Set("type", ${_literal(typeName)})',
      if (encoded == null)
        'm.Set($key, $access)'
      else ...[
        _utils.ifStatement(
          condition: 'value, err = $encoded($access); err != nil',
          ifBlockStatements: ['return JsonObject{}, glFieldError(${_literal(owner)}, $key, err)'],
        ),
        'm.Set($key, value)',
      ],
    ];
    return _utils.createMethod(
      receiver: 'v $name',
      methodName: 'ToStore',
      returnType: '(JsonObject, error)',
      statements: [
        _utils.constDecl('m', 'NewJsonObject()'),
        if (encoded != null) ...['var value any', 'var err error'],
        ...statements,
        'return m, nil',
      ],
    );
  }

  List<String> enumMethods(GLEnumDefinition def) {
    final name = def.codeName;
    final unknown = def.unknownValue;
    final known = def.values;
    final knownNames = known.map((v) => serializer.enumConstantName(def, v)).join(', ');
    return [
      _utils.createMethod(
        receiver: 'v $name',
        methodName: 'ToJson',
        returnType: '(string, error)',
        statements: [
          if (known.isNotEmpty)
            _utils.ifStatement(
              condition: 'v == ${knownNames.split(', ').join(' || v == ')}',
              ifBlockStatements: ['return string(v), nil'],
            ),
          'return "", fmt.Errorf("$name %q cannot be serialized", string(v))',
        ],
      ),
      _utils.createMethod(
        methodName: '${name}FromJson',
        arguments: ['value any'],
        returnType: '($name, error)',
        statements: [
          's, err := glString(value)',
          _utils.ifStatement(condition: 'err != nil', ifBlockStatements: ['return "", err']),
          if (known.isNotEmpty)
            _utils.switchStatement(
              expression: '$name(s)',
              cases: [GoCaseBranch(caseValue: knownNames, statement: 'return $name(s), nil')],
            ),
          if (unknown != null)
            'return ${serializer.enumConstantName(def, unknown)}, nil'
          else
            'return "", fmt.Errorf("invalid $name: %s", s)',
        ],
      ),
      _utils.createMethod(
        receiver: 'v $name',
        methodName: 'MarshalJSON',
        returnType: '([]byte, error)',
        statements: [
          's, err := v.ToJson()',
          _utils.ifStatement(condition: 'err != nil', ifBlockStatements: ['return nil, err']),
          'return json.Marshal(s)',
        ],
      ),
      _utils.createMethod(
        receiver: 'v *$name',
        methodName: 'UnmarshalJSON',
        returnType: 'error',
        arguments: ['data []byte'],
        statements: [
          'value, err := glParseJson(data)',
          _utils.ifStatement(condition: 'err != nil', ifBlockStatements: ['return err']),
          _utils.ifStatement(condition: 'value == nil', ifBlockStatements: ['return nil']),
          'decoded, err := ${name}FromJson(value)',
          _utils.ifStatement(condition: 'err != nil', ifBlockStatements: ['return err']),
          '*v = decoded',
          'return nil',
        ],
      ),
      if (grammar.hasStoreForm(def)) ..._enumStoreFunctions(def),
    ];
  }

  List<String> _enumStoreFunctions(GLEnumDefinition def) {
    final name = def.codeName;
    final unknown = def.unknownValue;
    return [
      _utils.createMethod(receiver: 'v $name', methodName: 'ToStore', returnType: '(string, error)', statements: [
        'result, err := v.ToJson()',
        'return result, glInvalidErr(err)',
      ]),
      _utils.createMethod(
        methodName: '${name}FromStore',
        arguments: ['value any'],
        returnType: '($name, error)',
        statements: [
          'result, err := ${name}FromJson(value)',
          _utils.ifStatement(condition: 'err != nil', ifBlockStatements: ['return "", glDecodeErr(err)']),
          if (unknown != null)
            _utils.ifStatement(
              condition: 'result == ${serializer.enumConstantName(def, unknown)}',
              ifBlockStatements: ['return "", glDecode("unknown $name value in the stored document: %v", value)'],
            ),
          'return result, nil',
        ],
      ),
    ];
  }

  /// The `FromJson` of an interface, dispatching to its implementations; empty when it has none or reads nothing.
  List<String> interfaceMethods(GLInterfaceDefinition interface) {
    final implementations = interface.getSerializableImplementations(serializer.mode);
    if (!serializer.emitsFromJson(interface) || implementations.isEmpty) return const [];
    return [
      interface.syntheticImplementation != null
          ? syntheticInterfaceFromJson(interface)
          : _dispatchFunction(interface.codeName, implementations, grammar.restDiscriminators[interface.token]),
    ];
  }

  String syntheticInterfaceFromJson(GLInterfaceDefinition interface) {
    final name = interface.codeName;
    return [
      _utils.createMethod(
        methodName: '${name}FromJson',
        arguments: ['value any'],
        returnType: '($name, error)',
        statements: ['return glObject(${interface.syntheticImplementation!.codeName}FromJson)(value)'],
      ),
      _unmarshalWrapper(name),
    ].join('\n\n');
  }

  String _unmarshalWrapper(String name) => _utils.createMethod(
        methodName: 'unmarshal$name',
        arguments: ['data json.RawMessage'],
        returnType: '($name, error)',
        statements: [
          _utils.ifStatement(condition: 'glIsNull(data)', ifBlockStatements: ['return nil, nil']),
          'value, err := glParseJson(data)',
          _utils.ifStatement(condition: 'err != nil', ifBlockStatements: ['return nil, err']),
          'return ${name}FromJson(value)',
        ],
      );

  String _dispatchFunction(String name, Set<GLTypeDefinition> implementations, [GLRestDiscriminator? discriminator]) {
    String wire(GLTypeDefinition impl) => impl.derivedFromType?.tokenInfo.token ?? impl.tokenInfo.token;
    GoCaseBranch branch(String value, GLTypeDefinition impl) =>
        GoCaseBranch(caseValue: _literal(value), statement: 'return ${impl.codeName}FromJson(m)');
    final typenameCases = [for (final impl in implementations) branch(wire(impl), impl)];
    final statements = <String>[
      _utils.ifStatement(condition: 'value == nil', ifBlockStatements: ['return nil, glErrNull']),
      'm, ok := value.(map[string]any)',
      _utils.ifStatement(
        condition: '!ok',
        ifBlockStatements: ['return nil, fmt.Errorf("expected an object, got %T", value)'],
      ),
      if (discriminator == null)
        _utils.switchStatement(
          expression: 'glStringOf(m["__typename"])',
          cases: typenameCases,
          defaultStatements: [
            'return nil, fmt.Errorf("Invalid type %s. %s does not implement $name or not defined", glStringOf(m["__typename"]), glStringOf(m["__typename"]))',
          ],
        )
      else ...[
        _utils.switchStatement(expression: 'glStringOf(m["__typename"])', cases: typenameCases),
        'discriminator := glStringOf(m[${_literal(discriminator.field)}])',
        _utils.switchStatement(
          expression: 'discriminator',
          cases: [for (final impl in implementations) branch(discriminator.valueByType[wire(impl)] ?? wire(impl), impl)],
          defaultStatements: [
            'return nil, fmt.Errorf(${_literal('Cannot decode $name: unknown or missing "${discriminator.field}" value (%s)')}, discriminator)',
          ],
        ),
      ],
    ];
    return [
      _utils.createMethod(
        methodName: '${name}FromJson',
        arguments: ['value any'],
        returnType: '($name, error)',
        statements: statements,
      ),
      _unmarshalWrapper(name),
    ].join('\n\n');
  }

  /// The `FromJson` of an error type: the wire fields, then the message of the failure.
  String errorFromMethod(GLTypeDefinition type, List<GLField> fields) {
    final name = type.codeName;
    const base = 'GraphLinkDomainError';
    const wire = GLCodecScope();
    return _utils.createMethod(
      methodName: '${name}FromJson',
      arguments: ['m map[string]any', 'message string'],
      returnType: '(*$name, error)',
      statements: [
        'v := &$name{$base: $base{Message: message}}',
        if (fields.isNotEmpty) 'var err error',
        for (final f in fields)
          _utils.ifStatement(
            condition: 'v.${f.codeName}, err = ${decoder(wire, f.type)}(m[${_literal(f.name.token)}]); err != nil',
            ifBlockStatements: ['return nil, glFieldError(${_literal(name)}, ${_literal(f.name.token)}, err)'],
          ),
        'return v, nil',
      ],
    );
  }
}
