import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/serializers/typescript/typescript_data_serializer.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_geo_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:graphlink/src/model/scalar_codec.dart';
import 'package:graphlink/src/graphql_string_literal.dart';
import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/model/gl_class_model.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_defaults_extension.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_error.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_interface_definition.dart';
import 'package:graphlink/src/model/gl_rest_discriminator.dart';
import 'package:graphlink/src/model/gl_token.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/serializers/gl_mapping_serializer.dart';
import 'package:graphlink/src/serializers/gl_serializer.dart';
import 'package:graphlink/src/serializers/typescript/typescript_mapping_serializer.dart';
import 'package:graphlink/src/serializers/json_expressions.dart';
import 'package:graphlink/src/typescript_code_gen_utils.dart';
import 'package:graphlink/src/utils.dart';

const tsDomainErrorBase = 'GraphLinkDomainError';
const tsDomainErrorModule = 'graph-link-domain-error.js';

const typeScriptDefaultTypes = {
  'ID': 'string',
  'String': 'string',
  'Int': 'number',
  'Float': 'number',
  'Boolean': 'boolean',
  'gqlMapStrObj': 'Record<string, unknown>',
  'dynamicValue': 'unknown',
  'void': 'void',
};

class TypeScriptSerializer extends GLSerializer with JsonExpressions {
  final codeGenUtils = TypeScriptCodeGenUtils();
  final bool immutableTypeFields;
  final bool optionalNullableInputFields;

  @override
  Map<String, String> get defaultTypeMap => typeScriptDefaultTypes;

  TypeScriptSerializer(
    super.grammar, {
    this.immutableTypeFields = true,
    this.optionalNullableInputFields = true,
    super.typeMapOverrides = const {},
    required super.importPrefix,
  });

  @override
  GLMappingSerializer get mapping => TypeScriptMappingSerializer(this);

  String? wireTypeNameOf(GLTypeDefinition def) =>
      def.interfaces.isNotEmpty && !def.isSyntheticImplementation ? (def.jsonTypeName ?? def.token) : null;

  @override
  String stringLiteral(String decoded) =>
      '"${escapeStringBody(decoded, quote: '"', control: (unit) => '\\x${unit.toRadixString(16).padLeft(2, '0')}')}"';

  @override
  String serializeDefaultLiteral(GLType type, Object? value, {bool needsConst = false}) {
    if (value == null) return 'null';
    if (value is int) return '$value';
    if (value is double) return '$value';
    if (value is bool) return '$value';
    if (value is List) {
      final innerType = type.inlineType;
      final items = value.map((e) => serializeDefaultLiteral(innerType, e)).join(', ');
      return '[$items]';
    }
    if (value is Map) {
      final inputDef = grammar.inputs[type.token];
      final entries = grammar.completeInputDefault(type.token, value).entries.map((e) {
        final field = inputDef?.fields.firstWhere((f) => f.name.token == e.key);
        final fieldType = field?.type ?? type;
        final key = field?.codeName ?? e.key;
        return '$key: ${serializeDefaultLiteral(fieldType, e.value)}';
      }).join(', ');
      return '{ $entries }';
    }
    if (value is String) {
      if (grammar.enums.containsKey(type.token)) {
        return '${resolveCodeName(type.token)}.${grammar.enumConstantName(type.token, value)}';
      }
      return stringLiteral(decodeGraphqlString(value));
    }
    return '"$value"';
  }

  // ── Enums ──────────────────────────────────────────────────────────────────

  @override
  String doSerializeEnumDefinition(GLEnumDefinition def) {
    final entries = <String>[];
    for (final value in def.values) {
      final deprecation = serializeEnumValueDeprecation(value);
      final codeName = serialzeEnumValue(value);
      if (codeName.isEmpty) continue;
      final wireName = value.value.token;
      if (deprecation.isNotEmpty) {
        entries.add('$deprecation\n$codeName = \'$wireName\',');
      } else {
        entries.add('$codeName = \'$wireName\',');
      }
    }
    final unknown = def.unknownValue;
    if (unknown != null) {
      entries.add('${unknown.codeName} = \'${unknown.value.token}\',');
    }
    final buf = StringBuffer();
    buf.write('export enum ${def.codeName} ');
    buf.write(codeGenUtils.block(entries));
    buf.writeln();
    buf.write(codeGenUtils.createNamespace(
      namespaceName: def.codeName,
      statements: [
        _generateEnumToJson(def),
        _generateEnumFromJson(def),
        if (grammar.hasStoreForm(def)) ..._enumStoreFunctions(def),
      ],
    ));
    return buf.toString();
  }

