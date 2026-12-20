import 'package:graphlink/src/dart_code_gen_utils.dart';
import 'package:graphlink/src/model/code_name_mixin.dart';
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
import 'package:graphlink/src/parser_extensions/gl_grammar_null_presence_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/serializers/dart/dart_serializer.dart';
import 'package:graphlink/src/serializers/json_codec.dart';
import 'package:graphlink/src/extensions.dart';

const _json = 'Map<String, dynamic>';

const _jsonTypeCasts = {
  'String': '(@ as String)',
  'Int': '(@ as int)',
  'Double': '(@ as num).toDouble()',
  'Bool': '(@ as bool)',
  'Map': '(@ as Map<String, dynamic>)',
  'List': '(@ as List<dynamic>)',
};

/// The Dart conversion methods of types, inputs, enums and interfaces, in the wire form (`toJson` / `fromJson`) and in
/// the store form (`toStore` / `fromStore`).
class DartJsonCodec extends GLJsonCodec {
  static const absent = '_absent';
  static const nullSet = '_glNullSet';

  final DartSerializer serializer;

  DartJsonCodec(this.serializer) : super(serializer);

  DartCodeGenUtils get _utils => serializer.codeGenUtils;

  String get _storeImport => '${serializer.importPrefix}/client/graph_link_store.dart';

  @override
  String listToJson(GLType list, String value, String element, String body, GLImportSink? context) =>
      element == body ? value : DartCodeGenUtils.mapToList(receiver: value, param: element, body: body, nullable: list.nullable);

  @override
  String listFromJson(GLCodecScope scope, GLType list, String json, String element, String body, GLImportSink? context) =>
      DartCodeGenUtils.mapToList(
          receiver: '($json as List<dynamic>${list.nullable ? '?' : ''})', param: element, body: body, nullable: list.nullable);

  @override
  String modelToJson(GLCodecScope scope, GLType type, String value) =>
      '$value${type.nullable ? "?." : "."}${scope.storing ? 'toStore' : 'toJson'}()';

