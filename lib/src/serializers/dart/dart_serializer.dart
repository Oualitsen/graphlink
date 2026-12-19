import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/serializers/dart/dart_data_serializer.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_geo_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/serializers/gl_mapping_serializer.dart';
import 'package:graphlink/src/graphql_string_literal.dart';
import 'package:graphlink/src/dart_code_gen_utils.dart';
import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/model/gl_class_model.dart';
import 'package:graphlink/src/model/gl_rest_discriminator.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_error.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_interface_definition.dart';
import 'package:graphlink/src/model/gl_token.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/scalar_codec.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/serializers/annotation_serializer.dart';
import 'package:graphlink/src/serializers/gl_serializer.dart';
import 'package:graphlink/src/serializers/json_expressions.dart';
import 'package:graphlink/src/serializers/dart/dart_mapping_serializer.dart';

const dartDomainErrorBase = 'GraphLinkDomainError';
const dartDomainErrorFile = 'graph_link_domain_error.dart';

class DartSerializer extends GLSerializer with JsonExpressions {
  @override
  late final GLMappingSerializer mapping = DartMappingSerializer(this);

  final codeGenUtils = DartCodeGenUtils();

  @override
  Map<String, String> get defaultTypeMap => const {
    "ID": "String",
    "String": "String",
    "Float": "double",
    "Int": "int",
    "Boolean": "bool",
    "Null": "null",
    "Long": "int",
    "gqlMapStrObj": "Map<String, dynamic>",
    "dynamicValue": "dynamic",
    "void": "void",
  };

  DartSerializer(super.grammar,
      {super.typeMapOverrides = const {}, required super.importPrefix}) {
    _initAnnotations();
  }

  void _initAnnotations() {
    grammar.handleAnnotations(AnnotationSerializer.serializeAnnotation);
  }

  @override
  String doSerializeEnumDefinition(GLEnumDefinition def) {
    final decorators = serializeDecorators(def.getDirectives());
    final unknown = def.unknownValue;
    final source = codeGenUtils.createEnum(
      enumName: def.codeName,
      enumValues: def.allValues.map(doSerializeEnumValue).toList(),
      methods: [
        codeGenUtils.createMethod(
          methodName: "toJson",
          returnType: "String",
          arguments: [],
          namedArguments: false,
          statements: [
            codeGenUtils.switchStatement(
              expression: "this",
              cases: [
                ...def.values.map((val) => DartCaseStatement(caseValue: val.codeName, statement: 'return "${val.token}";')),
                if (unknown != null)
                  DartCaseStatement(
                      caseValue: unknown.codeName,
                      statement: 'throw StateError("${def.codeName}.${unknown.codeName} cannot be serialized");'),
              ],
            ),
          ],
        ),
        codeGenUtils.createMethod(
          methodName: "fromJson",
          arguments: ['String value'],
          namedArguments: false,
          returnType: 'static ${def.codeName}',
          statements: [
            codeGenUtils.switchStatement(
              expression: 'value',
              cases: [
                ...def.values.map((val) => DartCaseStatement(
                    caseValue: '"${val.token}"', statement: 'return ${def.codeName}.${val.codeName};')),
              ],
              defaultStatements: [
                unknown != null
                    ? 'return ${def.codeName}.${unknown.codeName};'
                    : 'throw ArgumentError("Invalid ${def.codeName}: \$value");',
              ],
            ),
          ],
        ),
        if (grammar.hasStoreForm(def)) ..._enumStoreMethods(def),
      ],
    );
    return decorators.isEmpty ? "$source\n" : "$decorators\n$source\n";
  }