  @override
  String doSerializeEnumValue(GLEnumValue value) {
    if (shouldSkipSerialization(directives: value.getDirectives(), mode: mode)) {
      return '';
    }
    return value.codeName;
  }

  @override
  String serializeFieldDeprecation(GLField field) {
    if (!field.isDeprecated) return '';
    final reason = field.deprecationReason ?? 'No longer supported';
    final safeReason = reason.replaceAll('*/', '*\\/').replaceAll(RegExp(r'[\r\n]+'), ' ');
    return "/** @deprecated $safeReason */\n";
  }

  @override
  String serializeEnumValueDeprecation(GLEnumValue value) {
    if (!value.isDeprecated) return '';
    final reason = value.deprecationReason ?? 'No longer supported';
    final safeReason = reason.replaceAll('*/', '*\\/').replaceAll(RegExp(r'[\r\n]+'), ' ');
    return "/** @deprecated $safeReason */";
  }

  // ── Type serialization ─────────────────────────────────────────────────────

  /// Converts a [GLType] to its TypeScript representation.
  ///
  /// Nullability rules:
  ///   `String!`      → `string`
  ///   `String`       → `string | null`
  ///   `[String!]!`   → `string[]`
  ///   `[String!]`    → `string[] | null`
  ///   `[String]!`    → `(string | null)[]`
  ///   `[String]`     → `(string | null)[] | null`
  @override
  String serializeType(GLType def) {

    if (def is GLVoidType) {
      return 'void';
    }
    String expr;
    if (def is GLMapType) {
      expr = 'Map<${serializeType(def.keyType)}, ${serializeType(def.valueType)}>';
    } else if (def is GLListType) {
      final elementTs = serializeType(def.inlineType);
      // Wrap element in parens when it already contains `|` (i.e. it is nullable)
      expr = def.inlineType.nullable ? '($elementTs)[]' : '$elementTs[]';
    } else {
      final token = def.token;
      expr = getTypeNameFromGQExternal(token) ?? resolveCodeName(token);
    }

    final wrapper = def.wrapper;
    if (wrapper != null) {
      expr = '$wrapper<$expr>';
    }

    return def.nullable ? '$expr | null' : expr;
  }

  // ── Fields ─────────────────────────────────────────────────────────────────

  /// Serializes a single field.
  ///
  /// [immutable] == true  → type context:  `readonly name: Type;`
  /// [immutable] == false → input context: `name?: Type | null;` (when nullable
  ///                        and [optionalNullableInputFields] is true)
  @override
  String doSerializeField(GLField def, bool immutable, bool isTypeField,
      {bool isOverride = false}) {
    final type = def.type;
    final name = def.codeName;
    final union = grammar.unionTypeOf(def);
    final tsType = union == null ? serializeType(type) : '${serializeType(GLType.makeNonNull(type))} | ${serializeType(union)}';

    if (!immutable && (def.type.nullable) && optionalNullableInputFields) {
      return '$name?: $tsType;';
    }

    final prefix = (immutable && immutableTypeFields) ? 'readonly ' : '';
    return '$prefix$name: $tsType;';
  }

  // ── Inputs ─────────────────────────────────────────────────────────────────

