import 'package:graphlink/src/serializers/kotlin/kotlin_data_serializer.dart';
import 'package:graphlink/src/serializers/gl_mapping_serializer.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:graphlink/src/graphql_string_literal.dart';
import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/kotlin_code_gen_utils.dart';
import 'package:graphlink/src/model/gl_class_model.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_error.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_interface_definition.dart';
import 'package:graphlink/src/model/gl_token.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/gl_serializer.dart';
import 'package:graphlink/src/serializers/kotlin/kotlin_json_codec.dart';
import 'package:graphlink/src/serializers/json_codec.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/serializers/kotlin/kotlin_imports.dart';
import 'package:graphlink/src/serializers/kotlin/kotlin_mapping_serializer.dart';


String _listOf(String inner) => 'List<$inner>';

const kotlinDomainErrorBase = 'GraphLinkDomainError';

class KotlinSerializer extends GLSerializer {
  @override
  late final KotlinJsonCodec codec = KotlinJsonCodec(this);

  @override
  late final GLMappingSerializer mapping = KotlinMappingSerializer(this);

  final bool inputsAsDataClass;

  final bool typesAsDataClass;

  final codeGenUtils = KotlinCodeGenUtils();

  @override
  Map<String, String> get defaultTypeMap => const {
        'ID': 'String',
        'String': 'String',
        'Float': 'Double',
        'Int': 'Int',
        'Boolean': 'Boolean',
        'Long': 'Long',
        'Null': 'null',
        'gqlMapStrObj': 'Map<String, Any?>',
        'dynamicValue': 'Any',
        'void': 'Unit',
      };

  KotlinSerializer(
    super.grammar, {
    this.inputsAsDataClass = true,
    this.typesAsDataClass = true,
    super.typeMapOverrides = const {},
    required super.importPrefix,
  });

  static String _keyword(bool immutable) => immutable ? 'val' : 'var';

  // ── Type serialization ──────────────────────────────────────────────────────

  @override
  String serializeType(GLType def) {
    if (def is GLVoidType) {
      return 'Unit';
    }
    String type;
    if (def is GLMapType) {
      // kotlin.collections.Map is part of Kotlin's implicit default imports
      // (same as List/Set) — no addImport call needed, unlike Java's java.util.Map.
      type = 'Map<${serializeType(def.keyType)}, ${serializeType(def.valueType)}>';
    } else if (def is GLListType) {
      final inner = serializeType(def.inlineType);
      type = _listOf(inner);
    } else {
      final token = def.token;
      type = getTypeNameFromGQExternal(token) ?? resolveCodeName(token);
    }
    final wrapper = def.wrapper;
    if (wrapper != null) {
      type = '$wrapper<$type>';
    }
    return def.nullable ? '$type?' : type;
  }

  // ── Field serialization ─────────────────────────────────────────────────────

  @override
  String doSerializeField(GLField def, bool immutable, bool isTypeField,
      {bool isOverride = false}) {
    final type = serializeType(def.type);
    final keyword = _keyword(immutable);
    final nullable = def.type.nullable;
    final deprecation = serializeFieldDeprecation(def);
    final line = nullable
        ? '$keyword ${def.codeName}: $type = null'
        : '$keyword ${def.codeName}: $type';
    return '$deprecation$line';
  }

  // ── Enum ────────────────────────────────────────────────────────────────────

  @override
  String doSerializeEnumDefinition(GLEnumDefinition def) {
    final values = def.allValues.map(doSerializeEnumValue).toList();
    final members = codec.enumMembers(def);
    final body = <String>[
      ...members.instance,
      '',
      codeGenUtils.companionObject(members.companion),
    ];

    return codeGenUtils.enumClass(name: def.codeName, values: values, body: body.isEmpty ? null : body);
  }

  @override
  String doSerializeEnumValue(GLEnumValue value) {
    final deprecation = serializeEnumValueDeprecation(value);
    if (deprecation.isEmpty) return value.codeName;
    return '$deprecation ${value.codeName}';
  }

  @override
  String serializeFieldDeprecation(GLField field) {
    if (!field.isDeprecated) return '';
    final reason = field.deprecationReason ?? 'No longer supported';
    final escaped = reason.escapeForStringLiteral().replaceAll('\r', '').replaceAll('\n', r'\n');
    return '@Deprecated("$escaped")\n';
  }

