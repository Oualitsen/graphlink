import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_interface_definition.dart';
import 'package:graphlink/src/model/gl_rest_discriminator.dart';
import 'package:graphlink/src/model/gl_token.dart';
import 'package:graphlink/src/model/gl_token_with_fields.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/scalar_codec.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_include_nulls_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_throwing_decode_extension.dart';
import 'package:graphlink/src/serializers/json_codec.dart';
import 'package:graphlink/src/serializers/swift/swift_serializer.dart';
import 'package:graphlink/src/swift_code_gen_utils.dart';

const _decodeHelpers = {
  'String': 'glString',
  'Int': 'glInt',
  'Double': 'glDouble',
  'Bool': 'glBool',
};

const _map = '__gl_json__';

const _jsonTypeHelpers = {
  'String': 'glString',
  'Int': 'glInt',
  'Double': 'glDouble',
  'Bool': 'glBool',
  'Map': 'glMap',
  'List': 'glList',
};

/// The Swift conversion members of types, inputs, enums and interfaces, in the wire form (`toJson` / `fromJson`) and
/// in the store form (`toStore` / `fromStore`).
class SwiftJsonCodec extends GLJsonCodec {
  final SwiftSerializer serializer;

  SwiftJsonCodec(this.serializer) : super(serializer);

  SwiftCodeGenUtils get _utils => serializer.codeGenUtils;

  String _pathLiteral(GLCodecScope scope) => serializer.stringLiteral(scope.checkPath ?? 'value');

  String _tryIf(bool throws) => throws ? 'try ' : '';

  @override
  String readTagged(GLStoreTag tag, String json, {String? checkPath}) => 'try ${super.readTagged(tag, json)}';

  @override
  String writeTagged(GLStoreTag tag, String value) => 'try ${super.writeTagged(tag, value)}';

  @override
  String listToJson(GLType list, String value, String element, String body, GLImportSink? context) {
    // `map { $0 as Any? }` so the result is always `[Any?]` whatever the source element
    // type, matching the `as? [Any?]` cast of GraphLinkJson.normalize.
    if (element == body) return SwiftCodeGenUtils.safeCall(value, 'map { \$0 as Any? }', list.nullable);
    final mapped = SwiftCodeGenUtils.mapCall(receiver: value, param: element, body: body, chainThroughOptional: list.nullable);
    return body.contains('try ') ? 'try $mapped' : mapped;
  }

  @override
  String listFromJson(GLCodecScope scope, GLType list, String json, String element, String body, GLImportSink? context) {
    final casted = 'try ${list.nullable ? 'glListOrNil' : 'glList'}($json, ${_pathLiteral(scope)})';
    if (element == body) return casted;
    return SwiftCodeGenUtils.mapCall(receiver: casted, param: element, body: body, chainThroughOptional: list.nullable);
  }

  @override
  String modelToJson(GLCodecScope scope, GLType type, String value) {
    final call = SwiftCodeGenUtils.safeCall(value, scope.storing ? 'toStore()' : 'toJson()', type.nullable);
    return scope.storing ? 'try $call' : call;
  }