  List<String> _enumStoreMethods(GLEnumDefinition def) {
    final unknown = def.unknownValue;
    if (unknown != null) def.addImport('$importPrefix/client/graph_link_store.dart');
    return [
      codeGenUtils.createMethod(
        methodName: 'toStore',
        returnType: 'String',
        arguments: [],
        namedArguments: false,
        statements: [
          if (unknown != null)
            codeGenUtils.ifStatement(
              condition: 'this == ${def.codeName}.${unknown.codeName}',
              ifBlockStatements: ["throw const GLDbException('${def.codeName}.${unknown.codeName} cannot be serialized');"],
            ),
          'return toJson();',
        ],
      ),
      codeGenUtils.createMethod(
        methodName: 'fromStore',
        arguments: ['String value'],
        namedArguments: false,
        returnType: 'static ${def.codeName}',
        statements: [
          codeGenUtils.constDecl('result', 'fromJson(value)'),
          if (unknown != null)
            codeGenUtils.ifStatement(
              condition: 'result == ${def.codeName}.${unknown.codeName}',
              ifBlockStatements: ["throw GLDbException.decode('Unknown ${def.codeName} value in the stored document: \$value');"],
            ),
          'return result;',
        ],
      ),
    ];
  }

  @override
  String doSerializeEnumValue(GLEnumValue value) {
    var deprecation = serializeEnumValueDeprecation(value);
    var decorators = serializeDecorators(value.getDirectives(), joiner: " ");
    var parts = [deprecation, decorators, value.codeName].where((s) => s.isNotEmpty).join(" ");
    // Clean up double spaces from empty deprecation or decorators.
    return parts.replaceAll(RegExp(r'  +'), ' ').trim();
  }

