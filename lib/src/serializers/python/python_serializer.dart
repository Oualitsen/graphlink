import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/serializers/python/python_data_serializer.dart';
import 'package:graphlink/src/serializers/gl_mapping_serializer.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:graphlink/src/graphql_string_literal.dart';
import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/model/gl_class_model.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_error.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_interface_definition.dart';
import 'package:graphlink/src/model/gl_token.dart';
import 'package:graphlink/src/model/gl_token_with_fields.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/reserved_words.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_scalar_codec_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_validation_extension.dart';
import 'package:graphlink/src/python_code_gen_utils.dart';
import 'package:graphlink/src/serializers/gl_serializer.dart';
import 'package:graphlink/src/serializers/python/python_json_codec.dart';
import 'package:graphlink/src/serializers/python/python_mapping_serializer.dart';

const pythonModelBaseName = 'GraphLinkModel';
const pythonDomainErrorBase = 'GraphLinkDomainError';
const pythonDomainErrorModule = 'graph_link_domain_error';

class PythonSerializer extends GLSerializer {
  @override
  late final PythonJsonCodec codec = PythonJsonCodec(this);

  @override
  late final GLMappingSerializer mapping = PythonMappingSerializer(this);

  final codeGenUtils = PythonCodeGenUtils();

  final bool immutableTypeFields;

  final String runtimeDir;

  @override
  Map<String, String> get defaultTypeMap => const {
        'ID': 'str',
        'String': 'str',
        'Float': 'float',
        'Int': 'int',
        'Boolean': 'bool',
        'Null': 'None',
        'Long': 'int',
        'gqlMapStrObj': 'Dict[str, Any]',
        'dynamicValue': 'Any',
        'void': 'None',
      };

  PythonSerializer(
    super.grammar, {
    this.immutableTypeFields = true,
    this.runtimeDir = 'client',
    super.typeMapOverrides = const {},
    super.importPrefix = '',
  });

  // ── Types ──────────────────────────────────────────────────────────────────

  @override
  String serializeType(GLType def) {
    if (def is GLVoidType) return 'None';
    String type;
    if (def is GLMapType) {
      type = 'Dict[${serializeType(def.keyType)}, ${serializeType(def.valueType)}]';
    } else if (def is GLListType) {
      type = 'List[${serializeType(def.inlineType)}]';
    } else {
      final token = def.token;
      type = getTypeNameFromGQExternal(token) ?? resolveCodeName(token);
    }
    return def.nullable ? 'Optional[$type]' : type;
  }

  /// Left to right, [other] first: pydantic would otherwise read a dict as a tolerant enum or an open scalar.
  String _unionType(GLType value, GLType other) {
    final members = 'Union[${serializeType(GLType.makeNonNull(other))}, ${serializeType(GLType.makeNonNull(value))}]';
    return 'Optional[Annotated[$members, Field(union_mode="left_to_right")]]';
  }

  String pythonStringLiteral(String value) =>
      '"${escapeStringBody(value, quote: '"', control: (unit) => '\\x${unit.toRadixString(16).padLeft(2, '0')}')}"';

  @override
  String serializeFieldDeprecation(GLField field) => '';

  @override
  String serializeEnumValueDeprecation(GLEnumValue value) {
    if (!value.isDeprecated) return '';
    final reason = (value.deprecationReason ?? 'No longer supported').replaceAll(RegExp(r'[\r\n]+'), ' ');
    return '# Deprecated: $reason';
  }

  // ── Enums ──────────────────────────────────────────────────────────────────

  @override
  String doSerializeEnumDefinition(GLEnumDefinition def) {
    return codeGenUtils.createClass(
      className: def.codeName,
      baseClassNames: ['str', 'Enum'],
      statements: [
        ...def.allValues.map(doSerializeEnumValue),
        ...codec.enumMethods(def),
      ],
    );
  }

  @override
  String doSerializeEnumValue(GLEnumValue value) {
    final deprecation = serializeEnumValueDeprecation(value);
    final line = '${value.codeName} = ${pythonStringLiteral(value.value.token)}';
    return deprecation.isEmpty ? line : '$deprecation\n$line';
  }

  // ── Fields ─────────────────────────────────────────────────────────────────

  @override
  String doSerializeField(GLField def, bool immutable, bool isTypeField, {bool isOverride = false}) =>
      fieldDeclaration(def);

  bool _isMutableDefault(Object? value) => value is List || value is Map;