  @override
  String doSerializeInputDefinition(GLInputDefinition def) {
    final fields = def.getSerializableFields(grammar.mode);
    final buffer = StringBuffer();
    buffer.write(codeGenUtils.createInterface(
      interfaceName: def.codeName,
      fields: fields.map((f) => serializeField(f, false, false)).toList(),
    ));
    final defaultFields = fields.where((f) => f.initialValue != null).toList();
    if (defaultFields.isNotEmpty) {
      final entries = defaultFields
          .map((f) => '  ${f.codeName}: ${serializeDefaultLiteral(f.type, f.initialValue)}')
          .join(',\n');
      buffer.writeln('\nexport const default${def.codeName}: Partial<${def.codeName}> = {\n$entries,\n};');
    }
    buffer.writeln();
    buffer.write(codeGenUtils.createNamespace(
      namespaceName: def.codeName,
      statements: [
        if (emitsToJson(def)) _generateTypeToJson(def.codeName, fields, omitNulls: def.isOneOf),
        if (emitsFromJson(def)) _generateTypeFromJson(def.codeName, fields, def),
        ...TypeScriptDataSerializer(this).inputMethods(def),
        ...generateMappingMethods(def),
      ],
    ));
    return buffer.toString();
  }

  // ── Types ──────────────────────────────────────────────────────────────────

  @override
  String doSerializeTypeDefinition(GLTypeDefinition def) {
    if (def is GLInterfaceDefinition) {
      if (def.fieldAsMethods) {
        return _serializeInterfaceWithMethods(def);
      }
      return _serializeInterfaceAsUnion(def);
    }
    return _serializeType(def);
  }

  String serializeErrorDefinition(GLErrorDefinition def) {
    final type = def.type;
    final name = type.codeName;
    final fields = type.getSerializableFields(grammar.mode);
    final initMembers = [
      ...fields.map((f) => '${f.codeName}${f.type.nullable ? '?' : ''}: ${serializeType(f.type)}'),
      'message?: string',
    ];
    final assignments = fields.map((f) => 'this.${f.codeName} = init.${f.codeName}${f.type.nullable ? ' ?? null' : ''};');
    final entries = [
      'message',
      ...fields.map((f) => _fieldFromJsonExpr(f, name, type)),
    ];
    final server = grammar.mode == CodeGenerationMode.server;
    final restField = def.restField;
    final source = codeGenUtils.createClass(
      className: name,
      extendsName: tsDomainErrorBase,
      statements: [
        ...fields.map((f) => serializeField(f, true, true)),
        if (server) ...[
          'static readonly wire = { field: [${def.field.map((f) => f.quote()).join(', ')}], '
              'restField: ${restField == null ? 'null' : '[${restField.map((f) => f.quote()).join(', ')}]'}, '
              'value: ${def.value.quote()}, status: ${def.status ?? 'null'} };',
          codeGenUtils.createMethod(
            methodName: 'toJson',
            returnType: 'Record<string, unknown>',
            statements: ['return ${codeGenUtils.block(fields.map((f) => '"${f.name.token}": ${toJsonExpr(f.type, 'this.${f.codeName}')},').toList())};'],
          ),
        ],
        codeGenUtils.createMethod(
          methodName: 'constructor',
          arguments: ['init: { ${initMembers.join('; ')} }'],
          statements: ['super(init.message);', 'Object.setPrototypeOf(this, $name.prototype);', ...assignments],
        ),
        codeGenUtils.createMethod(
          methodName: 'static fromJson',
          arguments: ['json: Record<string, unknown>', "message: string = ''"],
          returnType: name,
          statements: ['return new $name(${codeGenUtils.block(entries.map((e) => '$e,').toList())});'],
        ),
      ],
    );
    return serializeWithImport(
      type,
      [
        "import { $tsDomainErrorBase } from '${grammar.mode == CodeGenerationMode.server ? '.' : '../client'}/$tsDomainErrorModule';",
        '',
        source,
      ].join('\n'),
    );
  }

  /// A developer-implemented interface (e.g. `GraphLinkInterceptor`) whose fields are
  /// method contracts, not data properties — `export interface Foo { bar(x: T): R; }`.
  String _serializeInterfaceWithMethods(GLInterfaceDefinition def) {
    final fields = def.getSerializableFields(grammar.mode);
    final interfaceNames = def.interfaceNames.map((e) => resolveCodeName(e.token)).toList();
    return codeGenUtils.createInterface(
      interfaceName: def.codeName,
      extendsNames: interfaceNames.isEmpty ? null : interfaceNames,
      fields: fields.map((f) => "${_serializeMethodSignature(f)};").toList(),
    );
  }

