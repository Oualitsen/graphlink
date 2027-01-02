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
import 'package:graphlink/src/parser_extensions/gl_grammar_include_nulls_extension.dart';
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

  /// The entry of [field] in the object a conversion function builds.
  String fieldToJson(GLField field, {GLCodecScope scope = const GLCodecScope(), String receiver = 'obj'}) {
    final key = '"${wireKeyOf(scope, field)}"';
    final value = '$receiver.${field.codeName}';
    final fieldScope = forField(scope, field);
    if (!field.leavesNullOut(storing: scope.storing)) {
      final written = '$key: ${writtenExpr(field.type, value, scope: fieldScope)}';
      // Left out by the caller, the field keeps the default the schema declares; only a null it passes is written.
      if (field.keepsNullOverDefault && !scope.storing) {
        return '...(${_utils.ternaryOp(condition: '$value !== undefined', positiveStatement: '{ $written }', negativeStatement: '{}')})';
      }
      return written;
    }
    final present = toExpr(GLType.makeNonNull(field.type), value, scope: fieldScope);
    return '...(${_utils.ternaryOp(condition: '$value != null', positiveStatement: '{ $key: $present }', negativeStatement: '{}')})';
  }

  /// [toExpr] of a value that is written whatever it holds: an undefined one as null, or `JSON.stringify` drops it.
  String writtenExpr(GLType type, String value, {GLCodecScope scope = const GLCodecScope(), GLImportSink? context}) {
    final expr = toExpr(type, value, scope: scope, context: context);
    if (!type.nullable) {
      return expr;
    }
    return expr == value ? '$value ?? null' : '($expr) ?? null';
  }

  /// The `name: value` entry of [field] in the object a conversion function returns.
  String fieldFromJson(GLField field, String typeName, GLImportSink context, {GLCodecScope scope = const GLCodecScope()}) {
    final expr = checkedFromExpr(field.type, storedValueOf(scope, field, 'json', (key) => 'json["$key"]'), '$typeName.${field.name.token}',
        scope: forField(scope, field), context: context);
    return '${field.codeName}: $expr';
  }

  String toMethod(String typeName, List<GLField> fields,
      {String? wireTypeName, GLCodecScope scope = const GLCodecScope()}) {
    final entries = [
      if (wireTypeName != null) '"__typename": "$wireTypeName"',
      ...fields.map((f) => fieldToJson(f, scope: scope)),
    ].map((e) => '$e,').toList();
    final func = _utils.createMethod(
      methodName: scope.storing ? 'toStore' : 'toJson',
      arguments: ['obj: $typeName'],
      returnType: _record,
      statements: ['return ${flattenColumns(scope, _utils.block(entries), fields)};'],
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
      {String? wireTypeName, String? requiredChecksFor, GLCodecScope scope = const GLCodecScope()}) {
    final entries = [
      if (wireTypeName != null) "__typename: '$wireTypeName'",
      ...fields.map((f) => fieldFromJson(f, typeName, context, scope: scope)),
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
    return [
      if (owner.emitsToJson(def)) toMethod(name, covered, wireTypeName: wireTypeName),
      if (owner.emitsFromJson(def)) fromMethod(name, covered, def, wireTypeName: wireTypeName, requiredChecksFor: checksFor),
      ..._storeMethodsOf(def, covered, name),
    ];
  }

  List<String> _storeMethodsOf(GLTokenWithFields def, List<GLField> covered, String name) {
    const store = GLCodecScope.store();
    switch (storeKindOf(def)) {
      case GLStoreKind.entity:
        def as GLTypeDefinition;
        if (grammar.storeTagsOf(def).isNotEmpty || grammar.hasColumns(def)) def.addImport(_storeImport);
        final methods = [
          toMethod(name, covered.where((f) => !grammar.isResolved(f)).toList(), scope: store),
          fromMethod(name, covered, def, wireTypeName: serializer.wireTypeNameOf(def), requiredChecksFor: def.token, scope: store),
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
        return documentMethods(def as GLInputDefinition);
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

  /// `toStore` of an input an insert takes; empty for the other inputs.
  List<String> documentMethods(GLInputDefinition input) {
    final shape = grammar.documentShapes[input];
    if (shape == null) return const [];
    if (shape.hasColumns || shape.members.any((m) => grammar.storeTagOf(m.target) != null)) {
      input.addImport("import { GLStore } from '../client/graph-link-store.js';");
    }
    return [
      _utils.createFunction(exported: true, functionName: 'toStore', arguments: ['obj: ${input.codeName}'], returnType: _record, statements: [
        _utils.constDecl('document', '{}', type: _record),
        for (final member in shape.members) _documentMember(input, member),
        'return ${shape.hasColumns ? 'GLStore.flat(document)' : 'document'};',
      ]),
    ];
  }

  String _documentMember(GLInputDefinition input, GLDocumentMember member) {
    final name = 'obj.${member.field.codeName}';
    final scope = storeScopeOf(member.target);
    final leftOut = member.field.leavesNullOut(storing: true);
    final stored = leftOut
        ? toExpr(member.field.type, name, scope: scope, context: input)
        : writtenExpr(member.field.type, name, scope: scope, context: input);
    final put = 'document[${serializer.stringLiteral(member.storedName)}] = $stored;';
    if (!leftOut) {
      return put;
    }
    return _utils.ifStatement(condition: '$name != null', ifBlockStatements: [put]);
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
