import 'package:graphlink/src/model/code_name_mixin.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_token.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_interface_definition.dart';
import 'package:graphlink/src/model/gl_rest_discriminator.dart';
import 'package:graphlink/src/model/gl_token_with_fields.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/scalar_codec.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_geo_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_null_presence_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:graphlink/src/serializers/json_codec.dart';
import 'package:graphlink/src/serializers/typescript/typescript_serializer.dart';
import 'package:graphlink/src/typescript_code_gen_utils.dart';

const _record = 'Record<string, unknown>';
const _storeImport = "import { GLStore } from '../client/graph-link-store.js';";
const _dbExceptionImport = "import { GLDbException } from '../client/graph-link-store.js';";

const _jsonTypeChecks = {
  'String': 'expectString',
  'Int': 'expectInteger',
  'Double': 'expectNumber',
  'Bool': 'expectBoolean',
  'Map': 'expectObject',
  'List': 'expectArray',
};

/// The TypeScript conversion functions of types, inputs, enums and interfaces, in the wire form (`toJson` /
/// `fromJson`) and in the store form (`toStore` / `fromStore`).
class TypeScriptJsonCodec extends GLJsonCodec {
  final TypeScriptSerializer serializer;

  TypeScriptJsonCodec(this.serializer) : super(serializer);

  TypeScriptCodeGenUtils get _utils => serializer.codeGenUtils;

  bool _checksResponse(GLCodecScope scope) => scope.checkPath != null && grammar.mode == CodeGenerationMode.client;

  String _checked(GLCodecScope scope, String check, String json, GLImportSink? context) {
    context?.addImport("import * as GraphLinkJson from '../client/graph-link-json.js';");
    return 'GraphLinkJson.$check($json, "${scope.checkPath}")';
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
  String listFromJson(GLCodecScope scope, GLType list, String json, String element, String body, GLImportSink? context) {
    final source = scope.storing && _checksResponse(scope) ? _checked(scope, 'expectArray', json, context) : '($json as unknown[])';
    final mapped = '$source.map(($element) => $body)';
    return list.nullable ? '$json != null ? $mapped : null' : mapped;
  }

  @override
  String modelToJson(GLCodecScope scope, GLType type, String value) {
    if (carriesSourceFor(scope, type)) return 'attachSource(${serializer.resolveCodeName(type.token)}.toJson, $value)';
    final call = '${serializer.resolveCodeName(type.token)}.${scope.storing ? 'toStore' : 'toJson'}($value)';
    return type.nullable ? '$value != null ? $call : $value' : call;
  }

  @override
  String enumFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) {
    // `fromJson` of an enum maps anything it does not know to the fallback, a missing value included.
    final value = _checksResponse(scope) ? _checked(scope, 'expectString', json, context) : '$json as string';
    final call = '${serializer.resolveCodeName(type.token)}.${scope.storing ? 'fromStore' : 'fromJson'}($value)';
    return type.nullable ? '$json != null ? $call : null' : call;
  }