  String fieldDeclaration(GLField f) {
    final union = grammar.unionTypeOf(f);
    final type = union == null ? serializeType(f.type) : _unionType(f.type, union);
    final params = <String>[];
    var plainDefault = '';
    if (f.initialValue != null) {
      final literal = serializeDefaultLiteral(f.type, f.initialValue);
      if (_isMutableDefault(f.initialValue)) {
        params.add('default_factory=${codeGenUtils.lambda([], literal)}');
      } else {
        plainDefault = literal;
        params.add('default=$literal');
      }
    } else if (f.type.nullable && !grammar.nullableFieldsRequired) {
      plainDefault = 'None';
      params.add('default=None');
    }
    final aliasNeeded = f.name.token != f.codeName;
    if (aliasNeeded) params.add('alias=${pythonStringLiteral(f.name.token)}');
    if (f.isDeprecated) {
      params.add('deprecated=${pythonStringLiteral(f.deprecationReason ?? 'No longer supported')}');
    }
    if (params.isEmpty) return '${f.codeName}: $type';
    if (params.length == 1 && plainDefault.isNotEmpty) return '${f.codeName}: $type = $plainDefault';
    return '${f.codeName}: $type = Field(${params.join(', ')})';
  }

  // pydantic ignores unknown arguments, which would silently drop a condition or a change of the data layer.
  String _modelConfig({bool forbidExtra = false}) {
    if (forbidExtra) return 'model_config = ConfigDict(extra="forbid")';
    return immutableTypeFields ? 'model_config = ConfigDict(frozen=True)' : 'model_config = ConfigDict()';
  }

  // ── Inputs ─────────────────────────────────────────────────────────────────

  @override
  String doSerializeInputDefinition(GLInputDefinition def) {
    final fields = def.getSerializableFields(grammar.mode);
    return codeGenUtils.createClass(
      className: def.codeName,
      baseClassNames: [pythonModelBaseName],
      statements: [
        _modelConfig(forbidExtra: grammar.dataInputKindOf(def) != null),
        '',
        if (fields.isEmpty) 'pass' else ...fields.map(fieldDeclaration),
        ...codec.methodsOf(def, fields: fields),
        ...PythonDataSerializer(this).inputMethods(def).expand((m) => ['', m]),
        ...generateMappingMethods(def).expand((m) => ['', m]),
      ],
    );
  }

  // ── Types & interfaces ─────────────────────────────────────────────────────

  @override
  String doSerializeTypeDefinition(GLTypeDefinition def) {
    if (def is GLInterfaceDefinition) return _serializeInterface(def);
    final fields = def.getSerializableFields(grammar.mode);
    final bases = def.interfaceNames.map((e) => resolveCodeName(e.token)).toSet().toList();
    final identity = def.getIdentityFields(grammar);
    return codeGenUtils.createClass(
      className: def.codeName,
      baseClassNames: bases.isEmpty ? [pythonModelBaseName] : bases,
      statements: [
        _modelConfig(),
        '',
        if (fields.isEmpty) 'pass' else ...fields.map(fieldDeclaration),
        ...codec.methodsOf(def, fields: fields),
        if (identity.isNotEmpty) ..._equalsAndHash(def, identity),
        ...generateMappingMethods(def).expand((m) => ['', m]),
      ],
    );
  }

  String serializeErrorDefinition(GLErrorDefinition def) {
    final type = def.type;
    final name = type.codeName;
    final fields = type.getSerializableFields(grammar.mode);
    final required = fields.where((f) => !f.type.nullable);
    final optional = fields.where((f) => f.type.nullable);
    final params = [
      'self',
      '*',
      ...required.map((f) => '${f.codeName}: ${serializeType(f.type)}'),
      ...optional.map((f) => '${f.codeName}: ${serializeType(f.type)} = None'),
      'message: str = ""',
    ];
    final source = codeGenUtils.createClass(
      className: name,
      baseClassNames: [pythonDomainErrorBase],
      statements: [
        ...fields.map((f) => '${f.codeName}: ${serializeType(f.type)}'),
        if (fields.isNotEmpty) '',
        codeGenUtils.createMethod(
          methodName: '__init__',
          arguments: params,
          returnType: 'None',
          statements: [
            'super().__init__(message)',
            ...fields.map((f) => 'self.${f.codeName} = ${f.codeName}'),
          ],
        ),
        '',
        codec.errorFromMethod(type, fields),
        if (grammar.mode == CodeGenerationMode.server) ...[
          '',
          'wire = ${_wireLiteral(def)}',
          '',
          codec.errorToMethod(fields),
        ],
      ],
    );
    return serializeWithImport(type, 'from ..$runtimeDir.$pythonDomainErrorModule import $pythonDomainErrorBase\n\n\n$source');
  }