  @override
  String serializeEnumValueDeprecation(GLEnumValue value) {
    if (!value.isDeprecated) return '';
    final reason = value.deprecationReason ?? 'No longer supported';
    final escaped = reason.escapeForStringLiteral().replaceAll('\r', '').replaceAll('\n', r'\n');
    return '@Deprecated("$escaped")';
  }

  // ── Input ───────────────────────────────────────────────────────────────────

  @override
  String doSerializeInputDefinition(GLInputDefinition def) {
    final fields = def.getSerializableFields(grammar.mode);
    final params = fields.map((f) => _inputParam(f)).toList();

    final members = codec.membersOf(def, fields: fields);
    final instanceMethods = [...members.instance];
    final companionMethods = [...members.companion];

    instanceMethods.addAll(KotlinDataSerializer(this).inputMethods(def));
    instanceMethods.addAll(generateMappingMethods(def));

    if (!inputsAsDataClass) {
      instanceMethods.addAll(_generateEqualsHashCode(def.codeName, fields, def));
    }

    final body = <String>[
      if (instanceMethods.isNotEmpty) ...[...instanceMethods],
      if (companionMethods.isNotEmpty) ...[
        '',
        codeGenUtils.companionObject(companionMethods),
      ],
    ];

    if (inputsAsDataClass) {
      return codeGenUtils.dataClass(name: def.codeName, params: params, body: body.isEmpty ? null : body);
    }
    return codeGenUtils.openClass(name: def.codeName, params: params, body: body.isEmpty ? null : body);
  }

  @override
  String serializeDefaultLiteral(GLType type, Object? value, {bool needsConst = false}) {
    if (value == null) return 'null';
    if (value is int) {
      // A GraphQL Float default without a decimal point (e.g. `min: Float = 0`)
      // parses as a Dart int, but Kotlin's Double/Float types don't accept an
      // Int literal in a default-value position — emit a floating literal.
      final kotlinType = getTypeNameFromGQExternal(type.token) ?? resolveCodeName(type.token);
      if (kotlinType == 'Double' || kotlinType == 'Float') {
        return _serializeFloatingLiteral(value.toDouble(), kotlinType);
      }
      return '$value';
    }
    if (value is double) {
      final kotlinType = getTypeNameFromGQExternal(type.token) ?? resolveCodeName(type.token);
      return _serializeFloatingLiteral(value, kotlinType);
    }
    if (value is bool) return '$value';
    if (value is List) {
      final innerType = type.inlineType;
      final items = value.map((e) => serializeDefaultLiteral(innerType, e)).join(', ');
      return 'listOf($items)';
    }
    if (value is Map) {
      final inputDef = grammar.inputs[type.token];
      final args = value.entries.map((e) {
        final field = inputDef?.fields.firstWhere((f) => f.name.token == e.key);
        final fieldType = field?.type ?? type;
        final key = field?.codeName ?? e.key;
        return '$key = ${serializeDefaultLiteral(fieldType, e.value)}';
      }).join(', ');
      return '${resolveCodeName(type.token)}($args)';
    }
    if (value is String) {
      if (grammar.enums.containsKey(type.token)) {
        return '${resolveCodeName(type.token)}.${grammar.enumConstantName(type.token, value)}';
      }
      return stringLiteral(decodeGraphqlString(value));
    }
    return '"$value"';
  }

  // Dart's double.toString() can emit "NaN"/"Infinity"/"-Infinity", none of
  // which are valid Kotlin literals — those need the Double/Float companion
  // constants instead. A Kotlin Float literal also needs an explicit `f`
  // suffix, since a bare decimal literal defaults to Double.
  @override
  String stringLiteral(String decoded) =>
      '"${escapeStringBody(decoded, quote: '"', dollar: true, control: (unit) => '\\u${unit.toRadixString(16).padLeft(4, '0')}')}"';

  String _serializeFloatingLiteral(double value, String kotlinType) {
    final isFloat = kotlinType == 'Float';
    if (value.isNaN) return isFloat ? 'Float.NaN' : 'Double.NaN';
    if (value.isInfinite) {
      final sign = value.isNegative ? 'NEGATIVE' : 'POSITIVE';
      return isFloat ? 'Float.${sign}_INFINITY' : 'Double.${sign}_INFINITY';
    }
    return isFloat ? '${value}f' : '$value';
  }

