import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/java_code_gen_utils.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/code_name_mixin.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_token_with_fields.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_interface_definition.dart';
import 'package:graphlink/src/model/gl_rest_discriminator.dart';
import 'package:graphlink/src/model/gl_token.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/scalar_codec.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_geo_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_null_presence_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/serializers/java/java_imports.dart';
import 'package:graphlink/src/serializers/java/java_serializer.dart';
import 'package:graphlink/src/serializers/json_codec.dart';

const _javaNumbers = {"Byte", "Short", "Integer", "Long", "Float", "Double", "byte", "short", "int", "long", "float", "double"};

const _javaNumberMethods = {
  "Byte": "byteValueExact()",
  "Short": "shortValueExact()",
  "Integer": "intValueExact()",
  "Long": "longValueExact()",
  "Float": "floatValue()",
  "Double": "doubleValue()",
  "byte": "byteValueExact()",
  "short": "shortValueExact()",
  "int": "intValueExact()",
  "long": "longValueExact()",
  "float": "floatValue()",
  "double": "doubleValue()"
};

const _jsonTypeCasts = {
  'String': 'Objects.requireNonNull((String)@)',
  'Int': 'new BigDecimal(((Number)@).toString()).longValueExact()',
  'Double': '((Number)@).doubleValue()',
  'Bool': 'Objects.requireNonNull((Boolean)@)',
  'Map': 'Objects.requireNonNull((Map<String, Object>)@)',
  'List': 'Objects.requireNonNull((List<?>)@)',
};

const _json = 'Map<String, Object>';

/// The Java conversion methods of types, inputs, enums and interfaces, in the wire form (`toJson` / `fromJson`) and in
/// the store form (`toStore` / `fromStore`).
class JavaJsonCodec extends GLJsonCodec {
  static const nullSet = 'glNullSet_';

  static String nullName(GLField field) => '"${field.codeName}"';

  final JavaSerializer serializer;

  JavaJsonCodec(this.serializer) : super(serializer);

  JavaCodeGenUtils get _utils => serializer.codeGenUtils;

  String get _package => serializer.importPrefix;

  @override
  String listToJson(GLType list, String value, String element, String body, GLImportSink? context) {
    context?.addImport(JavaImports.collectors);
    if (element == body) return JavaCodeGenUtils.streamMapCollect(receiver: value, nullable: list.nullable);
    return JavaCodeGenUtils.streamMapCollect(receiver: value, param: element, body: body, nullable: list.nullable);
  }

  @override
  String listFromJson(GLCodecScope scope, GLType list, String json, String element, String body, GLImportSink? context) {
    context?.addImport(JavaImports.collectors);
    final stream = JavaCodeGenUtils.streamMapCollect(receiver: '((List<?>)$json)', param: element, body: body);
    return JavaCodeGenUtils.nullSafeExpr(json, stream, list.nullable);
  }

  /// A cast lets null through, so the elements of a non-null list are checked.
  @override
  String fromExpr(GLType type, String json,
      {GLCodecScope scope = const GLCodecScope(), int depth = 0, GLImportSink? context}) {
    final source = depth > 0 && !type.nullable ? _checkedElement(scope, json, context) : json;
    return super.fromExpr(type, source, scope: scope, depth: depth, context: context);
  }

  /// [fromExpr] of a response value: [path] names it when a client refuses one of its list elements.
  String checkedFromExpr(GLType type, String json, String path,
      {GLCodecScope scope = const GLCodecScope(), GLImportSink? context}) =>
      fromExpr(type, json, scope: scope.checking(path), context: context);

  String _checkedElement(GLCodecScope scope, String json, GLImportSink? context) {
    if (scope.storing) return 'GLStore.element($json)';
    if (scope.checkPath == null || !serializer.checksClientNulls) return json;
    context?.addImport(JavaImports.objects);
    return 'Objects.requireNonNull($json, "${scope.checkPath}")';
  }

