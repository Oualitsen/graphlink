import 'package:graphlink/src/serializers/go/go_data_serializer.dart';
import 'package:graphlink/src/serializers/go/go_json_codec.dart';
import 'package:graphlink/src/serializers/gl_mapping_serializer.dart';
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
import 'package:graphlink/src/model/gl_token.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/parser_extensions/gl_validation_extension.dart';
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

class GoSerializer extends GLSerializer {
  @override
  late final GoJsonCodec codec = GoJsonCodec(this);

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

  String baseTypeName(GLType def) {
    final token = def.token;
    return getTypeNameFromGQExternal(token) ?? resolveCodeName(token);
  }

  /// True for Go types whose zero value already encodes "absent".
  bool _isNilable(GLType def) {
    if (def is GLListType || def is GLMapType) return true;
    final name = baseTypeName(def);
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
    return baseTypeName(def);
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
    final constants = def.allValues.map(doSerializeEnumValueFor(def)).join('\n');
    return [
      'type $name string',
      'const (\n${constants.identGo()}\n)',
      ...codec.enumMethods(def),
    ].join('\n\n');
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
      ...codec.methodsOf(def, fields),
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
    blocks.addAll(codec.methodsOf(def, fields));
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

  String serializeErrorDefinition(GLErrorDefinition def) {
    final type = def.type;
    final name = type.codeName;
    final fields = serializableFields(type);
    const base = 'GraphLinkDomainError';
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
      codec.errorFromMethod(type, fields),
    ].join('\n\n'));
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
    return [codeGenUtils.interfaceDecl(name, members), ...codec.interfaceMethods(interface)].join('\n\n');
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
