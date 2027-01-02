import 'package:graphlink/src/kotlin_code_gen_utils.dart';
import 'package:graphlink/src/model/code_name_mixin.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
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
import 'package:graphlink/src/parser_extensions/gl_grammar_geo_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_include_nulls_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/serializers/json_codec.dart';
import 'package:graphlink/src/serializers/kotlin/kotlin_imports.dart';
import 'package:graphlink/src/serializers/kotlin/kotlin_serializer.dart';

const _map = 'Map<String, Any?>';
const _anyList = 'List<*>';

const _exactNumberCasts = <String, String>{
  'Int': 'intValueExact()',
  'Long': 'longValueExact()',
};

const _numberCasts = <String, String>{
  'Int': 'toInt()',
  'Long': 'toLong()',
  'Double': 'toDouble()',
  'Float': 'toFloat()',
};

const _numbers = {'Int', 'Long', 'Double', 'Float'};

const _jsonTypeCasts = {
  'String': '(@ as String)',
  'Int': '(@ as Number).let { BigDecimal(it.toString()).longValueExact() }',
  'Double': '(@ as Number).toDouble()',
  'Bool': '(@ as Boolean)',
  'Map': '(@ as $_map)',
  'List': '(@ as List<*>)',
};

/// The Kotlin conversion members of types, inputs, enums and interfaces, in the wire form (`toJson` / `fromJson`) and in
/// the store form (`toStore` / `fromStore`).
class KotlinJsonCodec extends GLJsonCodec {
  final KotlinSerializer serializer;

  KotlinJsonCodec(this.serializer) : super(serializer);

  KotlinCodeGenUtils get _utils => serializer.codeGenUtils;

  String get _package => serializer.importPrefix;

  @override
  String listToJson(GLType list, String value, String element, String body, GLImportSink? context) =>
      element == body ? value : KotlinCodeGenUtils.mapCall(receiver: value, param: element, body: body, nullable: list.nullable);

  @override
  String listFromJson(GLCodecScope scope, GLType list, String json, String element, String body, GLImportSink? context) {
    final casted = list.nullable ? '($json as $_anyList?)' : '($json as $_anyList)';
    return element == body ? casted : KotlinCodeGenUtils.mapCall(receiver: casted, param: element, body: body, nullable: list.nullable);
  }

  @override
  String modelToJson(GLCodecScope scope, GLType type, String value) {
    if (!carriesSourceFor(scope, type)) {
      return KotlinCodeGenUtils.safeCall(value, scope.storing ? 'toStore()' : 'toJson()', type.nullable);
    }
    return KotlinCodeGenUtils.letCall(receiver: value, body: 'GraphLinkSource.attach(it.toJson(), it)', nullable: type.nullable);
  }