  String _wireLiteral(GLErrorDefinition def) {
    String list(List<String>? items) => items == null ? 'None' : '[${items.map((e) => '"$e"').join(', ')}]';
    return '{"field": ${list(def.field)}, "rest_field": ${list(def.restField)}, "value": "${def.value}", "status": ${def.status ?? 'None'}}';
  }

  List<String> _equalsAndHash(GLTypeDefinition def, Set<String> identityFields) {
    final names = identityFields
        .map((wire) => def.getSerializableFields(grammar.mode).firstWhere((f) => f.name.token == wire).codeName)
        .toList();
    final tuple = names.map((n) => 'self.$n').join(', ');
    final otherTuple = names.map((n) => 'other.$n').join(', ');
    return [
      '',
      codeGenUtils.createMethod(
        methodName: '__eq__',
        arguments: ['self', 'other: object'],
        returnType: 'bool',
        statements: [
          codeGenUtils.ifStatement(condition: 'self is other', ifBlockStatements: ['return True']),
          codeGenUtils.ifStatement(
            condition: 'not isinstance(other, ${def.codeName})',
            ifBlockStatements: ['return NotImplemented'],
          ),
          'return ($tuple${names.length == 1 ? ',' : ''}) == ($otherTuple${names.length == 1 ? ',' : ''})',
        ],
      ),
      '',
      codeGenUtils.createMethod(
        methodName: '__hash__',
        arguments: ['self'],
        returnType: 'int',
        statements: ['return hash(($tuple${names.length == 1 ? ',' : ''}))'],
      ),
    ];
  }

  String _serializeInterface(GLInterfaceDefinition interface) {
    final fields = interface.getSerializableFields(grammar.mode);
    final bases = interface.interfaces.map((e) => resolveCodeName(e.tokenInfo.token)).toList();
    final name = interface.codeName;

    final classSource = codeGenUtils.createClass(
      className: name,
      baseClassNames: bases.isEmpty ? [pythonModelBaseName] : bases,
      statements: [
        _modelConfig(),
        '',
        if (fields.isEmpty) 'pass' else ...fields.map(fieldDeclaration),
        ...codec.interfaceMethods(interface),
      ],
    );
    final resolvers = codec.interfaceResolvers(interface);
    return resolvers.isEmpty ? classSource : [classSource, ...resolvers].join('\n\n\n');
  }

  // ── Default literals ───────────────────────────────────────────────────────

  @override
  String stringLiteral(String decoded) => pythonStringLiteral(decoded);

  @override
  String serializeDefaultLiteral(GLType type, Object? value, {bool needsConst = false}) {
    if (value == null) return 'None';
    if (value is bool) return value ? 'True' : 'False';
    if (value is int || value is double) return '$value';
    if (value is List) {
      final innerType = type.inlineType;
      return '[${value.map((e) => serializeDefaultLiteral(innerType, e)).join(', ')}]';
    }
    if (value is Map) {
      final inputDef = grammar.inputs[type.token];
      final args = value.entries.map((e) {
        final field = inputDef?.fields.firstWhere((f) => f.name.token == e.key);
        final fieldType = field?.type ?? type;
        final key = field?.codeName ?? e.key;
        return '$key=${serializeDefaultLiteral(fieldType, e.value)}';
      }).join(', ');
      return '${resolveCodeName(type.token)}($args)';
    }
    if (value is String) {
      if (grammar.enums.containsKey(type.token)) {
        return '${resolveCodeName(type.token)}.${grammar.enumConstantName(type.token, value)}';
      }
      return stringLiteral(decodeGraphqlString(value));
    }
    return pythonStringLiteral('$value');
  }

  // ── @glMapsTo ──────────────────────────────────────────────────────────────

  String moduleNameFor(GLToken token) {
    final name = resolveCodeName(token.token).toSnakeCaseWords();
    return pythonReservedWords.contains(name) ? '${name}_' : name;
  }

  @override
  String getFileNameFor(GLToken token) => '${moduleNameFor(token)}.py';

  String subdirFor(GLToken token) {
    if (token is GLEnumDefinition) return 'enums';
    if (token is GLInterfaceDefinition) return 'interfaces';
    if (token is GLTypeDefinition) return 'types';
    if (token is GLInputDefinition) return 'inputs';
    return 'types';
  }