  String _inputParam(GLField f) {
    final type = serializeType(f.type);
    final keyword = _keyword(inputsAsDataClass);
    final deprecation = serializeFieldDeprecation(f);
    if (f.initialValue != null) {
      return '${deprecation}$keyword ${f.codeName}: $type = ${serializeDefaultLiteral(f.type, f.initialValue)}';
    }
    if (f.type.nullable) {
      return '${deprecation}$keyword ${f.codeName}: $type = null';
    }
    return '${deprecation}$keyword ${f.codeName}: $type';
  }

  // ── Type definition ─────────────────────────────────────────────────────────

  @override
  String doSerializeTypeDefinition(GLTypeDefinition def) {
    if (def is GLInterfaceDefinition) {
      return serializeInterface(def,
          withToJson: emitsToJson(def),
          withFromJson: emitsFromJson(def),
          fieldsAsFunctions: def.fieldAsMethods);
    }
    return _serializeClass(def);
  }

  String _serializeClass(GLTypeDefinition def) {
    final fields = def.getSerializableFields(grammar.mode);

    final params = fields.map((f) {
      final type = serializeType(f.type);
      final keyword = _keyword(typesAsDataClass);
      final overrides = def.isOverride(f);
      final prefix = overrides ? 'override $keyword' : keyword;
      final deprecation = serializeFieldDeprecation(f);
      if (f.type.nullable) {
        return '${deprecation}$prefix ${f.codeName}: $type = null';
      }
      return '${deprecation}$prefix ${f.codeName}: $type';
    }).toList();

    final implementsNonInternalInterface = def.interfaces
        .any((i) => !i.hasDirective(glInternal));
    final members = codec.membersOf(def, toPrefix: implementsNonInternalInterface ? 'override ' : '', fields: fields);
    final instanceMethods = [...members.instance];
    final companionMethods = [...members.companion];

    if (!typesAsDataClass) {
      instanceMethods.addAll(_generateEqualsHashCode(def.codeName, fields, def));
    }
    instanceMethods.addAll(generateMappingMethods(def));

    final body = <String>[
      if (instanceMethods.isNotEmpty) ...[...instanceMethods],
      if (companionMethods.isNotEmpty) ...[
        '',
        codeGenUtils.companionObject(companionMethods),
      ],
    ];

    // Deduplicate by name to avoid "A supertype appears twice" compile errors.
    final ifaces = def.interfaceNames.map((e) => resolveCodeName(e.token)).toSet().toList();

    if (typesAsDataClass) {
      return codeGenUtils.dataClass(
          name: def.codeName, params: params, body: body.isEmpty ? null : body, interfaces: ifaces.isEmpty ? null : ifaces);
    }
    return codeGenUtils.openClass(
        name: def.codeName, params: params, body: body.isEmpty ? null : body, interfaces: ifaces.isEmpty ? null : ifaces);
  }

  List<String> _serverWire(GLErrorDefinition def, List<GLField> fields) {
    String list(List<String>? items) => items == null ? 'null' : 'listOf(${items.map((e) => '"$e"').join(', ')})';
    return [
      codec.errorToMethod(fields),
      'override fun wireField(): List<String> = ${list(def.field)}',
      'override fun wireRestField(): List<String>? = ${list(def.restField)}',
      'override fun wireValue(): String = "${def.value}"',
      'override fun wireStatus(): Int? = ${def.status ?? 'null'}',
      '',
    ];
  }

  String serializeErrorDefinition(GLErrorDefinition def) {
    final type = def.type;
    final name = type.codeName;
    final fields = type.getSerializableFields(grammar.mode);
    final server = grammar.mode == CodeGenerationMode.server;
    final params = [
      ...fields.map((f) => 'val ${f.codeName}: ${serializeType(f.type)}${f.type.nullable ? ' = null' : ''}'),
      'message: String = ""',
    ];
    final source = codeGenUtils.kotlinClass(
      name: name,
      params: params,
      interfaces: ['$kotlinDomainErrorBase(message)'],
      body: [
        if (server) ..._serverWire(def, fields),
        codeGenUtils.companionObject([codec.errorFromMethod(type, fields)]),
      ],
    );
    return serializeWithImport(type, '${serializeImport('$importPrefix.${server ? 'errors' : 'client'}.$kotlinDomainErrorBase')}\n\n$source');
  }