  @override
  String enumFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) {
    final codeName = serializer.resolveCodeName(type.token);
    final from = scope.storing ? 'fromStore' : 'fromJson';
    if (type.nullable) return KotlinCodeGenUtils.letCall(receiver: '($json as String?)', body: '$codeName.$from(it)');
    return '$codeName.$from($json as String)!!';
  }

  @override
  String modelFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) {
    final codeName = serializer.resolveCodeName(type.token);
    String read(String map) => carriesSourceFor(scope, type)
        ? 'GraphLinkSource.of($map, $codeName::class.java) { $codeName.fromJson(it) }'
        : '$codeName.${scope.storing ? 'fromStore' : 'fromJson'}($map)';
    if (type.nullable) {
      return KotlinCodeGenUtils.letCall(receiver: '($json as Map<*, *>?)', body: read('it as $_map'));
    }
    return read('$json as $_map');
  }

  @override
  String plainFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) =>
      _scalarCast(json, serializer.getTypeNameFromGQExternal(type.token) ?? type.token, type.nullable, context);

  @override
  String scalarFromJson(GLCodecScope scope, GLScalarCodec codec, String json, {required bool nullable, GLImportSink? context}) {
    final cast = _jsonTypeCasts[codec.jsonType];
    if (codec.jsonType == 'Int' && codec.canDecode) context?.addImport(KotlinImports.bigDecimal);
    final typed = cast != null && codec.canDecode;
    String decode(String value) => codec.decode(typed ? cast.replaceAll('@', value) : value);
    return nullable ? KotlinCodeGenUtils.letCall(receiver: json, body: decode('it')) : decode(json);
  }

  @override
  String scalarToJson(GLScalarCodec codec, String value, {required bool nullable}) =>
      nullable ? KotlinCodeGenUtils.letCall(receiver: value, body: codec.encode('it')) : codec.encode(value);

  String _scalarCast(String access, String token, bool nullable, GLImportSink? context) {
    final exact = _exactNumberCasts[token];
    if (exact != null) {
      context?.addImport(KotlinImports.bigDecimal);
      final convert = 'BigDecimal(it.toString()).$exact';
      if (nullable) return '($access as Number?)?.let { $convert }';
      return '($access as Number).let { $convert }';
    }
    if (_numbers.contains(token)) {
      final method = _numberCasts[token]!;
      if (nullable) return '($access as Number?)?.$method';
      return '($access as Number).$method';
    }
    if (nullable) return '$access as $token?';
    return '$access as $token';
  }

  String toMethod(List<GLField> fields, GLToken context, {GLCodecScope scope = const GLCodecScope()}) {
    final typeName = !scope.storing && context is GLTypeDefinition ? context.jsonTypeName : null;
    return _mapMethod(fields, scope: scope, typeName: typeName);
  }

  /// A single `mapOf` while every null is written; otherwise entries are put one by one, so that a null can be skipped.
  String _mapMethod(List<GLField> fields, {GLCodecScope scope = const GLCodecScope(), String? typeName}) {
    final methodName = scope.storing ? 'toStore' : 'toJson';
    String valueOf(GLField f, GLType type, String value) => toExpr(type, value, scope: forField(scope, f));
    if (!fields.any((f) => f.leavesNullOut(storing: scope.storing))) {
      final entries = [
        if (typeName != null) '"__typename" to "$typeName"',
        ...fields.map((f) => '"${wireKeyOf(scope, f)}" to ${valueOf(f, f.type, f.codeName)}'),
      ];
      return 'fun $methodName(): $_map = ${flattenColumns(scope, _utils.constructorCall('mapOf', entries), fields)}';
    }
    final map = scope.storing ? 'glDocument__' : 'glJson__';
    String put(GLField f) {
      final entry = '$map["${wireKeyOf(scope, f)}"]';
      final value = 'this.${f.codeName}';
      if (!f.leavesNullOut(storing: scope.storing)) {
        return '$entry = ${valueOf(f, f.type, value)}';
      }
      return KotlinCodeGenUtils.letCall(receiver: value, body: '$entry = ${valueOf(f, GLType.makeNonNull(f.type), 'it')}');
    }

    return _utils.createMethod(returnType: _map, methodName: methodName, statements: [
      _utils.constDecl(map, 'LinkedHashMap<String, Any?>()'),
      if (typeName != null) '$map["__typename"] = "$typeName"',
      ...fields.map(put),
      'return ${flattenColumns(scope, map, fields)}',
    ]);
  }

  String fromMethod(List<GLField> fields, String token, GLToken context, {GLCodecScope scope = const GLCodecScope()}) {
    String assignment(GLField f) {
      final source = storedValueOf(scope, f, 'map', (key) => 'map["$key"]');
      final read = fromExpr(f.type, source, scope: forField(scope, f), context: context);
      return '${f.codeName} = ${scope.storing ? 'GLStore.field("$token.${f.name.token}", $source) { $read }' : read}';
    }

    final assignments = fields.map(assignment).toList();
    final checks = _requiredFieldChecks(scope, fields, context);
    final name = scope.storing ? 'fromStore' : 'fromJson';
    final constructed = _utils.constructorCall(token, assignments);
    if (checks.isEmpty) {
      return '@Suppress("UNCHECKED_CAST")\nfun $name(map: $_map): $token = $constructed';
    }
    return '@Suppress("UNCHECKED_CAST")\nfun $name(map: $_map): $token ${_utils.block([...checks, 'return $constructed'])}';
  }

  List<String> _requiredFieldChecks(GLCodecScope scope, List<GLField> fields, GLToken context) {
    final token = context.token;
    return [
      for (final field in fields)
        if (!field.type.nullable && field.initialValue == null && !storesColumns(scope, field))
          _utils.ifStatement(
            condition: 'map["${wireKeyOf(scope, field)}"] == null',
            ifBlockStatements: [
              scope.storing
                  ? 'throw GLDbException.decode("$token.${field.name} is missing or null in the stored document")'
                  : 'throw IllegalArgumentException("$token.${field.name} is missing or null in the response")'
            ],
          ),
    ];
  }

  /// The conversion members of a type or input: its wire methods, then the ones of the store. [toPrefix] precedes the
  /// instance `toJson`; [fields] is what the wire methods cover.
  GLConversionMembers membersOf(GLTokenWithFields def, {String toPrefix = '', List<GLField>? fields}) {
    final covered = fields ?? def.getSerializableFields(grammar.mode);
    final name = (def as CodeNameMixin).codeName;
    final instance = <String>[];
    final companion = <String>[];
    if (owner.emitsToJson(def)) instance.add('$toPrefix${toMethod(covered, def)}');
    if (owner.emitsFromJson(def)) companion.add(fromMethod(covered, name, def));
    const scope = GLCodecScope.store();
    switch (storeKindOf(def)) {
      case GLStoreKind.entity:
        def.addImport('$_package.client.GLStore');
        def.addImport('$_package.client.GLDbException');
        instance.add(toMethod(covered.where((f) => !grammar.isResolved(f)).toList(), def, scope: scope));
        companion.add(fromMethod(covered, name, def, scope: scope));
        break;
      case GLStoreKind.geo:
        def.addImport('$_package.client.GLStore');
        def.addImport('$_package.client.GLDbException');
        final coordinates = (def as GLTypeDefinition).fields.single;
        instance.add(_geoToStore(def, coordinates));
        companion.add(fromMethod([coordinates], name, def, scope: scope));
        break;
      case GLStoreKind.document:
        instance.addAll(documentMethods(def as GLInputDefinition));
        break;
      case GLStoreKind.none:
        break;
    }
    return GLConversionMembers(instance: instance, companion: companion);
  }

  String _geoToStore(GLTypeDefinition def, GLField coordinates) {
    const scope = GLCodecScope.store();
    final typeName = grammar.geoJsonTypeName(grammar.geoKindOfType(def)!);
    final entries = [
      '"type" to "$typeName"',
      '"${wireKeyOf(scope, coordinates)}" to ${toExpr(coordinates.type, coordinates.codeName, scope: forField(scope, coordinates))}',
    ];
    return 'fun toStore(): $_map = ${_utils.constructorCall('mapOf', entries)}';
  }

  /// `toStore` of an input an insert takes; empty for the other inputs.
  List<String> documentMethods(GLInputDefinition input) {
    final shape = grammar.documentShapes[input];
    if (shape == null) return const [];
    if (shape.hasColumns || shape.members.any((m) => grammar.storeTagOf(m.target) != null)) {
      input.addImport('$_package.client.GLStore');
    }
    return [
      _utils.createMethod(returnType: _map, methodName: 'toStore', statements: [
        _utils.constDecl('document', 'LinkedHashMap<String, Any?>()'),
        for (final member in shape.members) _documentMember(input, member),
        'return ${shape.hasColumns ? 'GLStore.flat(document)' : 'document'}',
      ]),
    ];
  }

  String _documentMember(GLInputDefinition input, GLDocumentMember member) {
    final name = 'this.${member.field.codeName}';
    final stored = toExpr(member.field.type, name, scope: storeScopeOf(member.target), context: input);
    final put = 'document[${serializer.stringLiteral(member.storedName)}] = $stored';
    if (!member.field.leavesNullOut(storing: true)) {
      return put;
    }
    return _utils.ifStatement(condition: '$name != null', ifBlockStatements: [put]);
  }

  /// The members of an enum: `toJson` and `toStore` on the value, `fromJson` and `fromStore` on its companion.
  GLConversionMembers enumMembers(GLEnumDefinition def) {
    final unknown = def.unknownValue;
    final toJson = _utils.switchStatement(
      expression: 'this',
      cases: [
        ...def.values.map((v) => KotlinWhenBranch(caseValue: v.codeName, statement: '"${v.value.token}"')),
        if (unknown != null)
          KotlinWhenBranch(
            caseValue: unknown.codeName,
            statement: 'throw IllegalArgumentException("${def.codeName}.${unknown.codeName} cannot be serialized")',
          ),
      ],
    );
    final fromJson = _utils.switchStatement(
      expression: 'value',
      cases: [
        ...def.values.map((v) => KotlinWhenBranch(caseValue: '"${v.value.token}"', statement: '${def.codeName}.${v.codeName}')),
        KotlinWhenBranch(
          caseValue: 'else',
          statement: unknown != null
              ? '${def.codeName}.${unknown.codeName}'
              : 'throw IllegalArgumentException("Invalid ${def.codeName}: \$value")',
        ),
      ],
    );
    final stored = grammar.hasStoreForm(def);
    return GLConversionMembers(
      instance: ['fun toJson(): String = $toJson', if (stored) _enumToStore(def)],
      companion: ['fun fromJson(value: String): ${def.codeName} = $fromJson', if (stored) _enumFromStore(def)],
    );
  }

  String _enumToStore(GLEnumDefinition def) {
    final unknown = def.unknownValue;
    if (unknown == null) return 'fun toStore(): String = toJson()';
    def.addImport('$_package.client.GLDbException');
    return _utils.createMethod(
      methodName: 'toStore',
      returnType: 'String',
      statements: [
        _utils.ifStatement(
          condition: 'this == ${unknown.codeName}',
          ifBlockStatements: ['throw GLDbException("${def.codeName}.${unknown.codeName} cannot be serialized")'],
        ),
        'return toJson()',
      ],
    );
  }

  String _enumFromStore(GLEnumDefinition def) {
    final unknown = def.unknownValue;
    if (unknown != null) def.addImport('$_package.client.GLDbException');
    return _utils.createMethod(
      methodName: 'fromStore',
      arguments: ['value: String'],
      returnType: def.codeName,
      statements: [
        _utils.constDecl('result', 'fromJson(value)'),
        if (unknown != null)
          _utils.ifStatement(
            condition: 'result == ${def.codeName}.${unknown.codeName}',
            ifBlockStatements: ['throw GLDbException.decode("Unknown ${def.codeName} value in the stored document: \$value")'],
          ),
        'return result',
      ],
    );
  }

  /// The conversion members of an interface: the `toJson` declaration and the `fromJson` dispatching to its
  /// implementations.
  GLConversionMembers interfaceMembers(GLInterfaceDefinition def, {bool to = true, bool from = true}) {
    final subTypes = def.getSerializableImplementations(serializer.mode);
    final isInternal = def.hasDirective(glInternal);
    final overridesSuper = def.interfaces.any((iname) {
      final iface = grammar.interfaces[iname.tokenInfo.token];
      return iface != null && !iface.hasDirective(glInternal);
    });
    return GLConversionMembers(
      instance: [if (to && !isInternal) '${overridesSuper ? 'override fun' : 'fun'} toJson(): $_map'],
      companion: [
        if (from && subTypes.isNotEmpty)
          def.syntheticImplementation != null ? syntheticInterfaceFromJson(def) : _interfaceFromJson(def.codeName, subTypes),
      ],
    );
  }

  String syntheticInterfaceFromJson(GLInterfaceDefinition interface) =>
      'fun fromJson(map: $_map): ${interface.codeName} = ${interface.syntheticImplementation!.codeName}.fromJson(map)';

  String _interfaceFromJson(String token, Set<GLTypeDefinition> subTypes) {
    final discriminator = grammar.restDiscriminators[token];
    if (discriminator != null) return _discriminatedFromJson(token, subTypes, discriminator);
    final cases = [
      ...subTypes.map((st) {
        final typeName = st.derivedFromType?.tokenInfo.token ?? st.tokenInfo.token;
        return KotlinWhenBranch(caseValue: '"$typeName"', statement: '${st.codeName}.fromJson(map)');
      }),
      KotlinWhenBranch(
        caseValue: 'else',
        statement: 'throw IllegalArgumentException("Unknown __typename: " + map["__typename"])',
      ),
    ];
    final whenExpr = _utils.switchStatement(expression: 'map["__typename"] as String', cases: cases);
    return 'fun fromJson(map: $_map): $token = $whenExpr';
  }

  String _discriminatedFromJson(String token, Set<GLTypeDefinition> subTypes, GLRestDiscriminator discriminator) {
    String typeName(GLTypeDefinition t) => t.derivedFromType?.tokenInfo.token ?? t.tokenInfo.token;
    final byTypename = _utils.switchStatement(
      expression: 'map["__typename"]',
      cases: [
        for (final t in subTypes) KotlinWhenBranch(caseValue: '"${typeName(t)}"', statement: 'return ${t.codeName}.fromJson(map)'),
        KotlinWhenBranch(caseValue: 'else', statement: 'Unit'),
      ],
    );
    final byValue = _utils.switchStatement(
      expression: 'discriminator',
      cases: [
        for (final t in subTypes)
          KotlinWhenBranch(
              caseValue: '"${discriminator.valueByType[typeName(t)] ?? typeName(t)}"', statement: 'return ${t.codeName}.fromJson(map)'),
        KotlinWhenBranch(
          caseValue: 'else',
          statement:
              'throw IllegalArgumentException("Cannot decode $token: unknown or missing \\"${discriminator.field}\\" value (\$discriminator)")',
        ),
      ],
    );
    return 'fun fromJson(map: $_map): $token ${_utils.block([
      byTypename,
      'val discriminator = map["${discriminator.field}"]',
      byValue,
    ])}';
  }

  /// The `fromJson` of an error type: the wire fields, then the message of the failure.
  String errorFromMethod(GLTypeDefinition type, List<GLField> fields) {
    final name = type.codeName;
    final assignments = [
      ...fields.map((f) => '${f.codeName} = ${fromExpr(f.type, 'map["${f.name}"]', context: type)}'),
      'message = message',
    ];
    return '@Suppress("UNCHECKED_CAST")\n'
        '${_utils.createMethod(
      methodName: 'fromJson',
      arguments: ['map: $_map', 'message: String = ""'],
      returnType: name,
    )} = ${_utils.constructorCall(name, assignments)}';
  }

  /// The `toJson` of an error type a server writes.
  String errorToMethod(List<GLField> fields) {
    if (fields.any((f) => f.leavesNullOut(storing: false))) {
      return 'override ${_mapMethod(fields)}';
    }
    return 'override fun toJson(): $_map = mapOf(${fields.map((f) => '"${f.name.token}" to ${toExpr(f.type, f.codeName)}').join(', ')})';
  }
}