  @override
  String serializeImportToken(GLToken token) =>
      'from ..${subdirFor(token)}.${moduleNameFor(token)} import ${resolveCodeName(token.token)}';

  @override
  String serializeImport(String import) => import;

  @override
  String serializeWithImport(GLToken token, String data) {
    final deps = token.getImportDependecies(grammar).where((d) => d != token).toSet();
    final baseNames = <String>{
      if (token is GLTypeDefinition) ...token.interfaceNames.map((e) => e.token),
    };
    final dataInput = token is GLInputDefinition && grammar.dataInputKindOf(token) != null;
    final runtime = <String>[];
    final typeChecking = <String>[];
    for (final dep in deps) {
      final line = serializeImportToken(dep);
      final isBase = baseNames.contains(dep.token);
      if (dep is GLEnumDefinition || isBase || dataInput) {
        runtime.add(line);
      } else {
        typeChecking.add(line);
      }
    }
    if (token is GLTokenWithFields) runtime.addAll(grammar.scalarImportsOfFields(token).map(serializeImport));
    return _assembleModule(
      body: data,
      runtimeImports: runtime,
      typeCheckingImports: typeChecking,
      usesModelBase: token is! GLEnumDefinition,
    );
  }

  String _assembleModule({
    required String body,
    List<String> runtimeImports = const [],
    List<String> typeCheckingImports = const [],
    bool usesModelBase = true,
  }) {
    final typing = <String>[
      if (body.contains('Annotated[')) 'Annotated',
      if (body.contains('Any')) 'Any',
      if (body.contains('Callable[')) 'Callable',
      if (body.contains('ClassVar')) 'ClassVar',
      if (body.contains('Dict[')) 'Dict',
      if (body.contains('List[')) 'List',
      if (body.contains('Optional[')) 'Optional',
      if (body.contains('Union[')) 'Union',
      if (typeCheckingImports.isNotEmpty) 'TYPE_CHECKING',
    ]..sort();
    final pydantic = <String>[
      if (body.contains('ConfigDict(')) 'ConfigDict',
      if (body.contains('Field(')) 'Field',
      if (body.contains('model_validator')) 'model_validator',
    ];
    final lines = <String>[
      'from __future__ import annotations',
      '',
      if (body.contains('Enum')) 'from enum import Enum',
      if (typing.isNotEmpty) 'from typing import ${typing.join(', ')}',
      '',
      if (pydantic.isNotEmpty) 'from pydantic import ${pydantic.join(', ')}',
      if (usesModelBase && body.contains(pythonModelBaseName))
        'from ..$runtimeDir.graph_link_model import $pythonModelBaseName',
      ...{...runtimeImports},
      if (RegExp(r'\bGL(Query|Update)\b').hasMatch(body))
        'from ..$runtimeDir.graph_link_data import ${[
          if (RegExp(r'\bGLQuery\b').hasMatch(body)) 'GLQuery',
          if (RegExp(r'\bGLUpdate\b').hasMatch(body)) 'GLUpdate',
        ].join(', ')}',
      if (body.contains('graph_link_json.')) 'from ..$runtimeDir import graph_link_json',
      if (body.contains('GLStore.') || body.contains('GLDbException'))
        'from ..$runtimeDir.graph_link_store import ${[
          if (body.contains('GLDbErrorKind')) 'GLDbErrorKind',
          if (body.contains('GLDbException')) 'GLDbException',
          if (body.contains('GLStore.')) 'GLStore',
        ].join(', ')}',
      if (typeCheckingImports.isNotEmpty) ...[
        '',
        'if TYPE_CHECKING:',
        ...{...typeCheckingImports}.map((l) => l.identPy()),
      ],
      '',
      '',
      body.trimRight(),
    ];
    return lines.join('\n').replaceAll(RegExp(r'\n{4,}'), '\n\n\n');
  }

  @override
  String serializeGlClass(GLClassModel theClass, {bool withImports = true}) {
    if (!withImports || theClass.importDepencies.isEmpty) {
      return super.serializeGlClass(theClass, withImports: withImports);
    }
    final tokenImports = theClass.importDepencies.map(serializeImportToken).where((l) => l.trim().isNotEmpty);
    return super.serializeGlClass(
      GLClassModel(imports: {...tokenImports, ...theClass.imports}.toList(), body: theClass.body),
      withImports: withImports,
    );
  }
}