  String serializeInterface(GLInterfaceDefinition def,
      {bool skipJsonConversionMethods = false,
      bool withToJson = true,
      bool withFromJson = true,
      bool fieldsAsFunctions = false,
      bool suspendFunctions = false}) {
    final fields = def.getSerializableFields(grammar.mode);
    final fieldDecls = fields.map((f) {
      final type = serializeType(f.type);
      if (fieldsAsFunctions) {
        // Subscription methods return a cold `Flow<T>` and are never `suspend`.
        final isFlow = f.type.wrapper == 'Flow';
        final override = def.isOverride(f) ? 'override ' : '';
        final suspend = suspendFunctions && !isFlow ? 'suspend ' : '';
        final args = f.arguments
            .map((a) => '${a.codeName}: ${serializeType(a.type)}')
            .join(', ');
        return '$override${suspend}fun ${f.codeName}($args): $type';
      }
      final prefix = def.isOverride(f) ? 'override val' : 'val';
      return '$prefix ${f.codeName}: $type';
    }).toList();

    final json = skipJsonConversionMethods
        ? const GLConversionMembers()
        : codec.interfaceMembers(def, to: withToJson, from: withFromJson);
    final body = <String>[
      ...fieldDecls,
      ...json.instance,
      if (json.companion.isNotEmpty) ...[
        '',
        codeGenUtils.companionObject(json.companion),
      ],
    ];

    final superIfaces = def.interfaces.map((e) => resolveCodeName(e.tokenInfo.token)).toList();
    return codeGenUtils.kotlinInterface(
        name: def.codeName, body: body, superInterfaces: superIfaces.isEmpty ? null : superIfaces);
  }

  // ── equals / hashCode (open class only) ─────────────────────────────────────

  List<String> _generateEqualsHashCode(String token, List<GLField> fields, GLToken context) {
    if (fields.isEmpty) return [];
    context.addImport(KotlinImports.objects);

    final conditions = fields.map((f) => '${f.codeName} == other.${f.codeName}').join(' && ');
    final hashArgs = fields.map((f) => f.codeName).join(', ');

    final equalsMethod = codeGenUtils.method(
      returnType: 'Boolean',
      methodName: 'equals',
      arguments: ['other: Any?'],
      statements: [
        codeGenUtils.ifStatement(condition: 'other !is $token', ifBlockStatements: ['return false']),
        'return $conditions',
      ],
    );

    return [
      'override $equalsMethod',
      'override fun hashCode(): Int = Objects.hash($hashArgs)',
    ];
  }

  @override
  String getFileNameFor(GLToken token) => '${resolveCodeName(token.token)}.kt';

  @override
  String serializeImportToken(GLToken token) {
    String? subpkg;
    if (grammar.enums.containsKey(token.token)) {
      subpkg = 'enums';
    } else if (grammar.interfaces.containsKey(token.token) ||
        grammar.projectedInterfaces.containsKey(token.token)) {
      subpkg = 'interfaces';
    } else if (grammar.types.containsKey(token.token) ||
        grammar.projectedTypes.containsKey(token.token)) {
      subpkg = 'types';
    } else if (grammar.inputs.containsKey(token.token)) {
      subpkg = 'inputs';
    } else if (grammar.services.containsKey(token.token)) {
      subpkg = 'services';
    } else if (grammar.controllers.containsKey(token.token)) {
      subpkg = 'controllers';
    }
    if (subpkg == null) return '';
    return 'import $importPrefix.$subpkg.${resolveCodeName(token.token)}';
  }

  @override
  String serializeImport(String import) {
    return 'import $import';
  }

  @override
  String serializeGlClass(GLClassModel theClass, {bool withImports = true}) {
    if (!withImports || (theClass.importDepencies.isEmpty && theClass.imports.isEmpty)) {
      return super.serializeGlClass(theClass, withImports: withImports);
    }
    final tokenImports = theClass.importDepencies
        .map(serializeImportToken)
        .where((l) => l.trim().isNotEmpty)
        .toList();
    final simpleImports = theClass.imports.map(serializeImport).where((l) => l.isNotEmpty).toList();
    final merged = GLClassModel(
      imports: {...tokenImports, ...simpleImports}.toList(),
      body: theClass.body,
    );
    return super.serializeGlClass(merged, withImports: withImports);
  }
}