  @override
  String modelToJson(GLCodecScope scope, GLType type, String value) {
    if (!carriesSourceFor(scope, type)) {
      return JavaCodeGenUtils.safeCall(value, scope.storing ? 'toStore()' : 'toJson()', type.nullable);
    }
    return JavaCodeGenUtils.nullSafeExpr(value, 'GraphLinkSource.attach($value.toJson(), $value)', type.nullable);
  }

  @override
  String enumFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) => JavaCodeGenUtils.nullSafeExpr(
      json, '${serializer.resolveCodeName(type.token)}.${scope.storing ? 'fromStore' : 'fromJson'}((String)$json)', type.nullable);

  @override
  String modelFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) {
    final codeName = serializer.resolveCodeName(type.token);
    final map = '($_json)$json';
    final call = carriesSourceFor(scope, type)
        ? 'GraphLinkSource.of($map, $codeName.class, $codeName::fromJson)'
        : '$codeName.${scope.storing ? 'fromStore' : 'fromJson'}($map)';
    return JavaCodeGenUtils.nullSafeExpr(json, call, type.nullable);
  }

  @override
  String plainFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) {
    final cast = _isNumber(type) ? _numberCast(type, json, context) : '(${serializer.serializeType(type)})$json';
    return JavaCodeGenUtils.nullSafeExpr(json, cast, type.nullable);
  }

  @override
  String scalarFromJson(GLCodecScope scope, GLScalarCodec codec, String json, {required bool nullable, GLImportSink? context}) {
    final cast = _jsonTypeCasts[codec.jsonType];
    if (cast != null && codec.canDecode) context?.addImport(codec.jsonType == 'Int' ? JavaImports.bigDecimal : JavaImports.objects);
    final source = cast != null && codec.canDecode ? cast.replaceAll('@', json) : json;
    return JavaCodeGenUtils.nullSafeExpr(json, codec.decode(source), nullable);
  }

  @override
  String scalarToJson(GLScalarCodec codec, String value, {required bool nullable}) =>
      JavaCodeGenUtils.nullSafeExpr(value, codec.encode(value), nullable);

  bool _isNumber(GLType type) {
    if (type.isList) return _isNumber(type.inlineType);
    return _javaNumbers.contains(serializer.serializeType(type));
  }

  String _numberCast(GLType type, String json, GLImportSink? context) {
    final method = _numberValueMethod(type);
    if (!method.contains('Exact')) return '((Number)$json).$method';
    context?.addImport(JavaImports.bigDecimal);
    return 'new BigDecimal(((Number)$json).toString()).$method';
  }

  String _numberValueMethod(GLType type) {
    if (type.isList) return _numberValueMethod(type.inlineType);
    return _javaNumberMethods[serializer.serializeType(type)]!;
  }

  List<String> _requiredFieldChecks(GLCodecScope scope, List<GLField> fields, GLToken context) {
    final token = context.token;
    return [
      for (final field in fields)
        if (!field.type.nullable && field.initialValue == null && !storesColumns(scope, field))
          _utils.ifStatement(
            condition: 'json.get("${wireKeyOf(scope, field)}") == null',
            ifBlockStatements: [
              scope.storing
                  ? 'throw GLDbException.decode("$token.${field.name.token} is missing or null in the stored document");'
                  : 'throw new IllegalArgumentException("$token.${field.name.token} is missing or null in the response");'
            ],
          ),
    ];
  }

  String _explicitNull(GLCodecScope scope, GLField field) {
    if (storesColumns(scope, field)) {
      final prefix = '"${grammar.columnsPrefixOf(field)}"';
      return 'GLStore.hasPrefix(json, $prefix) && GLStore.columnsOrNull(json, $prefix) == null';
    }
    final key = '"${wireKeyOf(scope, field)}"';
    return 'json.containsKey($key) && json.get($key) == null';
  }

  String fromMethod(List<GLField> fields, String token, GLToken context,
      {List<GLField> tracked = const [], GLCodecScope scope = const GLCodecScope()}) {
    context.addImport(JavaImports.suppressWarnings);
    context.addImport(JavaImports.map);
    if (tracked.isNotEmpty) {
      context
        ..addImport(JavaImports.set)
        ..addImport(JavaImports.hashSet);
    }
    final arguments = fields.map((field) {
      final source = storedValueOf(scope, field, 'json', (key) => 'json.get("$key")');
      var statement = checkedFromExpr(field.type, source, '$token.${field.name.token}',
          scope: forField(scope, field), context: context);
      if (scope.storing) statement = 'GLStore.field("$token.${field.name.token}", $source, () -> $statement)';
      return statement;
    }).toList();
    if (tracked.isNotEmpty) arguments.add(nullSet);
    return '@SuppressWarnings("unchecked")\n${_utils.createMethod(
      returnType: 'public static $token',
      methodName: scope.storing ? 'fromStore' : 'fromJson',
      arguments: ['$_json json'],
      statements: [
        ..._requiredFieldChecks(scope, fields, context),
        if (tracked.isNotEmpty) ...[
          'Set<String> $nullSet = new HashSet<>();',
          for (final field in tracked)
            _utils.ifStatement(condition: _explicitNull(scope, field), ifBlockStatements: ['$nullSet.add(${nullName(field)});']),
        ],
        'return new $token(',
        arguments.join(',\n'),
        ');'
      ],
    )}\n';
  }

  List<String> _toEntries(GLCodecScope scope, GLField field, GLToken context, bool omitNulls, Set<String> tracked) {
    final name = field.codeName;
    final put = 'glMap__.put("${wireKeyOf(scope, field)}", ${toExpr(field.type, name, scope: forField(scope, field), context: context)});';
    if (omitNulls) return [_utils.ifStatement(condition: '$name != null', ifBlockStatements: [put])];
    if (!tracked.contains(name)) return [put];
    if (storesColumns(scope, field)) {
      return [
        _utils.ifStatement(condition: '$name != null', ifBlockStatements: [put]),
        _utils.ifStatement(
            condition: '$name == null && $nullSet.contains(${nullName(field)})',
            ifBlockStatements: [for (final key in grammar.columnKeysOf(field)) 'glMap__.put("$key", null);']),
      ];
    }
    return [_utils.ifStatement(condition: '$name != null || $nullSet.contains(${nullName(field)})', ifBlockStatements: [put])];
  }

  String toMethod(List<GLField> fields, GLToken context, {List<GLField> tracked = const [], GLCodecScope scope = const GLCodecScope()}) {
    context.addImport(JavaImports.hashMap);
    context.addImport(JavaImports.map);
    final typeName = !scope.storing && context is GLTypeDefinition ? context.jsonTypeName : null;
    final omitNulls = context is GLInputDefinition && context.isOneOf;
    final trackedNames = tracked.map((f) => f.codeName).toSet();
    return '${_utils.createMethod(
      returnType: 'public $_json',
      methodName: scope.storing ? 'toStore' : 'toJson',
      statements: [
        '$_json glMap__ = new HashMap<>();',
        if (typeName != null) 'glMap__.put("__typename", "$typeName");',
        ...fields.expand((field) => _toEntries(scope, field, context, omitNulls, trackedNames)),
        'return ${flattenColumns(scope, 'glMap__', fields)};'
      ],
    )}\n';
  }

  List<String> storeMethods(GLTypeDefinition def, [List<GLField> tracked = const []]) {
    def.addImport('$_package.client.GLStore');
    def.addImport('$_package.client.GLDbException');
    const scope = GLCodecScope.store();
    final fields = def.getSerializableFields(grammar.mode);
    return [
      fromMethod(fields, def.codeName, def, tracked: tracked, scope: scope),
      toMethod(fields.where((f) => !grammar.isResolved(f)).toList(), def, tracked: tracked, scope: scope),
    ];
  }

  List<String> geoStoreMethods(GLTypeDefinition def, [List<GLField> tracked = const []]) {
    def.addImport('$_package.client.GLStore');
    def.addImport('$_package.client.GLDbException');
    def.addImport(JavaImports.map);
    def.addImport(JavaImports.hashMap);
    const scope = GLCodecScope.store();
    final coordinates = def.fields.single;
    final typeName = grammar.geoJsonTypeName(grammar.geoKindOfType(def)!);
    final coordinatesScope = forField(scope, coordinates);
    return [
      _utils.createMethod(returnType: 'public $_json', methodName: 'toStore', statements: [
        '$_json glMap__ = new HashMap<>();',
        'glMap__.put("type", "$typeName");',
        'glMap__.put("${wireKeyOf(scope, coordinates)}", ${toExpr(coordinates.type, coordinates.codeName, scope: coordinatesScope, context: def)});',
        'return glMap__;',
      ]),
      fromMethod([coordinates], def.codeName, def, tracked: tracked, scope: scope),
    ];
  }

  List<String> documentMethods(GLInputDefinition input, [List<GLField> tracked = const []]) {
    final shape = grammar.documentShapes[input];
    if (shape == null) return const [];
    input
      ..addImport(JavaImports.map)
      ..addImport('java.util.LinkedHashMap')
      ..addImport(JavaImports.objects);
    if (shape.hasColumns || shape.members.any((m) => grammar.storeTagOf(m.target) != null)) {
      input.addImport('$_package.client.GLStore');
    }
    return [
      _utils.createMethod(returnType: 'public $_json', methodName: 'toStore', statements: [
        '$_json document = new LinkedHashMap<>();',
        for (final member in shape.members) ..._documentMember(input, member, tracked.map((f) => f.codeName).toSet()),
        'return ${shape.hasColumns ? 'GLStore.flat(document)' : 'document'};',
      ]),
    ];
  }

  List<String> _documentMember(GLInputDefinition input, GLDocumentMember member, Set<String> tracked) {
    final field = member.field;
    final name = 'this.${field.codeName}';
    final stored = toExpr(field.type, name, scope: storeScopeOf(member.target), context: input);
    final put = 'document.put("${member.storedName}", $stored);';
    if (!field.type.nullable) return [put];
    return [
      _utils.ifStatement(condition: '$name != null', ifBlockStatements: [put]),
      if (tracked.contains(field.codeName))
        _utils.ifStatement(condition: '$name == null && $nullSet.contains(${nullName(field)})', ifBlockStatements: [
          for (final key in grammar.isColumns(member.target) ? grammar.columnKeysOf(member.target) : [member.storedName])
            'document.put("$key", null);'
        ]),
    ];
  }

  /// The conversion methods a type or input carries: its wire methods, then the ones of the store.
  /// [fields] is what the wire methods cover; every serializable field by default.
  List<String> methodsOf(GLTokenWithFields def, {List<GLField>? fields, List<GLField> tracked = const []}) {
    final covered = fields ?? def.getSerializableFields(grammar.mode);
    final name = def is CodeNameMixin ? (def as CodeNameMixin).codeName : def.token;
    return [
      if (owner.emitsToJson(def)) toMethod(covered, def, tracked: tracked),
      if (owner.emitsFromJson(def)) fromMethod(covered, name, def, tracked: tracked),
      ..._storeMethodsOf(def, tracked),
    ];
  }

  List<String> _storeMethodsOf(GLTokenWithFields def, List<GLField> tracked) {
    switch (storeKindOf(def)) {
      case GLStoreKind.document:
        return documentMethods(def as GLInputDefinition, tracked);
      case GLStoreKind.geo:
        return geoStoreMethods(def as GLTypeDefinition, tracked);
      case GLStoreKind.entity:
        return storeMethods(def as GLTypeDefinition, tracked);
      case GLStoreKind.none:
        return const [];
    }
  }

  List<String> enumMethods(GLEnumDefinition def) => [
        _enumFromJson(def),
        _enumToJson(def),
        if (grammar.hasStoreForm(def)) ..._enumStoreMethods(def),
      ];

  String _enumToJson(GLEnumDefinition def) => _utils.createMethod(
        returnType: 'public String',
        methodName: 'toJson',
        statements: [
          _utils.switchStatement(
            expression: 'this',
            cases: [...def.values.map((v) => JavaCaseStatement(caseValue: v.codeName, statement: 'return "${v.value.token}";'))],
            defaultStatements: ['throw new IllegalArgumentException("Invalid ${def.codeName}: " + this);'],
          )
        ],
      );

  String _enumFromJson(GLEnumDefinition def) {
    final unknown = def.unknownValue;
    return _utils.createMethod(
      returnType: 'public static ${def.codeName}',
      methodName: 'fromJson',
      arguments: ['String value'],
      statements: [
        _utils.ifStatement(condition: 'value == null', ifBlockStatements: ['return null;']),
        _utils.switchStatement(
          expression: 'value',
          cases: [...def.values.map((v) => JavaCaseStatement(caseValue: '"${v.value.token}"', statement: 'return ${v.codeName};'))],
          defaultStatements: [
            unknown != null
                ? 'return ${unknown.codeName};'
                : 'throw new IllegalArgumentException("Invalid ${def.codeName}: " + value);',
          ],
        )
      ],
    );
  }

  List<String> _enumStoreMethods(GLEnumDefinition def) {
    final unknown = def.unknownValue;
    def.addImport('$_package.client.GLDbException');
    return [
      _utils.createMethod(returnType: 'public String', methodName: 'toStore', statements: [
        if (unknown != null)
          _utils.ifStatement(
            condition: 'this == ${unknown.codeName}',
            ifBlockStatements: ['throw new GLDbException("${def.codeName}.${unknown.codeName} cannot be serialized");'],
          ),
        'return toJson();',
      ]),
      _utils.createMethod(
        returnType: 'public static ${def.codeName}',
        methodName: 'fromStore',
        arguments: ['String value'],
        statements: [
          '${def.codeName} result = fromJson(value);',
          _utils.ifStatement(
            condition: unknown == null ? 'result == null' : 'result == null || result == ${unknown.codeName}',
            ifBlockStatements: ['throw GLDbException.decode("Unknown ${def.codeName} value in the stored document: " + value);'],
          ),
          'return result;',
        ],
      ),
    ];
  }

  /// The conversion members of [interface]: `toJson` as a declaration and the `fromJson` dispatching to its implementations.
  List<String> interfaceMethods(GLInterfaceDefinition interface, {bool to = true, bool from = true}) {
    final allowed = interface.getDirectiveByName(glInterfaceFieldAsProperties) == null;
    final writes = allowed && to;
    final reads = allowed && from;
    if (writes || reads) interface.addImport(JavaImports.map);
    final implementations = interface.getSerializableImplementations(serializer.mode);
    if (!(writes || reads) || implementations.isEmpty) return const [];
    return [
      '',
      if (writes) '$_json toJson();',
      if (reads)
        interface.syntheticImplementation != null
            ? syntheticInterfaceFromJson(interface)
            : _interfaceFromJson(interface.codeName, implementations),
    ];
  }

  String syntheticInterfaceFromJson(GLInterfaceDefinition interface) => _utils.createMethod(
        returnType: 'static ${interface.codeName}',
        methodName: 'fromJson',
        arguments: ['$_json json'],
        statements: ['return ${interface.syntheticImplementation!.codeName}.fromJson(json);'],
      );

  String _interfaceFromJson(String token, Set<GLTypeDefinition> subTypes) {
    final discriminator = grammar.restDiscriminators[token];
    if (discriminator != null) return _discriminatedFromJson(token, subTypes, discriminator);
    return _utils.createMethod(
      returnType: 'static $token',
      methodName: 'fromJson',
      arguments: ['$_json json'],
      statements: [
        'String typename = (String)json.get("__typename");',
        _utils.switchStatement(
          expression: 'typename',
          cases: [
            for (final st in subTypes)
              JavaCaseStatement(
                caseValue: '"${st.derivedFromType?.tokenInfo.token ?? st.tokenInfo.token}"',
                statement: 'return ${st.codeName}.fromJson(json);',
              ),
          ],
          defaultStatements: [
            'throw new RuntimeException(String.format("Invalid type %s. %s does not implement $token or not defined", typename, typename));',
          ],
        ),
      ],
    );
  }

  String _discriminatedFromJson(String token, Set<GLTypeDefinition> subTypes, GLRestDiscriminator discriminator) {
    String typeName(GLTypeDefinition t) => t.derivedFromType?.tokenInfo.token ?? t.tokenInfo.token;
    final byTypename = _utils.switchStatement(
      expression: 'typename',
      cases: [
        for (final t in subTypes) JavaCaseStatement(caseValue: '"${typeName(t)}"', statement: 'return ${t.codeName}.fromJson(json);'),
      ],
      defaultStatements: ['break;'],
    );
    final byValue = _utils.switchStatement(
      expression: 'value',
      cases: [
        for (final t in subTypes)
          JavaCaseStatement(
              caseValue: '"${discriminator.valueByType[typeName(t)] ?? typeName(t)}"', statement: 'return ${t.codeName}.fromJson(json);'),
      ],
      defaultStatements: [
        'throw new IllegalArgumentException("Cannot decode $token: unknown \\"${discriminator.field}\\" value (" + value + ")");',
      ],
    );
    return _utils.createMethod(
      returnType: 'static $token',
      methodName: 'fromJson',
      arguments: ['$_json json'],
      statements: [
        'String typename = (String)json.get("__typename");',
        _utils.ifStatement(condition: 'typename != null', ifBlockStatements: [byTypename]),
        'Object discriminator = json.get("${discriminator.field}");',
        _utils.ifStatement(
          condition: 'discriminator == null',
          ifBlockStatements: ['throw new IllegalArgumentException("Cannot decode $token: missing \\"${discriminator.field}\\" value");'],
        ),
        'String value = discriminator.toString();',
        byValue,
      ],
    );
  }

  /// The `fromJson` of an error type: the wire fields, then the message of the failure.
  String errorFromMethod(GLTypeDefinition type, List<GLField> fields) {
    final name = type.codeName;
    final args = [
      ...fields.map((f) => checkedFromExpr(f.type, 'json.get("${f.name.token}")', '$name.${f.name.token}', context: type)),
      'message',
    ];
    final checks = [
      for (final f in fields)
        if (!f.type.nullable && f.initialValue == null)
          _utils.ifStatement(
            condition: 'json.get("${f.name.token}") == null',
            ifBlockStatements: ['throw new IllegalArgumentException("$name.${f.name.token} is missing or null in the response");'],
          ),
    ];
    return '@SuppressWarnings("unchecked")\n${_utils.createMethod(
      returnType: 'public static $name',
      methodName: 'fromJson',
      arguments: ['$_json json', 'String message'],
      statements: [...checks, 'return new $name(', args.join(',\n').ident(), ');'],
    )}';
  }

  /// The `toJson` of an error type a server writes.
  String errorToMethod(GLTypeDefinition type, List<GLField> fields) => '@Override\n${_utils.createMethod(
        returnType: 'public Map<String, Object>',
        methodName: 'toJson',
        statements: [
          'Map<String, Object> map = new LinkedHashMap<>();',
          ...fields.map((f) => 'map.put("${f.name.token}", ${toExpr(f.type, f.codeName, context: type)});'),
          'return map;',
        ],
      )}';
}