  String _serializeMethodSignature(GLField field) {
    final args = field.arguments.map((a) => "${a.codeName}: ${serializeType(a.type)}").join(', ');
    return "${field.codeName}($args): ${serializeType(field.type)}";
  }

  /// GraphQL `interface` / `union` → `export type Animal = Dog | Cat;`
  String _serializeInterfaceAsUnion(GLInterfaceDefinition def) {
    if (def.getSerializableImplementations(mode).isEmpty) return '';
    final members = def.getSerializableImplementations(mode).map((t) => t.codeName).join(' | ');
    final buf = StringBuffer();
    buf.write(codeGenUtils.createTypeAlias(name: def.codeName, value: members));
    buf.writeln();
    if (!emitsToJson(def) && !emitsFromJson(def)) return buf.toString();
    buf.write(codeGenUtils.createNamespace(
      namespaceName: def.codeName,
      statements: [
        if (emitsToJson(def))
          def.syntheticImplementation != null ? _serializeSyntheticUnionToJson(def) : _serializeUnionToJson(def),
        if (emitsFromJson(def))
          def.syntheticImplementation != null ? serializeSyntheticInterfaceFromJson(def) : _serializeUnionFromJson(def),
      ],
    ));
    return buf.toString();
  }

  /// GraphQL `type` → `export interface Foo { readonly field: Type; }`
  String _serializeType(GLTypeDefinition def) {
    final fields = def.getSerializableFields(grammar.mode);
    final wireTypeName = wireTypeNameOf(def);
    final mappingMethods = generateMappingMethods(def);
    final buf = StringBuffer();
    buf.write(codeGenUtils.createInterface(
      interfaceName: def.codeName,
      fields: [
        if (wireTypeName != null) "readonly __typename: '$wireTypeName';",
        ...fields.map((f) => serializeField(f, true, true)),
      ],
    ));
    buf.writeln();
    if (emitsToJson(def) || emitsFromJson(def) || mappingMethods.isNotEmpty || grammar.isStoreType(def) || grammar.isGeoType(def)) {
      buf.write(codeGenUtils.createNamespace(
        namespaceName: def.codeName,
        statements: [
          if (emitsToJson(def)) _generateTypeToJson(def.codeName, fields, wireTypeName: wireTypeName),
          if (emitsFromJson(def))
            _generateTypeFromJson(def.codeName, fields, def, wireTypeName: wireTypeName, requiredChecksFor: def.token),
          if (grammar.isGeoType(def)) ..._geoJsonStoreMethods(def),
          if (!grammar.isGeoType(def) && grammar.isStoreType(def)) ..._storeMethods(def, fields),
          ...mappingMethods,
        ],
      ));
    }
    return buf.toString();
  }

  List<String> _storeMethods(GLTypeDefinition def, List<GLField> fields) {
    if (grammar.storeTagsOf(def).isNotEmpty || grammar.hasColumns(def)) def.addImport("import { GLStore } from '../client/graph-link-store.js';");
    final methods = inStoreForm(() => [
          _generateTypeToJson(def.codeName, fields.where((f) => !grammar.isResolved(f)).toList()),
          _generateTypeFromJson(def.codeName, fields, def,
              wireTypeName: wireTypeNameOf(def), requiredChecksFor: def.token),
        ]);
    if (methods.any((m) => m.contains('GLDbException'))) def.addImport("import { GLDbException } from '../client/graph-link-store.js';");
    return methods;
  }

  List<String> _geoJsonStoreMethods(GLTypeDefinition def) {
    if (grammar.storeTagsOf(def).isNotEmpty) def.addImport("import { GLStore } from '../client/graph-link-store.js';");
    final coordinates = def.fields.single;
    final typeName = grammar.geoJsonTypeName(grammar.geoKindOfType(def)!);
    final methods = inStoreForm(() => [
          _geoJsonToStore(def.codeName, coordinates, typeName),
          _generateTypeFromJson(def.codeName, [coordinates], def, requiredChecksFor: def.token),
        ]);
    if (methods.any((m) => m.contains('GLDbException'))) def.addImport("import { GLDbException } from '../client/graph-link-store.js';");
    return methods;
  }