  @override
  String serializeFieldDeprecation(GLField field) {
    if (!field.isDeprecated) return '';
    final reason = field.deprecationReason ?? 'No longer supported';
    final escaped = reason.replaceAll(r'\', r'\\').replaceAll("'", r"\'").replaceAll(r'$', r'\$').replaceAll('\r', '').replaceAll('\n', r'\n');
    return "@Deprecated('$escaped')\n";
  }

  @override
  String serializeEnumValueDeprecation(GLEnumValue value) {
    if (!value.isDeprecated) return '';
    final reason = value.deprecationReason ?? 'No longer supported';
    final escaped = reason.replaceAll(r'\', r'\\').replaceAll("'", r"\'").replaceAll(r'$', r'\$').replaceAll('\r', '').replaceAll('\n', r'\n');
    return "@Deprecated('$escaped')";
  }

  @override
  String doSerializeField(GLField def, bool immutable, bool isTypeField,
      {bool isOverride = false}) {
    final type = def.type;
    final name = def.codeName;
    final builder = StringBuffer(serializeDecorators(def.getDirectives()));
    if (isOverride) {
      builder.writeln("@override");
    }
    if (immutable) {
      builder.write("final ");
    } else {
      builder.write(" ");
    }
    builder.write("${serializeType(type)} $name;");
    return builder.toString();
  }

  @override
  String serializeType(GLType def) {
    if (def is GLVoidType) {
      return 'void';
    }
    String postfix = "";
    if (def.nullable) {
      postfix = "?";
    }
    String dartTpe;
    if (def is GLMapType) {
      dartTpe = "Map<${serializeType(def.keyType)}, ${serializeType(def.valueType)}>";
    } else if (def is GLListType) {
      dartTpe = "List<${serializeType(def.inlineType)}>";
    } else {
      final token = def.token;
      dartTpe = getTypeNameFromGQExternal(token) ?? resolveCodeName(token);
    }
    final wrapper = def.wrapper;
    if (wrapper != null) {
      dartTpe = "$wrapper<$dartTpe>";
    }
    return "$dartTpe$postfix";
  }

  @override
  String doSerializeInputDefinition(GLInputDefinition def) {
    var buffer = StringBuffer();
    var decorators = serializeDecorators(def.getDirectives());
    if (decorators.isNotEmpty) {
      buffer.writeln(decorators.trim());
    }
    final fields = def.getSerializableFields(grammar.mode);
    final mappingMethods = generateMappingMethods(def);
    var inputClass =
        codeGenUtils.createClass(className: def.codeName, statements: [
      ...fields.map((e) => serializeField(e, true, false)),
      codeGenUtils.createMethod(
          methodName: def.codeName,
          namedArguments: true,
          isConst: true,
          arguments: fields.map((e) => toConstructorDeclaration(e)).toList()),
      if (emitsToJson(def)) generateToJson(fields, omitNulls: def.isOneOf),
      if (emitsFromJson(def)) generateFromJson(fields, def.codeName),
      ...DartDataSerializer(this).inputMethods(def),
      ...mappingMethods,
    ]);

    buffer.writeln(inputClass);
    return buffer.toString();
  }

  @override
  String serializeDefaultLiteral(GLType type, Object? value, {bool needsConst = false}) {
    if (value == null) return 'null';
    if (value is int) return '$value';
    if (value is double) return '$value';
    if (value is bool) return '$value';
    if (value is List) {
      final innerType = type.inlineType;
      final items = value.map((e) => serializeDefaultLiteral(innerType, e, needsConst: false)).join(', ');
      return needsConst ? 'const [$items]' : '[$items]';
    }
    if (value is Map) {
      final inputDef = grammar.inputs[type.token];
      final args = value.entries.map((e) {
        final field = inputDef?.fields.firstWhere((f) => f.name.token == e.key);
        final fieldType = field?.type ?? type;
        final key = field?.codeName ?? e.key;
        return '$key: ${serializeDefaultLiteral(fieldType, e.value, needsConst: false)}';
      }).join(', ');
      return needsConst ? 'const ${resolveCodeName(type.token)}($args)' : '${resolveCodeName(type.token)}($args)';
    }
    if (value is String) {
      if (grammar.enums.containsKey(type.token)) {
        return '${resolveCodeName(type.token)}.${grammar.enumConstantName(type.token, value)}';
      }
      return stringLiteral(decodeGraphqlString(value));
    }
    return "'$value'";
  }

  @override
  String stringLiteral(String decoded) =>
      "'${escapeStringBody(decoded, quote: "'", dollar: true, control: (unit) => '\\x${unit.toRadixString(16).padLeft(2, '0')}')}'";

  String toConstructorDeclaration(GLField field) {
    if (grammar.nullableFieldsRequired || (!field.type.nullable && field.initialValue == null)) {
      return "required this.${field.codeName}";
    } else if (field.initialValue != null) {
      final lit = serializeDefaultLiteral(field.type, field.initialValue, needsConst: true);
      return "this.${field.codeName} = $lit";
    } else {
      return "this.${field.codeName}";
    }
  }

  String generateFromJson(List<GLField> fields, String token) {
    var buffer = StringBuffer();

    buffer.writeln(
      codeGenUtils.createMethod(
          methodName: storing ? 'fromStore' : 'fromJson',
          returnType: 'static ${token}',
          namedArguments: false,
          arguments: [
            'Map<String, dynamic> json'
          ],
          statements: [
            ..._requiredFieldChecks(fields, token),
            'return ${token}(',
            ...fields.map((e) => forField(e, () => fieldFromJson(e, owner: token))).map((e) => "${e},".ident()),
            ');'
          ]),
    );
    return buffer.toString();
  }

  List<String> _requiredFieldChecks(List<GLField> fields, String token) {
    return [
      for (final field in fields)
        if (!field.type.nullable && field.initialValue == null && !storesColumns(field))
          codeGenUtils.ifStatement(
            condition: "json['${wireKeyOf(field)}'] == null",
            ifBlockStatements: [
              storing
                  ? "throw const GLDbException.decode('$token.${field.name} is missing or null in the stored document');"
                  : "throw const FormatException('$token.${field.name} is missing or null in the response');"
            ],
          ),
    ];
  }

  String generateToJson(List<GLField> fields, {String? typeName, bool omitNulls = false}) {
    var buffer = StringBuffer();

    buffer.writeln(codeGenUtils.method(
        returnType: 'Map<String, dynamic>',
        methodName: storing ? 'toStore' : 'toJson',
        statements: [
          'return ${flatStart(fields)}{',
          if (typeName != null) "'__typename': '$typeName',".ident(),
          ...fields
              .map((field) => (omitNulls ? 'if (${field.codeName} != null) ' : '') + forField(field, () => fieldToJson(field)))
              .map((e) => "${e},".ident()),
          '}${flatEnd(fields)};'
        ]));
    return buffer.toString();
  }

  String fieldToJson(GLField field) => "'${wireKeyOf(field)}': ${toJsonExpr(field.type, field.codeName)}";

  String fieldFromJson(GLField field, {String? owner}) {
    final source = storedValueOf(field, 'json', (key) => "json['$key']");
    final read = fromJsonExpr(field.type, source);
    if (!storing || owner == null) return '${field.codeName}: $read';
    return "${field.codeName}: GLStore.field('$owner.${field.name.token}', $source, () => $read)";
  }

  @override
  String listToJson(GLType list, String value, String element, String body, GLImportSink? context) =>
      element == body ? value : DartCodeGenUtils.mapToList(receiver: value, param: element, body: body, nullable: list.nullable);

  @override
  String listFromJson(GLType list, String json, String element, String body, GLImportSink? context) =>
      DartCodeGenUtils.mapToList(
          receiver: '($json as List<dynamic>${list.nullable ? '?' : ''})', param: element, body: body, nullable: list.nullable);

  @override
  String modelToJson(GLType type, String value) => '$value${type.nullable ? "?." : "."}${storing ? 'toStore' : 'toJson'}()';

  @override
  String enumFromJson(GLType type, String json) => DartCodeGenUtils.nullSafeExpr(
      json, '${resolveCodeName(type.token)}.${storing ? 'fromStore' : 'fromJson'}($json as String)', type.nullable);

  @override
  String modelFromJson(GLType type, String json) => DartCodeGenUtils.nullSafeExpr(
      json, '${resolveCodeName(type.token)}.${storing ? 'fromStore' : 'fromJson'}($json${_isColumnsRead(json) ? '' : ' as Map<String, dynamic>'})', type.nullable);

  bool _isColumnsRead(String json) => storing && json.startsWith('GLStore.columns(');

  @override
  String plainFromJson(GLType type, String json, {GLImportSink? context}) {
    final serialized = serializeType(type);
    if (serialized == 'double' || serialized == 'double?') {
      return '($json as num${type.nullable ? '?' : ''})${type.nullable ? '?.' : '.'}toDouble()';
    }
    if (storing && (serialized == 'int' || serialized == 'int?')) return 'GLStore.integer($json)${type.nullable ? '' : '!'}';
    return '$json as $serialized';
  }

  static const _jsonTypeCasts = {
    'String': '(@ as String)',
    'Int': '(@ as int)',
    'Double': '(@ as num).toDouble()',
    'Bool': '(@ as bool)',
    'Map': '(@ as Map<String, dynamic>)',
    'List': '(@ as List<dynamic>)',
  };

  @override
  String scalarFromJson(GLScalarCodec codec, String json, {required bool nullable, GLImportSink? context}) {
    final cast = _jsonTypeCasts[codec.jsonType];
    final source = cast != null && codec.canDecode ? cast.replaceAll('@', json) : json;
    return DartCodeGenUtils.nullSafeExpr(json, codec.decode(source), nullable);
  }

  @override
  String scalarToJson(GLScalarCodec codec, String value, {required bool nullable}) {
    if (!nullable) return codec.encode(value);
    final encoded = codec.encode('$value!');
    final chain = RegExp('^${RegExp.escape(value)}!(\\.\\w+(\\(\\))?)+\$');
    if (chain.hasMatch(encoded)) return encoded.replaceFirst('$value!', '$value?');
    return DartCodeGenUtils.nullSafeExpr(value, encoded, nullable);
  }

  @override
  String doSerializeTypeDefinition(GLTypeDefinition def) {
    if (def is GLInterfaceDefinition) {
      return serializeInterface(def);
    } else {
      return _doSerializeTypeDefinition(def);
    }
  }

  String _doSerializeTypeDefinition(GLTypeDefinition def) {
    final codeName = def.codeName;
    final implementations = def is GLInterfaceDefinition
        ? def.getSerializableImplementations(mode)
        : <GLTypeDefinition>{};

    final interfaceNames = def.interfaceNames.map((e) => resolveCodeName(e.token)).toSet();
    interfaceNames.addAll(implementations.map((e) => e.codeName));
    var decorators = serializeDecorators(def.getDirectives());
    var buffer = StringBuffer();
    if (decorators.isNotEmpty) {
      buffer.writeln(decorators);
    }
    final fields = def.getSerializableFields(grammar.mode);
    var equalsHascodeCode = generateEqualsAndHashCode(def);
    buffer.writeln(codeGenUtils.createClass(
      className: codeName,
      baseClassNames: interfaceNames.toList(),
      statements: [
        ...fields.map((e) =>
            serializeField(e, true, true, isOverride: def.isOverride(e))),
        codeGenUtils.createMethod(
            methodName: codeName,
            namedArguments: false,
            isConst: true,
            arguments: [serializeContructorArgs(fields)]),
        if (equalsHascodeCode.isNotEmpty) equalsHascodeCode,
        if (emitsToJson(def)) generateToJson(fields, typeName: def.jsonTypeName),
        if (emitsFromJson(def)) generateFromJson(fields, codeName),
        if (grammar.isGeoType(def)) ..._geoJsonStoreMethods(def),
        if (!grammar.isGeoType(def) && grammar.isStoreType(def)) ..._storeMethods(def, fields),
        ...generateMappingMethods(def),
      ],
    ));
    return buffer.toString();
  }

  List<String> _storeMethods(GLTypeDefinition def, List<GLField> fields) {
    def.addImport('$importPrefix/client/graph_link_store.dart');
    return inStoreForm(() => [
          generateToJson(fields.where((f) => !grammar.isResolved(f)).toList()),
          generateFromJson(fields, def.codeName),
        ]);
  }

  List<String> _geoJsonStoreMethods(GLTypeDefinition def) {
    def.addImport('$importPrefix/client/graph_link_store.dart');
    final coordinates = def.fields.single;
    final typeName = grammar.geoJsonTypeName(grammar.geoKindOfType(def)!);
    return inStoreForm(() => [
          codeGenUtils.createMethod(
              returnType: 'Map<String, dynamic>',
              methodName: 'toStore',
              namedArguments: false,
              arguments: [],
              statements: [
                'return {',
                "'type': ${stringLiteral(typeName)},".ident(),
                '${forField(coordinates, () => fieldToJson(coordinates))},'.ident(),
                '};',
              ]),
          generateFromJson([coordinates], def.codeName),
        ]);
  }

  String serializeErrorDefinition(GLErrorDefinition def) {
    final codeName = def.type.codeName;
    final fields = def.type.getSerializableFields(grammar.mode);
    final source = codeGenUtils.createClass(
      className: codeName,
      extendsClassName: dartDomainErrorBase,
      statements: [
        ...fields.map((e) => serializeField(e, true, true)),
        codeGenUtils.createMethod(
          methodName: codeName,
          namedArguments: false,
          isConst: true,
          arguments: ['{${[...fields.map(toConstructorDeclaration), "String message = ''"].join(', ')}}'],
          initializers: ['super(message)'],
        ),
        codeGenUtils.createMethod(
          returnType: 'static $codeName',
          methodName: 'fromJson',
          namedArguments: false,
          arguments: ['Map<String, dynamic> json', "{String message = ''}"],
          statements: [
            'return $codeName(',
            ...[...fields.map(fieldFromJson), 'message: message'].map((e) => '$e,'.ident()),
            ');',
          ],
        ),
      ],
    );
    return serializeWithImport(def.type, '${serializeImport('$importPrefix/client/$dartDomainErrorFile')}\n\n$source');
  }

  String generateEqualsAndHashCode(GLTypeDefinition def) {
    var fieldsToInclude = def.getIdentityFields(grammar);
    if (fieldsToInclude.isNotEmpty) {
      return equalsHascodeCode(def, fieldsToInclude);
    }
    return "";
  }

  String equalsHascodeCode(GLTypeDefinition def, Set<String> fields) {
    final token = def.codeName;
    var buffer = StringBuffer();
    buffer.writeln('@override');
    buffer.writeln(codeGenUtils.createMethod(
        returnType: 'bool operator',
        methodName: "==",
        namedArguments: false,
        arguments: [
          'Object other'
        ],
        statements: [
          codeGenUtils.ifStatement(
              condition: 'identical(this, other)',
              ifBlockStatements: ['return true;']),
          'return other is $token &&',
          "${fields.map((e) => "$e == other.$e").join(" && ")};"
        ]));

    buffer.writeln();
    buffer.writeln('@override');
    buffer.writeln(codeGenUtils.createMethod(
        returnType: "int get",
        methodName: "hashCode => Object.hashAll([${fields.join(", ")}])"));

    return buffer.toString();
  }

  String serializeContructorArgs(List<GLField> fields) {
    if (fields.isEmpty) {
      return "";
    }
    String nonCommonFields;
    if (fields.isEmpty) {
      nonCommonFields = "";
    } else {
      nonCommonFields =
          fields.map((e) => toConstructorDeclaration(e)).join(", ");
    }

    var combined =
        [nonCommonFields].where((element) => element.isNotEmpty).toSet();
    if (combined.isEmpty) {
      return "";
    } else if (combined.length == 1) {
      return "{${combined.first}}";
    }
    return "{${[nonCommonFields].join(", ")}}";
  }

  static String _serializeToJsonForInterface(String token) {
    return "Map<String, dynamic> toJson();";
  }

  @override
  String serializeSyntheticInterfaceFromJson(GLInterfaceDefinition interface) {
    return codeGenUtils.createMethod(
        returnType: 'static ${interface.codeName}',
        methodName: 'fromJson',
        namedArguments: false,
        arguments: ['Map<String, dynamic> json'],
        statements: ['return ${interface.syntheticImplementation!.codeName}.fromJson(json);']);
  }

  String _serializeFromJsonForInterface(
    String token,
    Set<GLTypeDefinition> implementations,
  ) {
    return codeGenUtils.createMethod(
        returnType: 'static ${token}',
        methodName: 'fromJson',
        namedArguments: false,
        arguments: [
          'Map<String, dynamic> json'
        ],
        statements: grammar.restDiscriminators.containsKey(token)
            ? _discriminatedFromJsonBody(token, implementations, grammar.restDiscriminators[token]!)
            : [
          "var typename = json['__typename'] as String;",
          codeGenUtils.switchStatement(
            expression: 'typename',
            cases: [
              ...implementations.map((st) => DartCaseStatement(
                  caseValue:
                      "'${st.derivedFromType?.tokenInfo.token ?? st.tokenInfo.token}'",
                  statement: 'return ${st.codeName}.fromJson(json);'))
            ],
            defaultStatements:
                ['throw ArgumentError("Invalid type \$typename. \$typename does not implement $token or not defined");'],
          ),
        ]);
  }

  List<String> _discriminatedFromJsonBody(
    String token,
    Set<GLTypeDefinition> implementations,
    GLRestDiscriminator discriminator,
  ) {
    String typeName(GLTypeDefinition t) => t.derivedFromType?.tokenInfo.token ?? t.tokenInfo.token;
    final byTypename = codeGenUtils.switchStatement(
      expression: 'typename',
      cases: [
        for (final t in implementations)
          DartCaseStatement(caseValue: "'${typeName(t)}'", statement: 'return ${t.codeName}.fromJson(json);'),
      ],
    );
    final byValue = codeGenUtils.switchStatement(
      expression: 'discriminator',
      cases: [
        for (final t in implementations)
          DartCaseStatement(
              caseValue: "'${discriminator.valueByType[typeName(t)] ?? typeName(t)}'",
              statement: 'return ${t.codeName}.fromJson(json);'),
      ],
      defaultStatements: [
        "throw ArgumentError('Cannot decode $token: unknown or missing \"${discriminator.field}\" value (\$discriminator)');",
      ],
    );
    return [
      "final typename = json['__typename'];",
      byTypename,
      "final discriminator = json['${discriminator.field}'];",
      byValue,
    ];
  }

  String serializeInterface(GLInterfaceDefinition interface) {
    final codeName = interface.codeName;
    final fields = interface.getSerializableFields(grammar.mode);
    final decorators = serializeDecorators(interface.getDirectives());
    final serialisableImplemenations = interface.getSerializableImplementations(mode);
    final source = codeGenUtils.createInterface(
      className: codeName,
      baseInterfaceNames: interface.interfaces.map((e) => resolveCodeName(e.tokenInfo.token)).toList(),
      statements: [
        for (var field in fields) _serializeInterfaceMember(interface, field),
        if (emitsToJson(interface)) _serializeToJsonForInterface(codeName),
        if (emitsFromJson(interface)) ...[
          if (interface.syntheticImplementation != null)
            serializeSyntheticInterfaceFromJson(interface)
          else if (serialisableImplemenations.isNotEmpty)
            _serializeFromJsonForInterface(codeName, serialisableImplemenations),
        ],
      ],
    );
    return decorators.isEmpty ? "$source\n" : "${decorators.trim()}\n$source\n";
  }

  String _serializeInterfaceMember(GLInterfaceDefinition interface, GLField field) {
    final decorators = serializeDecorators(field.getDirectives());
    final declaration =
        interface.fieldAsMethods ? serializeMethodDeclaration(field) : serializeGetterDeclaration(field);
    return decorators.isEmpty ? "$declaration;" : "${decorators.trim()}\n$declaration;";
  }

  String serializeGetterDeclaration(GLField field) {
    return """${serializeType(field.type)} get ${field.codeName}""";
  }

  String serializeMethodDeclaration(GLField field) {
    final args = field.arguments
        .map((a) => "${serializeType(a.type)} ${a.codeName}")
        .join(", ");
    return "${serializeType(field.type)} ${field.codeName}($args)";
  }

  @override
  String getFileNameFor(GLToken token) {
    return "${resolveCodeName(token.token).toSnakeCase()}.dart";
  }

  @override
  String serializeImportToken(GLToken token) {
    String? init;
    if (token is GLEnumDefinition) {
      init = "enums/${getFileNameFor(token)}";
    } else if (token is GLInterfaceDefinition) {
      init = "interfaces/${getFileNameFor(token)}";
    } else if (token is GLTypeDefinition) {
      init = "types/${getFileNameFor(token)}";
    } else if (token is GLInputDefinition) {
      init = "inputs/${getFileNameFor(token)}";
    } 

    return "import '${importPrefix}/${init}';";
  }

  @override
  String serializeImport(String import) {
    return import.startsWith('import ') ? import : """import '$import';""";
  }

  @override
  String serializeGlClass(GLClassModel theClass,
      {bool withImports = true}) {
    if (!withImports || theClass.importDepencies.isEmpty && theClass.imports.isEmpty) {
      return super.serializeGlClass(theClass, withImports: withImports);
    }
    final tokenImports = theClass.importDepencies
        .map((dep) => serializeImportToken(dep))
        .where((l) => l.trim().isNotEmpty)
        .toList();
    final simpleImports = theClass.imports.map((imp) => serializeImport(imp)).toList();
    final merged = GLClassModel(
      imports: {...tokenImports, ...simpleImports}.toList(),
      body: theClass.body,
    );
    return super.serializeGlClass(merged, withImports: withImports);
  }
}
