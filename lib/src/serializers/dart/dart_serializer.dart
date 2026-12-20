import 'package:graphlink/src/serializers/dart/dart_data_serializer.dart';
import 'package:graphlink/src/serializers/gl_mapping_serializer.dart';
import 'package:graphlink/src/graphql_string_literal.dart';
import 'package:graphlink/src/dart_code_gen_utils.dart';
import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/model/gl_class_model.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_error.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_interface_definition.dart';
import 'package:graphlink/src/model/gl_token.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_null_presence_extension.dart';
import 'package:graphlink/src/serializers/annotation_serializer.dart';
import 'package:graphlink/src/serializers/gl_serializer.dart';
import 'package:graphlink/src/serializers/dart/dart_json_codec.dart';
import 'package:graphlink/src/serializers/dart/dart_mapping_serializer.dart';

const dartDomainErrorBase = 'GraphLinkDomainError';
const dartDomainErrorFile = 'graph_link_domain_error.dart';

class DartSerializer extends GLSerializer {
  @override
  late final DartJsonCodec codec = DartJsonCodec(this);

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
    final source = codeGenUtils.createEnum(
      enumName: def.codeName,
      enumValues: def.allValues.map(doSerializeEnumValue).toList(),
      methods: codec.enumMethods(def),
    );
    return decorators.isEmpty ? "$source\n" : "$decorators\n$source\n";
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
    final tracked = grammar.nullTrackedFields(def);
    var inputClass =
        codeGenUtils.createClass(className: def.codeName, statements: [
      ...fields.map((e) => serializeField(e, true, false)),
      if (tracked.isEmpty)
        codeGenUtils.createMethod(
            methodName: def.codeName,
            namedArguments: true,
            isConst: true,
            arguments: fields.map((e) => toConstructorDeclaration(e)).toList())
      else
        ...trackedConstructors(def.codeName, fields, tracked),
      ...codec.methodsOf(def, fields: fields),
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
  String stringLiteral(String decoded) => codeGenUtils.stringLiteral(decoded);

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

  bool _isRequiredArgument(GLField field) =>
      grammar.nullableFieldsRequired || (!field.type.nullable && field.initialValue == null);

  List<String> trackedConstructors(String className, List<GLField> fields, List<GLField> tracked) {
    final trackedNames = tracked.map((f) => f.codeName).toSet();
    const absent = DartJsonCodec.absent;
    String parameter(GLField f) {
      if (_isRequiredArgument(f)) {
        return trackedNames.contains(f.codeName) ? 'required Object? ${f.codeName}' : 'required this.${f.codeName}';
      }
      return 'Object? ${f.codeName} = $absent';
    }

    String? initializer(GLField f) {
      final name = f.codeName;
      if (_isRequiredArgument(f) && !trackedNames.contains(name)) return null;
      final fallback = f.initialValue == null || _isRequiredArgument(f)
          ? 'null'
          : serializeDefaultLiteral(f.type, f.initialValue, needsConst: false);
      return '$name = ${codeGenUtils.ternaryOp(condition: 'identical($name, $absent)', positiveStatement: fallback, negativeStatement: '$name as ${serializeType(f.type)}')}';
    }

    return [
      'final Set<String> ${DartJsonCodec.nullSet};',
      'static const Object $absent = Object();',
      codeGenUtils.createMethod(
          returnType: 'factory',
          methodName: className,
          namedArguments: true,
          arguments: [for (final f in fields) '${_isRequiredArgument(f) ? 'required ' : ''}${serializeType(f.type)} ${f.codeName}'],
          redirectTo: '$className._'),
      codeGenUtils.createMethod(
          methodName: '$className._',
          namedArguments: true,
          arguments: fields.map(parameter).toList(),
          initializers: [
            ...fields.map(initializer).whereType<String>(),
            '${DartJsonCodec.nullSet} = {${tracked.map((f) => "if (${f.codeName} == null) '${f.codeName}'").join(', ')}}',
          ]),
    ];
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
    final tracked = grammar.nullTrackedFields(def);
    var equalsHascodeCode = generateEqualsAndHashCode(def);
    buffer.writeln(codeGenUtils.createClass(
      className: codeName,
      baseClassNames: interfaceNames.toList(),
      statements: [
        ...fields.map((e) =>
            serializeField(e, true, true, isOverride: def.isOverride(e))),
        if (tracked.isEmpty)
          codeGenUtils.createMethod(
              methodName: codeName,
              namedArguments: false,
              isConst: true,
              arguments: [serializeContructorArgs(fields)])
        else
          ...trackedConstructors(codeName, fields, tracked),
        if (equalsHascodeCode.isNotEmpty) equalsHascodeCode,
        ...codec.methodsOf(def, fields: fields),
        ...generateMappingMethods(def),
      ],
    ));
    return buffer.toString();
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
        codec.errorFromMethod(def.type, fields),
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

  String serializeInterface(GLInterfaceDefinition interface) {
    final codeName = interface.codeName;
    final fields = interface.getSerializableFields(grammar.mode);
    final decorators = serializeDecorators(interface.getDirectives());
    final source = codeGenUtils.createInterface(
      className: codeName,
      baseInterfaceNames: interface.interfaces.map((e) => resolveCodeName(e.tokenInfo.token)).toList(),
      statements: [
        for (var field in fields) _serializeInterfaceMember(interface, field),
        ...codec.interfaceMethods(interface),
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