  String _geoJsonToStore(String typeName, GLField coordinates, String geoType) {
    final entries = [
      '"type": "$geoType"',
      _fieldToJsonExpr(coordinates),
    ].map((e) => '$e,').toList();
    final func = codeGenUtils.createMethod(
      methodName: 'toStore',
      arguments: ['obj: $typeName'],
      returnType: 'Record<string, unknown>',
      statements: ['return ${codeGenUtils.block(entries)};'],
    );
    return 'export function $func';
  }

  /// Overridden to add interface implementations as import deps for union types,
  /// filtering out server projection interfaces (the base always includes them).
  @override
  String serializeImports(GLToken token) {
    if (token is GLInterfaceDefinition && token.getSerializableImplementations(mode).isNotEmpty) {
      var deps = {...token.getImportDependecies(grammar).where((d) => d != token), ...token.getSerializableImplementations(mode)};
      final buffer = StringBuffer();
      for (final dep in deps) {
        final import = serializeImportToken(dep);
        if (import.isNotEmpty) buffer.writeln(import);
      }
      for (final i in token.getImports(grammar)) {
        final import = serializeImport(i);
        if (import.isNotEmpty) buffer.writeln(import);
      }
      return buffer.toString();
    }
    return super.serializeImports(token);
  }

  // ── File naming & imports ──────────────────────────────────────────────────

  @override
  String getFileNameFor(GLToken token) =>
      "${resolveCodeName(token.token).toKebabCase()}.ts";

  @override
  String serializeImportToken(GLToken token) {
    String? subDir;
    if (token is GLEnumDefinition) {
      subDir = "enums";
    } else if (token is GLInterfaceDefinition) {
      subDir = "interfaces";
    } else if (token is GLTypeDefinition) {
      subDir = "types";
    } else if (token is GLInputDefinition) {
      subDir = "inputs";
    }
    if (subDir == null) return "";
    final file = getFileNameFor(token).replaceAll('.ts', '.js');
    return "import { ${resolveCodeName(token.token)} } from '../$subDir/$file';";
  }

  @override
  String serializeImport(String import) {
    return import.startsWith('import ') ? import : "import '$import';";
  }

  // ── GLClassModel serialization ─────────────────────────────────────────────

  @override
  String serializeGlClass(GLClassModel theClass,
      {bool withImports = true}) {
    if (!withImports || theClass.importDepencies.isEmpty && theClass.imports.isEmpty) {
      return super.serializeGlClass(theClass,
          withImports: withImports);
    }
    final tokenImports = theClass.importDepencies
        .map((dep) => serializeImportToken(dep))
        .where((l) => l.trim().isNotEmpty)
        .toList();
    final simpleImports =
        theClass.imports.map((imp) => serializeImport(imp)).toList();
    final merged = GLClassModel(
      imports: {...tokenImports, ...simpleImports}.toList(),
      body: theClass.body,
    );
    return super.serializeGlClass(merged,
        withImports: withImports);
  }

  // ── JSON serialization helpers ─────────────────────────────────────────────

  List<String> _enumStoreFunctions(GLEnumDefinition def) {
    final unknown = def.unknownValue;
    if (unknown != null) def.addImport("import { GLDbException } from '../client/graph-link-store.js';");
    final toStore = codeGenUtils.createMethod(
      methodName: 'toStore',
      arguments: ['value: ${def.codeName}'],
      returnType: 'string',
      statements: ['return toJson(value);'],
    );
    final fromStore = codeGenUtils.createMethod(
      methodName: 'fromStore',
      arguments: ['value: string'],
      returnType: def.codeName,
      statements: [
        codeGenUtils.constDecl('result', 'fromJson(value)'),
        if (unknown != null)
          codeGenUtils.ifStatement(
            condition: 'result === ${def.codeName}.${unknown.codeName}',
            ifBlockStatements: ['throw GLDbException.decode(`Unknown ${def.codeName} value in the stored document: \${value}`);'],
          ),
        'return result;',
      ],
    );
    return ['export function $toStore', 'export function $fromStore'];
  }