  @override
  String modelFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) {
    final document = scope.storing && _checksResponse(scope) ? _checked(scope, 'expectObject', json, context) : '$json as Record<string, unknown>';
    final call = '${serializer.resolveCodeName(type.token)}.${scope.storing ? 'fromStore' : 'fromJson'}($document)';
    return type.nullable ? '$json != null ? $call : null' : call;
  }

  @override
  String plainFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) {
    final check = _scalarCheck(scope, type);
    if (check == null || !_checksResponse(scope)) return '$json as ${serializer.serializeType(type)}';
    final call = _checked(scope, check, json, context);
    return type.nullable ? '$json != null ? $call : null' : call;
  }

  @override
  String readTagged(GLStoreTag tag, String json, {String? checkPath}) =>
      checkPath == null ? super.readTagged(tag, json) : 'GLStore.${tag.read}($json, "$checkPath")';

  String? _scalarCheck(GLCodecScope scope, GLType type) {
    switch (serializer.serializeType(type).replaceAll(' | null', '')) {
      case 'string':
        return 'expectString';
      case 'boolean':
        return 'expectBoolean';
      case 'number':
        if (type.token == 'Int' || (scope.storing && type.token == 'Long')) return 'expectInteger';
        // A server may send a Long beyond 2^53, which JSON.parse has already rounded: only fractions are rejected.
        return type.token == 'Long' ? 'expectWholeNumber' : 'expectNumber';
    }
    return null;
  }

  @override
  String scalarFromJson(GLCodecScope scope, GLScalarCodec codec, String json, {required bool nullable, GLImportSink? context}) {
    final check = _jsonTypeChecks[codec.jsonType];
    var source = json;
    if (check != null && codec.canDecode && _checksResponse(scope)) source = _checked(scope, check, json, context);
    final decoded = codec.decode(source);
    return nullable ? '$json != null ? $decoded : null' : decoded;
  }

  @override
  String scalarToJson(GLScalarCodec codec, String value, {required bool nullable}) =>
      nullable ? '$value != null ? ${codec.encode(value)} : $value' : codec.encode(value);

  /// [fromExpr] of a response value: [path] names it in the message of a value a client refuses.
  String checkedFromExpr(GLType type, String json, String path, {GLCodecScope scope = const GLCodecScope(), GLImportSink? context}) =>
      fromExpr(type, json, scope: scope.checking(path), context: context);

  /// The `"key": value` entry of [field] in the object a conversion function builds.
  String fieldToJson(GLField field, {GLCodecScope scope = const GLCodecScope()}) =>
      '"${wireKeyOf(scope, field)}": ${toExpr(field.type, 'obj.${field.codeName}', scope: forField(scope, field))}';

  /// The `name: value` entry of [field] in the object a conversion function returns.
  String fieldFromJson(GLField field, String typeName, GLImportSink context,
      {bool tracked = false, GLCodecScope scope = const GLCodecScope()}) {
    final expr = checkedFromExpr(field.type, storedValueOf(scope, field, 'json', (key) => 'json["$key"]'), '$typeName.${field.name.token}',
        scope: forField(scope, field), context: context);
    final entry = '${field.codeName}: $expr';
    if (!tracked) return entry;
    final present = storesColumns(scope, field)
        ? 'GLStore.hasPrefix(json, "${grammar.columnsPrefixOf(field)}")'
        : 'json["${wireKeyOf(scope, field)}"] !== undefined';
    return _spreadWhen(present, '{ $entry }');
  }

  String _spreadWhen(String condition, String object) =>
      '...(${_utils.ternaryOp(condition: condition, positiveStatement: object, negativeStatement: '{}')})';

  List<String> _fieldToEntries(GLField field, GLCodecScope scope, bool tracked) {
    final entry = fieldToJson(field, scope: scope);
    if (!tracked) return [entry];
    final name = 'obj.${field.codeName}';
    if (!storesColumns(scope, field)) return [_spreadWhen('$name !== undefined', '{ $entry }')];
    return [
      _spreadWhen('$name != null', '{ $entry }'),
      _spreadWhen('$name === null', _nullColumns(field)),
    ];
  }

  String _nullColumns(GLField field) => '{ ${grammar.columnKeysOf(field).map((key) => '${serializer.stringLiteral(key)}: null').join(', ')} }';

  String toMethod(String typeName, List<GLField> fields,
      {String? wireTypeName, bool omitNulls = false, Set<String> tracked = const {}, GLCodecScope scope = const GLCodecScope()}) {
    final entries = [
      if (wireTypeName != null) '"__typename": "$wireTypeName"',
      ...fields.expand((f) => _fieldToEntries(f, scope, tracked.contains(f.codeName))),
    ].map((e) => '$e,').toList();
    final func = _utils.createMethod(
      methodName: scope.storing ? 'toStore' : 'toJson',
      arguments: ['obj: $typeName'],
      returnType: _record,
      statements: [
        omitNulls
            ? 'return Object.fromEntries(Object.entries(${_utils.block(entries)}).filter(([, v]) => v != null));'
            : 'return ${flattenColumns(scope, _utils.block(entries), fields)};'
      ],
    );
    return 'export function $func';
  }

  List<String> _requiredFieldChecks(GLCodecScope scope, List<GLField> fields, String? token) {
    if (token == null) return const [];
    return [
      for (final field in fields)
        if (!field.type.nullable && field.initialValue == null && !storesColumns(scope, field))
          _utils.ifStatement(
            condition: 'json["${wireKeyOf(scope, field)}"] == null',
            ifBlockStatements: [
              scope.storing
                  ? "throw GLDbException.decode('$token.${field.name.token} is missing or null in the stored document');"
                  : "throw new Error('$token.${field.name.token} is missing or null in the response');"
            ],
          ),
    ];
  }

  String fromMethod(String typeName, List<GLField> fields, GLImportSink context,
      {String? wireTypeName, String? requiredChecksFor, Set<String> tracked = const {}, GLCodecScope scope = const GLCodecScope()}) {
    final entries = [
      if (wireTypeName != null) "__typename: '$wireTypeName'",
      ...fields.map((f) => fieldFromJson(f, typeName, context, tracked: tracked.contains(f.codeName), scope: scope)),
    ].map((e) => '$e,').toList();
    final func = _utils.createMethod(
      methodName: scope.storing ? 'fromStore' : 'fromJson',
      arguments: ['json: Record<string, unknown>'],
      returnType: typeName,
      statements: [
        ..._requiredFieldChecks(scope, fields, requiredChecksFor),
        'return ${_utils.block(entries)};',
      ],
    );
    return 'export function $func';
  }

  /// The conversion functions a type or input carries: its wire functions, then the ones of the store.
  List<String> methodsOf(GLTokenWithFields def, {List<GLField>? fields}) {
    final covered = fields ?? def.getSerializableFields(grammar.mode);
    final name = (def as CodeNameMixin).codeName;
    final wireTypeName = def is GLTypeDefinition ? serializer.wireTypeNameOf(def) : null;
    final checksFor = def is GLTypeDefinition ? def.token : null;
    final tracked = grammar.nullTrackedFields(def).map((f) => f.codeName).toSet();
    return [
      if (owner.emitsToJson(def))
        toMethod(name, covered, wireTypeName: wireTypeName, omitNulls: def is GLInputDefinition && def.isOneOf, tracked: tracked),
      if (owner.emitsFromJson(def)) fromMethod(name, covered, def, wireTypeName: wireTypeName, requiredChecksFor: checksFor, tracked: tracked),
      ..._storeMethodsOf(def, covered, name, tracked),
    ];
  }

  List<String> _storeMethodsOf(GLTokenWithFields def, List<GLField> covered, String name, Set<String> tracked) {
    const store = GLCodecScope.store();
    switch (storeKindOf(def)) {
      case GLStoreKind.entity:
        def as GLTypeDefinition;
        if (grammar.storeTagsOf(def).isNotEmpty || grammar.hasColumns(def)) def.addImport(_storeImport);
        final methods = [
          toMethod(name, covered.where((f) => !grammar.isResolved(f)).toList(), tracked: tracked, scope: store),
          fromMethod(name, covered, def,
              wireTypeName: serializer.wireTypeNameOf(def), requiredChecksFor: def.token, tracked: tracked, scope: store),
        ];
        if (methods.any((m) => m.contains('GLDbException'))) def.addImport(_dbExceptionImport);
        return methods;
      case GLStoreKind.geo:
        def as GLTypeDefinition;
        if (grammar.storeTagsOf(def).isNotEmpty) def.addImport(_storeImport);
        final coordinates = def.fields.single;
        final methods = [
          _geoToStore(name, coordinates, grammar.geoJsonTypeName(grammar.geoKindOfType(def)!)),
          fromMethod(name, [coordinates], def, requiredChecksFor: def.token, scope: store),
        ];
        if (methods.any((m) => m.contains('GLDbException'))) def.addImport(_dbExceptionImport);
        return methods;
      case GLStoreKind.document:
        return documentMethods(def as GLInputDefinition, tracked);
      case GLStoreKind.none:
        return const [];
    }
  }

  String _geoToStore(String typeName, GLField coordinates, String geoType) {
    final entries = [
      '"type": "$geoType"',
      fieldToJson(coordinates, scope: const GLCodecScope.store()),
    ].map((e) => '$e,').toList();
    final func = _utils.createMethod(
      methodName: 'toStore',
      arguments: ['obj: $typeName'],
      returnType: _record,
      statements: ['return ${_utils.block(entries)};'],
    );
    return 'export function $func';
  }

  /// `toStore` of an input an insert takes; empty for the other inputs. A null member is left out of the document.
  List<String> documentMethods(GLInputDefinition input, [Set<String> tracked = const {}]) {
    final shape = grammar.documentShapes[input];
    if (shape == null) return const [];
    if (shape.hasColumns || shape.members.any((m) => grammar.storeTagOf(m.target) != null)) {
      input.addImport("import { GLStore } from '../client/graph-link-store.js';");
    }
    return [
      _utils.createFunction(exported: true, functionName: 'toStore', arguments: ['obj: ${input.codeName}'], returnType: _record, statements: [
        _utils.constDecl('document', '{}', type: _record),
        for (final member in shape.members) ..._documentMember(input, member, tracked),
        'return ${shape.hasColumns ? 'GLStore.flat(document)' : 'document'};',
      ]),
    ];
  }

  List<String> _documentMember(GLInputDefinition input, GLDocumentMember member, Set<String> tracked) {
    final name = 'obj.${member.field.codeName}';
    final stored = toExpr(member.field.type, name, scope: storeScopeOf(member.target), context: input);
    final put = 'document[${serializer.stringLiteral(member.storedName)}] = $stored;';
    if (!member.field.type.nullable) return [put];
    return [
      _utils.ifStatement(condition: '$name != null', ifBlockStatements: [put]),
      if (tracked.contains(member.field.codeName))
        _utils.ifStatement(condition: '$name === null', ifBlockStatements: [
          for (final key in grammar.isColumns(member.target) ? grammar.columnKeysOf(member.target) : [member.storedName])
            'document[${serializer.stringLiteral(key)}] = null;'
        ]),
    ];
  }

  List<String> enumMethods(GLEnumDefinition def) => [
        _enumToJson(def),
        _enumFromJson(def),
        if (grammar.hasStoreForm(def)) ..._enumStoreFunctions(def),
      ];

  List<String> _enumStoreFunctions(GLEnumDefinition def) {
    final unknown = def.unknownValue;
    if (unknown != null) def.addImport(_dbExceptionImport);
    final toStore = _utils.createMethod(
      methodName: 'toStore',
      arguments: ['value: ${def.codeName}'],
      returnType: 'string',
      statements: [
        if (unknown != null)
          _utils.ifStatement(
            condition: 'value === ${def.codeName}.${unknown.codeName}',
            ifBlockStatements: ['throw new GLDbException(`${def.codeName}.${unknown.codeName} cannot be serialized`);'],
          ),
        'return toJson(value);',
      ],
    );
    final fromStore = _utils.createMethod(
      methodName: 'fromStore',
      arguments: ['value: string'],
      returnType: def.codeName,
      statements: [
        _utils.constDecl('result', 'fromJson(value)'),
        if (unknown != null)
          _utils.ifStatement(
            condition: 'result === ${def.codeName}.${unknown.codeName}',
            ifBlockStatements: ['throw GLDbException.decode(`Unknown ${def.codeName} value in the stored document: \${value}`);'],
          ),
        'return result;',
      ],
    );
    return ['export function $toStore', 'export function $fromStore'];
  }

  String _enumToJson(GLEnumDefinition def) {
    final unknown = def.unknownValue;
    final func = _utils.createMethod(
      methodName: 'toJson',
      arguments: ['value: ${def.codeName}'],
      returnType: 'string',
      statements: [
        if (unknown != null)
          _utils.ifStatement(
            condition: 'value === ${def.codeName}.${unknown.codeName}',
            ifBlockStatements: ['throw new Error(`${def.codeName}.${unknown.codeName} cannot be serialized`);'],
          ),
        'return value;',
      ],
    );
    return 'export function $func';
  }

  String _enumFromJson(GLEnumDefinition def) {
    final unknown = def.unknownValue;
    final visibleValues = def.values.where((val) => serializer.serialzeEnumValue(val).isNotEmpty).toList();
    final cases = visibleValues
        .map((val) => TypeScriptCaseStatement(caseValue: '"${val.value.token}"', statement: 'return ${def.codeName}.${val.codeName};'))
        .toList();
    final switchStmt = _utils.switchStatement(
      expression: 'value',
      cases: cases,
      defaultStatements: [
        unknown != null ? 'return ${def.codeName}.${unknown.codeName};' : 'throw new Error(`Invalid ${def.codeName}: \${value}`);',
      ],
    );
    final func = _utils.createMethod(
      methodName: 'fromJson',
      arguments: ['value: string'],
      returnType: def.codeName,
      statements: [switchStmt],
    );
    return 'export function $func';
  }

  /// The conversion functions of an interface (a union): `toJson` and `fromJson` dispatching to its implementations.
  List<String> interfaceMethods(GLInterfaceDefinition def) => [
        if (owner.emitsToJson(def)) def.syntheticImplementation != null ? _syntheticUnionToJson(def) : _unionToJson(def),
        if (owner.emitsFromJson(def)) def.syntheticImplementation != null ? syntheticInterfaceFromJson(def) : _unionFromJson(def),
      ];

  String _syntheticUnionToJson(GLInterfaceDefinition def) {
    final func = _utils.createMethod(
      methodName: 'toJson',
      arguments: ['obj: ${def.codeName}'],
      returnType: _record,
      statements: ['return ${def.syntheticImplementation!.codeName}.toJson(obj);'],
    );
    return 'export function $func';
  }

  String syntheticInterfaceFromJson(GLInterfaceDefinition interface) {
    final func = _utils.createMethod(
      methodName: 'fromJson',
      arguments: ['json: Record<string, unknown>'],
      returnType: interface.codeName,
      statements: ['return ${interface.syntheticImplementation!.codeName}.fromJson(json);'],
    );
    return 'export function $func';
  }

  String _unionToJson(GLInterfaceDefinition def) {
    final impls = def.getSerializableImplementations(serializer.mode).toList();
    final cases = impls
        .map((t) => TypeScriptCaseStatement(
              caseValue: '"${t.jsonTypeName ?? t.token}"',
              statement: 'return ${t.codeName}.toJson(obj as ${t.codeName});',
            ))
        .toList();
    final switchStmt = _utils.switchStatement(
      expression: 'obj.__typename',
      cases: cases,
      defaultStatements: ['throw new Error(`Unknown ${def.codeName}: \${(obj as any).__typename}`);'],
    );
    final func = _utils.createMethod(
      methodName: 'toJson',
      arguments: ['obj: ${def.codeName}'],
      returnType: _record,
      statements: [switchStmt],
    );
    return 'export function $func';
  }

  List<String> _discriminatedFromJsonBody(GLInterfaceDefinition def, List<GLTypeDefinition> impls, GLRestDiscriminator discriminator) {
    String typeName(GLTypeDefinition t) => t.derivedFromType?.tokenInfo.token ?? t.token;
    final byTypename = _utils.switchStatement(
      expression: 'typename',
      cases: [
        for (final t in impls) TypeScriptCaseStatement(caseValue: '"${typeName(t)}"', statement: 'return ${t.codeName}.fromJson(json);'),
      ],
    );
    final byValue = _utils.switchStatement(
      expression: 'discriminator',
      cases: [
        for (final t in impls)
          TypeScriptCaseStatement(
              caseValue: '"${discriminator.valueByType[typeName(t)] ?? typeName(t)}"', statement: 'return ${t.codeName}.fromJson(json);'),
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

  String _unionFromJson(GLInterfaceDefinition def) {
    final impls = def.getSerializableImplementations(serializer.mode).toList();
    final discriminator = grammar.restDiscriminators[def.token];
    if (discriminator != null) {
      return 'export function ${_utils.createMethod(
        methodName: 'fromJson',
        arguments: ['json: Record<string, unknown>'],
        returnType: def.codeName,
        statements: _discriminatedFromJsonBody(def, impls, discriminator),
      )}';
    }
    final cases = impls
        .map((t) => TypeScriptCaseStatement(caseValue: '"${t.jsonTypeName ?? t.token}"', statement: 'return ${t.codeName}.fromJson(json);'))
        .toList();
    final switchStmt = _utils.switchStatement(
      expression: 'json["__typename"] as string',
      cases: cases,
      defaultStatements: ['throw new Error(`Unknown ${def.codeName}: \${json["__typename"]}`);'],
    );
    final func = _utils.createMethod(
      methodName: 'fromJson',
      arguments: ['json: Record<string, unknown>'],
      returnType: def.codeName,
      statements: [switchStmt],
    );
    return 'export function $func';
  }
}