  @override
  String enumFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) {
    final codeName = serializer.resolveCodeName(type.token);
    final from = '$codeName.${scope.storing ? 'fromStore' : 'fromJson'}';
    final throwing = scope.storing || grammar.enums[type.token]?.unknownValue == null ? 'try ' : '';
    if (type.nullable) {
      return 'try glStringOrNil($json, ${_pathLiteral(scope)}).map { $throwing$from(\$0) }';
    }
    return 'try $from(glString($json, ${_pathLiteral(scope)}))';
  }

  // Interfaces don't carry their own `fromJson` (a protocol can't declare "construct one of
  // my conformers" as a static requirement): dispatch goes through the paired
  // `<Interface>Json.fromJson` namespace `interfaceDispatch` generates.
  @override
  String modelFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) {
    final codeName = serializer.resolveCodeName(type.token);
    final isInterface = grammar.interfaces.containsKey(type.token) || grammar.projectedInterfaces.containsKey(type.token);
    final target = isInterface ? '${codeName}Json' : codeName;
    final from = scope.storing ? 'fromStore' : 'fromJson';
    if (type.nullable) {
      return 'try glMapOrNil($json, ${_pathLiteral(scope)}).map { try $target.$from(\$0) }';
    }
    return 'try $target.$from(glMap($json, ${_pathLiteral(scope)}))';
  }

  @override
  String plainFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) {
    final mapped = serializer.getTypeNameFromGQExternal(type.token) ?? type.token;
    final path = _pathLiteral(scope);
    final helper = _decodeHelpers[mapped];
    final suffix = type.nullable ? 'OrNil' : '';
    if (helper != null) return 'try $helper$suffix($json, $path)';
    return 'try glCast$suffix($json, $path, $mapped.self)';
  }

  @override
  String scalarFromJson(GLCodecScope scope, GLScalarCodec codec, String json, {required bool nullable, GLImportSink? context}) {
    final jsonType = codec.jsonType;
    if (jsonType != null) {
      final helper = _jsonTypeHelpers[jsonType]!;
      if (!nullable) return 'try ${codec.decode('$helper($json, ${_pathLiteral(scope)})')}';
      return 'try ${helper}OrNil($json, ${_pathLiteral(scope)}).map { ${codec.decode('\$0')} }';
    }
    if (!nullable) return codec.decode(json);
    final present = '($json ?? nil).flatMap { \$0 is NSNull ? nil : \$0 }';
    return SwiftCodeGenUtils.mapCall(receiver: present, body: codec.decode('\$0'));
  }

  @override
  String scalarToJson(GLScalarCodec codec, String value, {required bool nullable}) =>
      nullable ? SwiftCodeGenUtils.mapCall(receiver: value, body: codec.encode('\$0')) : codec.encode(value);

  /// [fromExpr] of a response value: [path] names it in the message of a value a client refuses.
  String checkedFromExpr(GLType type, String json, String path, {GLCodecScope scope = const GLCodecScope(), GLImportSink? context}) =>
      fromExpr(type, json, scope: scope.checking(path), context: context);

  String toMethod(List<GLField> fields, GLToken context, {GLCodecScope scope = const GLCodecScope()}) {
    final typeName = !scope.storing && context is GLTypeDefinition ? context.jsonTypeName : null;
    final entries = [
      if (typeName != null) '"__typename": "$typeName"',
      ...fields.where((f) => !f.leavesNullOut(storing: scope.storing)).map((f) => '"${wireKeyOf(scope, f)}": ${toExpr(f.type, f.codeName, scope: forField(scope, f))}'),
    ];
    final literal = entries.isEmpty ? '[:]' : '[\n${entries.join(',\n').ident()},\n]';
    final omittable = fields.where((f) => f.leavesNullOut(storing: scope.storing));
    final statements = [
      if (omittable.isEmpty)
        'return ${flattenColumns(scope, literal, fields)}'
      else ...[
        'var $_map: [String: Any?] = $literal',
        for (final field in omittable) _putIfPresent(scope, field),
        'return ${flattenColumns(scope, _map, fields)}',
      ],
    ];
    if (!scope.storing) {
      return _utils.method(returnType: '[String: Any?]', methodName: 'toJson', statements: statements);
    }
    return _utils.createMethod(
      returnType: '[String: Any?]',
      methodName: 'toStore',
      arguments: [],
      statements: statements,
      throws: true,
    );
  }

  String _putIfPresent(GLCodecScope scope, GLField field) {
    final value = toExpr(GLType.makeNonNull(field.type), field.codeName, scope: forField(scope, field));
    return _utils.ifStatement(
      condition: _utils.constDecl(field.codeName, field.codeName),
      ifBlockStatements: ['$_map["${wireKeyOf(scope, field)}"] = $value'],
    );
  }

  String fromMethod(List<GLField> fields, String token, {GLCodecScope scope = const GLCodecScope()}) {
    final args = fields
        .map((f) =>
            '${f.codeName}: ${checkedFromExpr(f.type, storedValueOf(scope, f, 'map', (key) => 'map["$key"]'), '$token.${f.name}', scope: forField(scope, f))}')
        .join(',\n')
        .ident();
    return _utils.createMethod(
      returnType: token,
      methodName: scope.storing ? 'fromStore' : 'fromJson',
      arguments: ['_ map: [String: Any?]'],
      statements: [..._requiredFieldChecks(scope, fields, token), 'return $token(\n$args\n)'],
      throws: true,
    );
  }

  List<String> _requiredFieldChecks(GLCodecScope scope, List<GLField> fields, String token) => [
        for (final field in fields)
          if (!field.type.nullable && field.initialValue == null && !storesColumns(scope, field))
            _utils.ifStatement(
              condition: 'glPresent(map["${wireKeyOf(scope, field)}"]) == nil',
              ifBlockStatements: [
                'throw GraphLinkDecodeError("$token.${field.name.token} is missing or null in the ${scope.storing ? 'stored document' : 'response'}")',
              ],
            ),
      ];

  /// The conversion members a struct carries: its wire members, then the ones of the store.
  List<String> methodsOf(GLTokenWithFields def, List<GLField> fields) {
    final name = (def as dynamic).codeName as String;
    const store = GLCodecScope.store();
    return [
      if (serializer.emitsToJson(def)) 'public ${toMethod(fields, def)}',
      if (serializer.emitsFromJson(def)) 'public static ${fromMethod(fields, name)}',
      if (def is GLTypeDefinition && grammar.isStoreType(def)) ...[
        'public ${toMethod(fields, def, scope: store)}',
        'public static ${fromMethod(fields, name, scope: store)}',
      ],
    ];
  }

  List<String> enumMethods(GLEnumDefinition def) {
    final unknown = def.unknownValue;
    final toJson = 'public ${_utils.method(
      returnType: 'String',
      methodName: 'toJson',
      statements: ['return rawValue'],
    )}';
    final fromJson = 'public static ${_utils.createMethod(
      returnType: def.codeName,
      methodName: 'fromJson',
      arguments: ['_ value: String'],
      statements: [
        if (unknown != null)
          'return ${def.codeName}(rawValue: value) ?? .${unknown.codeName}'
        else ...[
          _utils.ifStatement(
            condition: 'let result = ${def.codeName}(rawValue: value)',
            ifBlockStatements: ['return result'],
          ),
          'throw GraphLinkDecodeError("Unknown ${def.codeName} value: " + value)',
        ],
      ],
      throws: unknown == null,
    )}';
    return [toJson, fromJson, if (grammar.hasStoreForm(def)) ..._enumStoreMethods(def)];
  }

  List<String> _enumStoreMethods(GLEnumDefinition def) {
    final unknown = def.unknownValue;
    final toStore = 'public ${_utils.createMethod(
      returnType: 'String',
      methodName: 'toStore',
      arguments: [],
      statements: [
        if (unknown != null)
          _utils.ifStatement(
            condition: 'self == .${unknown.codeName}',
            ifBlockStatements: ['throw GLDbException("${def.codeName}.${unknown.codeName} cannot be stored", kind: .invalidArgument)'],
          ),
        'return rawValue',
      ],
      throws: true,
    )}';
    final fromStore = 'public static ${_utils.createMethod(
      returnType: def.codeName,
      methodName: 'fromStore',
      arguments: ['_ value: String'],
      statements: [
        'let result = ${unknown == null ? 'try ' : ''}fromJson(value)',
        if (unknown != null)
          _utils.ifStatement(
            condition: 'result == .${unknown.codeName}',
            ifBlockStatements: ['throw GraphLinkDecodeError("Unknown ${def.codeName} value in the stored document: " + value)'],
          ),
        'return result',
      ],
      throws: true,
    )}';
    return [toStore, fromStore];
  }

  /// `<Interface>Json.fromJson(_:)`: the static `__typename` dispatch a `protocol` can't host itself, since it needs
  /// the untyped map before any conforming type is known. Empty when the interface reads nothing.
  String? interfaceDispatch(GLInterfaceDefinition def) {
    final subTypes = def.getSerializableImplementations(serializer.mode);
    if (!serializer.emitsFromJson(def) || subTypes.isEmpty) return null;
    if (def.syntheticImplementation != null) return syntheticInterfaceFromJson(def);
    return _dispatchFactory(def.codeName, subTypes, wireToken: def.token);
  }

  String syntheticInterfaceFromJson(GLInterfaceDefinition interface) {
    final impl = interface.syntheticImplementation!;
    final fromJson = 'public static ${_utils.method(
      returnType: 'any ${interface.codeName}',
      methodName: 'fromJson',
      arguments: ['_ map: [String: Any?]'],
      statements: ['return ${_tryIf(grammar.decodesWithThrows(impl.token))}${impl.codeName}.fromJson(map)'],
      throws: grammar.decodesWithThrows(interface.token),
    )}';
    return _utils.enumNamespace(name: '${interface.codeName}Json', body: [fromJson]);
  }

  String _dispatchFactory(String token, Set<GLTypeDefinition> subTypes, {String? wireToken}) {
    final discriminator = wireToken == null ? null : grammar.restDiscriminators[wireToken];
    final cases = subTypes.map((st) {
      final typeName = st.derivedFromType?.tokenInfo.token ?? st.tokenInfo.token;
      return SwiftCaseBranch(
          caseValue: '"$typeName"', statement: 'return ${_tryIf(grammar.decodesWithThrows(st.token))}${st.codeName}.fromJson(map)');
    }).toList();
    final byTypename = _utils.switchStatement(
      expression: 'map["__typename"] as? String',
      cases: cases,
      defaultStatements: [
        discriminator == null
            ? 'throw GraphLinkDecodeError("Unknown $token __typename: " + (map["__typename"] as? String ?? "nil"))'
            : 'break',
      ],
    );
    final dispatch = discriminator == null ? byTypename : _discriminated(token, subTypes, discriminator, byTypename);
    final fromJson = 'public static ${_utils.method(
      returnType: 'any $token',
      methodName: 'fromJson',
      arguments: ['_ map: [String: Any?]'],
      statements: [dispatch],
      throws: true,
    )}';
    return _utils.enumNamespace(name: '${token}Json', body: [fromJson]);
  }

  String _discriminated(String token, Set<GLTypeDefinition> subTypes, GLRestDiscriminator discriminator, String byTypename) {
    String typeName(GLTypeDefinition t) => t.derivedFromType?.tokenInfo.token ?? t.tokenInfo.token;
    final byValue = _utils.switchStatement(
      expression: 'discriminator',
      cases: [
        for (final t in subTypes)
          SwiftCaseBranch(
              caseValue: '"${discriminator.valueByType[typeName(t)] ?? typeName(t)}"',
              statement: 'return ${_tryIf(grammar.decodesWithThrows(t.token))}${t.codeName}.fromJson(map)'),
      ],
      defaultStatements: [
        'throw GraphLinkDecodeError("Cannot decode $token: unknown or missing \\"${discriminator.field}\\" value (\\(discriminator ?? "nil"))")',
      ],
    );
    return [
      byTypename,
      'let discriminator = (map["${discriminator.field}"] ?? nil).map { String(describing: \$0) }',
      byValue,
    ].join('\n');
  }

  /// The `fromJson` of an error type: the wire fields, then the message of the failure.
  String errorFromMethod(String name, List<GLField> fields) {
    final args = [
      ...fields.map((f) => '${f.codeName}: ${checkedFromExpr(f.type, 'map["${f.name}"]', '$name.${f.name}')}'),
      'message: message',
    ].join(',\n').ident();
    return 'public static ${_utils.createMethod(
      returnType: name,
      methodName: 'fromJson',
      arguments: ['_ map: [String: Any?]', 'message: String = ""'],
      statements: ['return $name(\n$args\n)'],
      throws: true,
    )}';
  }
}