  String _generateEnumToJson(GLEnumDefinition def) {
    final unknown = def.unknownValue;
    final func = codeGenUtils.createMethod(
      methodName: 'toJson',
      arguments: ['value: ${def.codeName}'],
      returnType: 'string',
      statements: [
        if (unknown != null)
          codeGenUtils.ifStatement(
            condition: 'value === ${def.codeName}.${unknown.codeName}',
            ifBlockStatements: ['throw new GLDbException(`${def.codeName}.${unknown.codeName} cannot be serialized`);'],
          ),
        'return value;',
      ],
    );
    return 'export function $func';
  }

  String _generateEnumFromJson(GLEnumDefinition def) {
    final unknown = def.unknownValue;
    final visibleValues = def.values.where((val) => serialzeEnumValue(val).isNotEmpty).toList();
    final cases = visibleValues.map((val) => TypeScriptCaseStatement(
      caseValue: '"${val.value.token}"',
      statement: 'return ${def.codeName}.${val.codeName};',
    )).toList();
    final switchStmt = codeGenUtils.switchStatement(
      expression: 'value',
      cases: cases,
      defaultStatements: [
        unknown != null
            ? 'return ${def.codeName}.${unknown.codeName};'
            : 'throw new Error(`Invalid ${def.codeName}: \${value}`);',
      ],
    );
    final func = codeGenUtils.createMethod(
      methodName: 'fromJson',
      arguments: ['value: string'],
      returnType: def.codeName,
      statements: [switchStmt],
    );
    return 'export function $func';
  }

  String _generateTypeToJson(String typeName, List<GLField> fields, {String? wireTypeName, bool omitNulls = false}) {
    final entries = [
      if (wireTypeName != null) '"__typename": "$wireTypeName"',
      ...fields.map(_fieldToJsonExpr),
    ].map((e) => '$e,').toList();
    final func = codeGenUtils.createMethod(
      methodName: storing ? 'toStore' : 'toJson',
      arguments: ['obj: $typeName'],
      returnType: 'Record<string, unknown>',
      statements: [
        omitNulls
            ? 'return Object.fromEntries(Object.entries(${codeGenUtils.block(entries)}).filter(([, v]) => v != null));'
            : 'return ${flattenColumns(codeGenUtils.block(entries), fields)};'
      ],
    );
    return 'export function $func';
  }

  List<String> _requiredFieldChecks(List<GLField> fields, String? token) {
    if (token == null) {
      return const [];
    }
    return [
      for (final field in fields)
        if (!field.type.nullable && field.initialValue == null && !storesColumns(field))
          codeGenUtils.ifStatement(
            condition: 'json["${wireKeyOf(field)}"] == null',
            ifBlockStatements: [
              storing
                  ? "throw GLDbException.decode('$token.${field.name.token} is missing or null in the stored document');"
                  : "throw new Error('$token.${field.name.token} is missing or null in the response');"
            ],
          ),
    ];
  }

  String _generateTypeFromJson(String typeName, List<GLField> fields, GLImportSink context,
      {String? wireTypeName, String? requiredChecksFor}) {
    final entries = [
      if (wireTypeName != null) "__typename: '$wireTypeName'",
      ...fields.map((f) => _fieldFromJsonExpr(f, typeName, context)),
    ].map((e) => '$e,').toList();
    final func = codeGenUtils.createMethod(
      methodName: storing ? 'fromStore' : 'fromJson',
      arguments: ['json: Record<string, unknown>'],
      returnType: typeName,
      statements: [
        ..._requiredFieldChecks(fields, requiredChecksFor),
        'return ${codeGenUtils.block(entries)};',
      ],
    );
    return 'export function $func';
  }

  String _serializeSyntheticUnionToJson(GLInterfaceDefinition def) {
    final func = codeGenUtils.createMethod(
      methodName: 'toJson',
      arguments: ['obj: ${def.codeName}'],
      returnType: 'Record<string, unknown>',
      statements: ['return ${def.syntheticImplementation!.codeName}.toJson(obj);'],
    );
    return 'export function $func';
  }

  @override
  String serializeSyntheticInterfaceFromJson(GLInterfaceDefinition interface) {
    final func = codeGenUtils.createMethod(
      methodName: 'fromJson',
      arguments: ['json: Record<string, unknown>'],
      returnType: interface.codeName,
      statements: ['return ${interface.syntheticImplementation!.codeName}.fromJson(json);'],
    );
    return 'export function $func';
  }