  @override
  String enumFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) => DartCodeGenUtils.nullSafeExpr(
      json, '${serializer.resolveCodeName(type.token)}.${scope.storing ? 'fromStore' : 'fromJson'}($json as String)', type.nullable);

  @override
  String modelFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) => DartCodeGenUtils.nullSafeExpr(
      json,
      '${serializer.resolveCodeName(type.token)}.${scope.storing ? 'fromStore' : 'fromJson'}($json${_isColumnsRead(scope, json) ? '' : ' as Map<String, dynamic>'})',
      type.nullable);

  bool _isColumnsRead(GLCodecScope scope, String json) => scope.storing && json.startsWith('GLStore.columns(');

  @override
  String plainFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) {
    final serialized = serializer.serializeType(type);
    if (serialized == 'double' || serialized == 'double?') {
      return '($json as num${type.nullable ? '?' : ''})${type.nullable ? '?.' : '.'}toDouble()';
    }
    if (scope.storing && (serialized == 'int' || serialized == 'int?')) return 'GLStore.integer($json)${type.nullable ? '' : '!'}';
    return '$json as $serialized';
  }

  @override
  String scalarFromJson(GLCodecScope scope, GLScalarCodec codec, String json, {required bool nullable, GLImportSink? context}) {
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

  /// The `'key': value` entry of [field] in the map a conversion method builds.
  String fieldToJson(GLField field, {GLCodecScope scope = const GLCodecScope()}) =>
      "'${wireKeyOf(scope, field)}': ${toExpr(field.type, field.codeName, scope: forField(scope, field))}";

  /// The `name: value` argument of [field] in the constructor call a conversion method ends with.
  String fieldFromJson(GLField field, {String? owner, bool tracked = false, GLCodecScope scope = const GLCodecScope()}) {
    final source = storedValueOf(scope, field, 'json', (key) => "json['$key']");
    final read = fromExpr(field.type, source, scope: forField(scope, field));
    final value = !scope.storing || owner == null
        ? read
        : "GLStore.field('$owner.${field.name.token}', $source, () => $read)";
    if (!tracked) return '${field.codeName}: $value';
    final present = storesColumns(scope, field)
        ? 'GLStore.hasPrefix(json, "${grammar.columnsPrefixOf(field)}")'
        : "json.containsKey('${wireKeyOf(scope, field)}')";
    final presence = _utils.ternaryOp(condition: present, positiveStatement: '($value)', negativeStatement: absent);
    return '${field.codeName}: $presence';
  }

  String fromMethod(List<GLField> fields, String token,
          {Set<String> tracked = const {}, bool trackedClass = false, GLCodecScope scope = const GLCodecScope()}) =>
      '${_utils.createMethod(
        methodName: scope.storing ? 'fromStore' : 'fromJson',
        returnType: 'static $token',
        namedArguments: false,
        arguments: ['$_json json'],
        statements: [
          ..._requiredFieldChecks(scope, fields, token),
          'return $token${trackedClass ? '._' : ''}(',
          ...fields.map((e) => fieldFromJson(e, owner: token, tracked: tracked.contains(e.codeName), scope: scope)).map((e) => '$e,'.ident()),
          ');'
        ],
      )}\n';

  List<String> _requiredFieldChecks(GLCodecScope scope, List<GLField> fields, String token) => [
        for (final field in fields)
          if (!field.type.nullable && field.initialValue == null && !storesColumns(scope, field))
            _utils.ifStatement(
              condition: "json['${wireKeyOf(scope, field)}'] == null",
              ifBlockStatements: [
                scope.storing
                    ? "throw const GLDbException.decode('$token.${field.name} is missing or null in the stored document');"
                    : "throw const FormatException('$token.${field.name} is missing or null in the response');"
              ],
            ),
      ];

  String _presenceGuard(GLField field) => '${field.codeName} != null || $nullSet.contains(\'${field.codeName}\')';

  String toMethod(List<GLField> fields,
          {String? typeName, bool omitNulls = false, Set<String> tracked = const {}, GLCodecScope scope = const GLCodecScope()}) =>
      '${_utils.method(
        returnType: _json,
        methodName: scope.storing ? 'toStore' : 'toJson',
        statements: [
          'return ${flatStart(scope, fields)}{',
          if (typeName != null) "'__typename': '$typeName',".ident(),
          ...fields
              .expand((field) {
                final entry = fieldToJson(field, scope: scope);
                if (tracked.contains(field.codeName) && storesColumns(scope, field)) {
                  return [
                    _utils.inlineIfStatement(condition: '${field.codeName} != null', statement: entry),
                    _utils.inlineIfStatement(condition: _nullColumnsGuard(field), statement: _nullColumnsSpread(field)),
                  ];
                }
                return [_toMethodEntry(field, entry, omitNulls, tracked)];
              })
              .map((e) => '$e,'.ident()),
          '}${flatEnd(scope, fields)};'
        ],
      )}\n';

  String _nullColumnsGuard(GLField field) => "${field.codeName} == null && $nullSet.contains('${field.codeName}')";

  String _nullColumnsSpread(GLField field) =>
      '...{${grammar.columnKeysOf(field).map((key) => '${serializer.stringLiteral(key)}: null').join(', ')}}';

  String _toMethodEntry(GLField field, String entry, bool omitNulls, Set<String> tracked) {
    if (omitNulls) return _utils.inlineIfStatement(condition: '${field.codeName} != null', statement: entry);
    if (!tracked.contains(field.codeName)) return entry;
    return _utils.inlineIfStatement(condition: _presenceGuard(field), statement: entry);
  }

  /// The conversion methods a type or input carries: its wire methods, then the ones of the store.
  List<String> methodsOf(GLTokenWithFields def, {List<GLField>? fields}) {
    final covered = fields ?? def.getSerializableFields(grammar.mode);
    final name = (def as CodeNameMixin).codeName;
    const store = GLCodecScope.store();
    final tracked = grammar.nullTrackedFields(def).map((f) => f.codeName).toSet();
    return [
      if (owner.emitsToJson(def))
        toMethod(covered,
            typeName: def is GLTypeDefinition ? def.jsonTypeName : null,
            omitNulls: def is GLInputDefinition && def.isOneOf,
            tracked: tracked),
      if (owner.emitsFromJson(def)) fromMethod(covered, name, tracked: tracked, trackedClass: tracked.isNotEmpty),
      ..._storeMethodsOf(def, covered, name, store, tracked),
    ];
  }

  List<String> _storeMethodsOf(GLTokenWithFields def, List<GLField> covered, String name, GLCodecScope store, Set<String> tracked) {
    switch (storeKindOf(def)) {
      case GLStoreKind.entity:
        def.addImport(_storeImport);
        return [
          toMethod(covered.where((f) => !grammar.isResolved(f)).toList(), tracked: tracked, scope: store),
          fromMethod(covered, name, tracked: tracked, trackedClass: tracked.isNotEmpty, scope: store),
        ];
      case GLStoreKind.geo:
        def.addImport(_storeImport);
        final coordinates = (def as GLTypeDefinition).fields.single;
        final typeName = grammar.geoJsonTypeName(grammar.geoKindOfType(def)!);
        return [
          _utils.createMethod(returnType: _json, methodName: 'toStore', namedArguments: false, arguments: [], statements: [
            'return {',
            "'type': ${serializer.stringLiteral(typeName)},".ident(),
            '${fieldToJson(coordinates, scope: store)},'.ident(),
            '};',
          ]),
          fromMethod([coordinates], name, tracked: tracked, trackedClass: tracked.isNotEmpty, scope: store),
        ];
      case GLStoreKind.document:
        return documentMethods(def as GLInputDefinition, tracked);
      case GLStoreKind.none:
        return const [];
    }
  }

  /// `toStore` of an input an insert takes; empty for the other inputs. A null member is left out of the document.
  List<String> documentMethods(GLInputDefinition input, [Set<String> tracked = const {}]) {
    final shape = grammar.documentShapes[input];
    if (shape == null) return const [];
    if (shape.hasColumns || shape.members.any((m) => grammar.storeTagOf(m.target) != null)) {
      input.addImport(_storeImport);
    }
    return [
      _utils.createMethod(returnType: _json, methodName: 'toStore', namedArguments: false, arguments: [], statements: [
        _utils.constDecl('document', '<String, dynamic>{}'),
        for (final member in shape.members) ..._documentMember(input, member, tracked),
        'return ${shape.hasColumns ? 'GLStore.flat(document)' : 'document'};',
      ]),
    ];
  }

  List<String> _documentMember(GLInputDefinition input, GLDocumentMember member, Set<String> tracked) {
    final field = member.field;
    final name = field.codeName == 'document' ? 'this.document' : field.codeName;
    final stored = toExpr(field.type, name, scope: storeScopeOf(member.target), context: input);
    final put = 'document[${serializer.stringLiteral(member.storedName)}] = $stored;';
    if (!field.type.nullable) return [put];
    return [
      _utils.ifStatement(condition: '$name != null', ifBlockStatements: [put]),
      if (tracked.contains(field.codeName))
        _utils.ifStatement(
            condition: "$name == null && $nullSet.contains('${field.codeName}')",
            ifBlockStatements: [
              for (final key in grammar.isColumns(member.target) ? grammar.columnKeysOf(member.target) : [member.storedName])
                'document[${serializer.stringLiteral(key)}] = null;'
            ]),
    ];
  }

  List<String> enumMethods(GLEnumDefinition def) {
    final unknown = def.unknownValue;
    return [
      _utils.createMethod(
        methodName: 'toJson',
        returnType: 'String',
        arguments: [],
        namedArguments: false,
        statements: [
          _utils.switchStatement(
            expression: 'this',
            cases: [
              ...def.values.map((val) => DartCaseStatement(caseValue: val.codeName, statement: 'return "${val.token}";')),
              if (unknown != null)
                DartCaseStatement(
                    caseValue: unknown.codeName, statement: 'throw StateError("${def.codeName}.${unknown.codeName} cannot be serialized");'),
            ],
          ),
        ],
      ),
      _utils.createMethod(
        methodName: 'fromJson',
        arguments: ['String value'],
        namedArguments: false,
        returnType: 'static ${def.codeName}',
        statements: [
          _utils.switchStatement(
            expression: 'value',
            cases: [
              ...def.values.map((val) => DartCaseStatement(caseValue: '"${val.token}"', statement: 'return ${def.codeName}.${val.codeName};')),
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
    ];
  }

  List<String> _enumStoreMethods(GLEnumDefinition def) {
    final unknown = def.unknownValue;
    if (unknown != null) def.addImport(_storeImport);
    return [
      _utils.createMethod(
        methodName: 'toStore',
        returnType: 'String',
        arguments: [],
        namedArguments: false,
        statements: [
          if (unknown != null)
            _utils.ifStatement(
              condition: 'this == ${def.codeName}.${unknown.codeName}',
              ifBlockStatements: ["throw const GLDbException('${def.codeName}.${unknown.codeName} cannot be serialized');"],
            ),
          'return toJson();',
        ],
      ),
      _utils.createMethod(
        methodName: 'fromStore',
        arguments: ['String value'],
        namedArguments: false,
        returnType: 'static ${def.codeName}',
        statements: [
          _utils.constDecl('result', 'fromJson(value)'),
          if (unknown != null)
            _utils.ifStatement(
              condition: 'result == ${def.codeName}.${unknown.codeName}',
              ifBlockStatements: ["throw GLDbException.decode('Unknown ${def.codeName} value in the stored document: \$value');"],
            ),
          'return result;',
        ],
      ),
    ];
  }

  /// The conversion members of an interface: the `toJson` declaration and the `fromJson` dispatching to its
  /// implementations.
  List<String> interfaceMethods(GLInterfaceDefinition interface) {
    final implementations = interface.getSerializableImplementations(serializer.mode);
    return [
      if (owner.emitsToJson(interface)) '$_json toJson();',
      if (owner.emitsFromJson(interface)) ...[
        if (interface.syntheticImplementation != null)
          syntheticInterfaceFromJson(interface)
        else if (implementations.isNotEmpty)
          _interfaceFromJson(interface.codeName, implementations),
      ],
    ];
  }

  String syntheticInterfaceFromJson(GLInterfaceDefinition interface) => _utils.createMethod(
      returnType: 'static ${interface.codeName}',
      methodName: 'fromJson',
      namedArguments: false,
      arguments: ['$_json json'],
      statements: ['return ${interface.syntheticImplementation!.codeName}.fromJson(json);']);

  String _interfaceFromJson(String token, Set<GLTypeDefinition> implementations) => _utils.createMethod(
        returnType: 'static $token',
        methodName: 'fromJson',
        namedArguments: false,
        arguments: ['$_json json'],
        statements: grammar.restDiscriminators.containsKey(token)
            ? _discriminatedFromJsonBody(token, implementations, grammar.restDiscriminators[token]!)
            : [
                "var typename = json['__typename'] as String;",
                _utils.switchStatement(
                  expression: 'typename',
                  cases: [
                    ...implementations.map((st) => DartCaseStatement(
                        caseValue: "'${st.derivedFromType?.tokenInfo.token ?? st.tokenInfo.token}'",
                        statement: 'return ${st.codeName}.fromJson(json);'))
                  ],
                  defaultStatements: ['throw ArgumentError("Invalid type \$typename. \$typename does not implement $token or not defined");'],
                ),
              ],
      );

  List<String> _discriminatedFromJsonBody(String token, Set<GLTypeDefinition> implementations, GLRestDiscriminator discriminator) {
    String typeName(GLTypeDefinition t) => t.derivedFromType?.tokenInfo.token ?? t.tokenInfo.token;
    final byTypename = _utils.switchStatement(
      expression: 'typename',
      cases: [
        for (final t in implementations) DartCaseStatement(caseValue: "'${typeName(t)}'", statement: 'return ${t.codeName}.fromJson(json);'),
      ],
    );
    final byValue = _utils.switchStatement(
      expression: 'discriminator',
      cases: [
        for (final t in implementations)
          DartCaseStatement(
              caseValue: "'${discriminator.valueByType[typeName(t)] ?? typeName(t)}'", statement: 'return ${t.codeName}.fromJson(json);'),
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

  /// The `fromJson` of an error type: the wire fields, then the message of the failure.
  String errorFromMethod(GLTypeDefinition type, List<GLField> fields) {
    final codeName = type.codeName;
    return _utils.createMethod(
      returnType: 'static $codeName',
      methodName: 'fromJson',
      namedArguments: false,
      arguments: ['$_json json', "{String message = ''}"],
      statements: [
        'return $codeName(',
        ...[...fields.map((f) => fieldFromJson(f)), 'message: message'].map((e) => '$e,'.ident()),
        ');',
      ],
    );
  }
}