  String _serializeUnionToJson(GLInterfaceDefinition def) {
    final impls = def.getSerializableImplementations(mode).toList();
    final cases = impls.map((t) => TypeScriptCaseStatement(
      caseValue: '"${t.jsonTypeName ?? t.token}"',
      statement: 'return ${t.codeName}.toJson(obj as ${t.codeName});',
    )).toList();
    final switchStmt = codeGenUtils.switchStatement(
      expression: 'obj.__typename',
      cases: cases,
      defaultStatements: ['throw new Error(`Unknown ${def.codeName}: \${(obj as any).__typename}`);'],
    );
    final func = codeGenUtils.createMethod(
      methodName: 'toJson',
      arguments: ['obj: ${def.codeName}'],
      returnType: 'Record<string, unknown>',
      statements: [switchStmt],
    );
    return 'export function $func';
  }

  List<String> _discriminatedFromJsonBody(
    GLInterfaceDefinition def,
    List<GLTypeDefinition> impls,
    GLRestDiscriminator discriminator,
  ) {
    String typeName(GLTypeDefinition t) => t.derivedFromType?.tokenInfo.token ?? t.token;
    final byTypename = codeGenUtils.switchStatement(
      expression: 'typename',
      cases: [
        for (final t in impls)
          TypeScriptCaseStatement(caseValue: '"${typeName(t)}"', statement: 'return ${t.codeName}.fromJson(json);'),
      ],
    );
    final byValue = codeGenUtils.switchStatement(
      expression: 'discriminator',
      cases: [
        for (final t in impls)
          TypeScriptCaseStatement(
              caseValue: '"${discriminator.valueByType[typeName(t)] ?? typeName(t)}"',
              statement: 'return ${t.codeName}.fromJson(json);'),
      ],
      defaultStatements: [
        'throw new Error(`Cannot decode ${def.token}: unknown or missing "${discriminator.field}" value (\${discriminator})`);',
      ],
    );
    return [
      'const typename = json["__typename"];',
      byTypename,
      'const discriminator = json["${discriminator.field}"];',
      byValue,
    ];
  }

  String _serializeUnionFromJson(GLInterfaceDefinition def) {
    final impls = def.getSerializableImplementations(mode).toList();
    final discriminator = grammar.restDiscriminators[def.token];
    if (discriminator != null) {
      return 'export function ${codeGenUtils.createMethod(
        methodName: 'fromJson',
        arguments: ['json: Record<string, unknown>'],
        returnType: def.codeName,
        statements: _discriminatedFromJsonBody(def, impls, discriminator),
      )}';
    }
    final cases = impls.map((t) => TypeScriptCaseStatement(
      caseValue: '"${t.jsonTypeName ?? t.token}"',
      statement: 'return ${t.codeName}.fromJson(json);',
    )).toList();
    final switchStmt = codeGenUtils.switchStatement(
      expression: 'json["__typename"] as string',
      cases: cases,
      defaultStatements: ['throw new Error(`Unknown ${def.codeName}: \${json["__typename"]}`);'],
    );
    final func = codeGenUtils.createMethod(
      methodName: 'fromJson',
      arguments: ['json: Record<string, unknown>'],
      returnType: def.codeName,
      statements: [switchStmt],
    );
    return 'export function $func';
  }

  String _fieldToJsonExpr(GLField field) =>
      forField(field, () => '"${wireKeyOf(field)}": ${toJsonExpr(field.type, 'obj.${field.codeName}')}');

  String _fieldFromJsonExpr(GLField field, String typeName, GLImportSink context) {
    _checkSink = context;
    final expr = forField(field, () => checkedFromJsonExpr(
        field.type, storedValueOf(field, 'json', (key) => 'json["$key"]'), '$typeName.${field.name.token}'));
    _checkSink = null;
    return '${field.codeName}: $expr';
  }

  String checkedFromJsonExpr(GLType type, String json, String path) {
    _checkPath = path;
    try {
      return fromJsonExpr(type, json);
    } finally {
      _checkPath = null;
    }
  }

  // A nullable list falls back to `value` itself (not a hardcoded `null`) so an omitted
  // (undefined) field stays omitted, triggering the server-side default, while an explicit
  // null is preserved and overrides it.
  @override
  String listToJson(GLType list, String value, String element, String body, GLImportSink? context) {
    final mapped = '$value.map(($element) => $body)';
    return list.nullable ? '$value != null ? $mapped : $value' : mapped;
  }

  @override
  String listFromJson(GLType list, String json, String element, String body, GLImportSink? context) {
    final source = storing && _checksResponse ? _checked('expectArray', json) : '($json as unknown[])';
    final mapped = '$source.map(($element) => $body)';
    return list.nullable ? '$json != null ? $mapped : null' : mapped;
  }

  @override
  String modelToJson(GLType type, String value) {
    if (carriesSourceFor(type)) return 'attachSource(${resolveCodeName(type.token)}.toJson, $value)';
    final call = '${resolveCodeName(type.token)}.${storing ? 'toStore' : 'toJson'}($value)';
    return type.nullable ? '$value != null ? $call : $value' : call;
  }

  @override
  String enumFromJson(GLType type, String json) {
    // `fromJson` of an enum maps anything it does not know to the fallback, a missing value included.
    final value = _checksResponse ? _checked('expectString', json) : '$json as string';
    final call = '${resolveCodeName(type.token)}.${storing ? 'fromStore' : 'fromJson'}($value)';
    return type.nullable ? '$json != null ? $call : null' : call;
  }

  @override
  String modelFromJson(GLType type, String json) {
    final document = storing && _checksResponse ? _checked('expectObject', json) : '$json as Record<string, unknown>';
    final call = '${resolveCodeName(type.token)}.${storing ? 'fromStore' : 'fromJson'}($document)';
    return type.nullable ? '$json != null ? $call : null' : call;
  }

  String? _checkPath;
  GLImportSink? _checkSink;

  @override
  String plainFromJson(GLType type, String json, {GLImportSink? context}) {
    final check = _scalarCheck(type);
    if (check == null || !_checksResponse) return '$json as ${serializeType(type)}';
    final call = _checked(check, json);
    return type.nullable ? '$json != null ? $call : null' : call;
  }

  @override
  String readTagged(GLStoreTag tag, String json) =>
      _checkPath == null ? super.readTagged(tag, json) : 'GLStore.${tag.read}($json, "$_checkPath")';

  bool get _checksResponse => _checkPath != null && grammar.mode == CodeGenerationMode.client;

  String _checked(String check, String json) {
    _checkSink?.addImport("import * as GraphLinkJson from '../client/graph-link-json.js';");
    return 'GraphLinkJson.$check($json, "$_checkPath")';
  }

  String? _scalarCheck(GLType type) {
    switch (serializeType(type).replaceAll(' | null', '')) {
      case 'string':
        return 'expectString';
      case 'boolean':
        return 'expectBoolean';
      case 'number':
        if (type.token == 'Int' || (storing && type.token == 'Long')) return 'expectInteger';
        // A server may send a Long beyond 2^53, which JSON.parse has already rounded: only fractions are rejected.
        return type.token == 'Long' ? 'expectWholeNumber' : 'expectNumber';
    }
    return null;
  }

  static const _jsonTypeChecks = {
    'String': 'expectString',
    'Int': 'expectInteger',
    'Double': 'expectNumber',
    'Bool': 'expectBoolean',
    'Map': 'expectObject',
    'List': 'expectArray',
  };

  @override
  String scalarFromJson(GLScalarCodec codec, String json, {required bool nullable, GLImportSink? context}) {
    final check = _jsonTypeChecks[codec.jsonType];
    var source = json;
    if (check != null && codec.canDecode && _checksResponse) source = _checked(check, json);
    final decoded = codec.decode(source);
    return nullable ? '$json != null ? $decoded : null' : decoded;
  }

  @override
  String scalarToJson(GLScalarCodec codec, String value, {required bool nullable}) =>
      nullable ? '$value != null ? ${codec.encode(value)} : $value' : codec.encode(value);
}
