import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_interface_definition.dart';
import 'package:graphlink/src/model/gl_token.dart';
import 'package:graphlink/src/model/gl_token_with_fields.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/scalar_codec.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_geo_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_validation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_null_presence_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/python_code_gen_utils.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:graphlink/src/serializers/json_codec.dart';
import 'package:graphlink/src/serializers/python/python_serializer.dart';

const _dict = 'Dict[str, Any]';

const _plainTypeChecks = {'int': 'expect_int', 'float': 'expect_float', 'bool': 'expect_bool'};

const _storedTypeChecks = {'str': 'expect_str'};

const _jsonTypeChecks = {
  'String': 'expect_str',
  'Int': 'expect_int',
  'Double': 'expect_float',
  'Bool': 'expect_bool',
  'Map': 'expect_dict',
  'List': 'expect_list',
};

/// The Python conversion methods of types, inputs, enums and interfaces, in the wire form (`to_json` / `from_json`)
/// and in the store form (`to_store` / `from_store`).
class PythonJsonCodec extends GLJsonCodec {
  final PythonSerializer serializer;

  PythonJsonCodec(this.serializer) : super(serializer);

  PythonCodeGenUtils get _utils => serializer.codeGenUtils;

  String _literal(String value) => serializer.pythonStringLiteral(value);

  bool _checksValues(GLCodecScope scope) => scope.checkPath != null && grammar.mode == CodeGenerationMode.client;

  /// A whole number stored as a double reads as an integer, as data written by other programs has it.
  String _checked(GLCodecScope scope, String check, String json) =>
      'graph_link_json.${scope.storing && check == 'expect_int' ? 'expect_stored_int' : check}($json, ${_literal(scope.checkPath!)})';

  @override
  String columnsRead(bool nullable, String map, String prefix) =>
      'GLStore.${nullable ? 'columns_or_null' : 'columns'}($map, ${_literal(prefix)})';

  @override
  String readTagged(GLStoreTag tag, String json, {String? checkPath}) =>
      checkPath == null ? 'GLStore.read_${tag.write}($json)' : 'GLStore.read_${tag.write}($json, ${_literal(checkPath)})';

  @override
  String listToJson(GLType list, String value, String element, String body, GLImportSink? context) {
    if (body == element) return value;
    return _utils.nullSafe(value, _utils.listComprehension(expression: body, variable: element, iterable: value), list.nullable);
  }

  @override
  String listFromJson(GLCodecScope scope, GLType list, String json, String element, String body, GLImportSink? context) {
    final source = scope.storing && _checksValues(scope) ? _checked(scope, 'expect_list', json) : json;
    if (body == element) {
      return source == json ? json : _utils.nullSafe(json, source, list.nullable);
    }
    return _utils.nullSafe(
      json,
      _utils.listComprehension(expression: body, variable: element, iterable: source),
      list.nullable,
    );
  }

  @override
  String modelToJson(GLCodecScope scope, GLType type, String value) {
    if (carriesSourceFor(scope, type)) return 'attach_source($value)';
    return _utils.nullSafe(value, '$value.${scope.storing ? 'to_store' : 'to_json'}()', type.nullable);
  }

  @override
  String enumFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) {
    // `_missing_` maps anything unknown to the fallback, `None` included.
    final value = _checksValues(scope) ? _checked(scope, 'expect_str', json) : json;
    return _utils.nullSafe(json, '${serializer.resolveCodeName(type.token)}.${scope.storing ? 'from_store' : 'from_json'}($value)', type.nullable);
  }

  @override
  String modelFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) {
    final document = scope.storing && _checksValues(scope) ? _checked(scope, 'expect_dict', json) : json;
    return _utils.nullSafe(json, '${serializer.resolveCodeName(type.token)}.${scope.storing ? 'from_store' : 'from_json'}($document)', type.nullable);
  }

  @override
  String plainFromJson(GLCodecScope scope, GLType type, String json, {GLImportSink? context}) {
    // Pydantic would coerce "5" or "yes".
    final plain = serializer.typeMap[type.token];
    final check = _checksValues(scope) ? _plainTypeChecks[plain] ?? (scope.storing ? _storedTypeChecks[plain] : null) : null;
    if (check != null) return _utils.nullSafe(json, _checked(scope, check, json), type.nullable);
    return type.token == 'Float' ? _utils.nullSafe(json, 'float($json)', type.nullable) : json;
  }

  @override
  String scalarFromJson(GLCodecScope scope, GLScalarCodec codec, String json, {required bool nullable, GLImportSink? context}) {
    final check = _jsonTypeChecks[codec.jsonType];
    final source = check != null && codec.canDecode && scope.checkPath != null ? _checked(scope, check, json) : json;
    return _utils.nullSafe(json, codec.decode(source), nullable);
  }

  @override
  String scalarToJson(GLScalarCodec codec, String value, {required bool nullable}) =>
      _utils.nullSafe(value, codec.encode(value), nullable);

  /// [fromExpr] of a response value: [path] names it in the message of a value a client refuses.
  String checkedFromExpr(GLType type, String json, String path, {GLCodecScope scope = const GLCodecScope(), GLImportSink? context}) =>
      fromExpr(type, json, scope: scope.checking(path), context: context);

  String _entry(GLCodecScope scope, GLField f) =>
      '${_literal(wireKeyOf(scope, f))}: ${toExpr(f.type, 'self.${f.codeName}', scope: forField(scope, f))}';

  String _unpackWhen(String condition, String entries) =>
      '**(${_utils.ternaryOp(condition: condition, positiveStatement: '{$entries}', negativeStatement: '{}')})';

  List<String> _entries(GLCodecScope scope, GLField f, bool tracked) {
    final entry = _entry(scope, f);
    if (!tracked) return [entry];
    final name = 'self.${f.codeName}';
    final given = '"${f.codeName}" in self.model_fields_set';
    if (!storesColumns(scope, f)) return [_unpackWhen('$name is not None or $given', entry)];
    return [
      _unpackWhen('$name is not None', entry),
      _unpackWhen('$name is None and $given', grammar.columnKeysOf(f).map((key) => '${_literal(key)}: None').join(', ')),
    ];
  }

  String toMethod(List<GLField> fields,
      {String? typename, bool omitNulls = false, Set<String> tracked = const {}, GLCodecScope scope = const GLCodecScope()}) {
    final entries = [
      if (typename != null) '"__typename": ${_literal(typename)}',
      for (final f in fields) ..._entries(scope, f, tracked.contains(f.codeName)),
    ];
    final body = entries.isEmpty ? '' : '\n${entries.join(',\n').identPy()}\n';
    final dict = omitNulls
        ? 'return {k: v for k, v in {$body}.items() if v is not None}'
        : 'return ${flattenColumns(scope, '{$body}', fields)}';
    return _utils.createMethod(
      methodName: scope.storing ? 'to_store' : 'to_json',
      arguments: ['self'],
      returnType: _dict,
      statements: [dict],
    );
  }

  String _argument(GLCodecScope scope, GLField f, String owner, bool tracked) {
    final read = checkedFromExpr(f.type, _jsonAccess(scope, f, tracked), '$owner.${f.name.token}', scope: forField(scope, f));
    if (!tracked) return '${f.codeName}=$read';
    final present = storesColumns(scope, f)
        ? 'GLStore.has_prefix(json, ${_literal(grammar.columnsPrefixOf(f)!)})'
        : '${_literal(wireKeyOf(scope, f))} in json';
    return _unpackWhen(present, '${_literal(f.codeName)}: $read');
  }

  String fromMethod(GLTokenWithFields def, List<GLField> fields,
      {List<String> dispatch = const [], Set<String> tracked = const {}, GLCodecScope scope = const GLCodecScope()}) {
    final name = serializer.resolveCodeName(def.token);
    final args = fields.map((f) => _argument(scope, f, name, tracked.contains(f.codeName))).toList();
    return _utils.createMethod(
      decorators: ['@classmethod'],
      methodName: scope.storing ? 'from_store' : 'from_json',
      arguments: ['cls', 'json: $_dict'],
      returnType: '"$name"',
      statements: [
        ..._lazyImports(def, fields),
        ...dispatch,
        ..._requiredKeyCheck(scope, def, fields),
        args.isEmpty ? 'return cls()' : 'return cls(\n${args.join(',\n').identPy()}\n)',
      ],
    );
  }

  List<String> _requiredKeyCheck(GLCodecScope scope, GLTokenWithFields def, List<GLField> fields) {
    final token = serializer.resolveCodeName(def.token);
    return [
      for (final field in fields)
        if (field.initialValue == null && !field.type.nullable && !storesColumns(scope, field))
          _utils.ifStatement(
            condition: 'json.get(${_literal(wireKeyOf(scope, field))}) is None',
            ifBlockStatements: [
              scope.storing
                  ? "raise GLDbException('$token.${field.name.token} is missing or null in the stored document', kind=GLDbErrorKind.DECODE)"
                  : "raise ValueError('$token.${field.name.token} is missing or null in the response')",
            ],
          ),
    ];
  }

  String _jsonAccess(GLCodecScope scope, GLField f, bool tracked) {
    if (storesColumns(scope, f)) return storedValueOf(scope, f, 'json', (key) => key);
    final key = _literal(wireKeyOf(scope, f));
    if (tracked) return 'json[$key]';
    if (f.initialValue != null) return 'json.get($key, ${serializer.serializeDefaultLiteral(f.type, f.initialValue)})';
    return f.type.nullable ? 'json.get($key)' : 'json[$key]';
  }

  List<String> _lazyImports(GLTokenWithFields def, List<GLField> fields) {
    final tokens = <String>{
      for (final f in fields)
        if (f.type.token != def.token && grammar.isProjectableType(f.type.token) && !grammar.isEnum(f.type.token)) f.type.token,
    };
    return [
      for (final t in tokens)
        if (grammar.getTokenByKey(t) != null) serializer.serializeImportToken(grammar.getTokenByKey(t)!),
    ];
  }

  /// The conversion methods a type or input carries, each after a blank line: its wire methods, then the ones of the
  /// store. [fields] is what the wire methods cover.
  List<String> methodsOf(GLTokenWithFields def, {List<GLField>? fields}) {
    final covered = fields ?? def.getSerializableFields(grammar.mode);
    const store = GLCodecScope.store();
    final tracked = grammar.nullTrackedFields(def).map((f) => f.codeName).toSet();
    return [
      if (owner.emitsToJson(def))
        ...[
          '',
          toMethod(covered,
              typename: def is GLTypeDefinition ? def.jsonTypeName : null,
              omitNulls: def is GLInputDefinition && def.isOneOf,
              tracked: tracked)
        ],
      if (owner.emitsFromJson(def)) ...['', fromMethod(def, covered, tracked: tracked)],
      ..._storeMethodsOf(def, covered, store, tracked),
    ];
  }

  List<String> _storeMethodsOf(GLTokenWithFields def, List<GLField> covered, GLCodecScope store, Set<String> tracked) {
    switch (storeKindOf(def)) {
      case GLStoreKind.entity:
        return [
          '',
          toMethod(covered.where((f) => !grammar.isResolved(f)).toList(), tracked: tracked, scope: store),
          '',
          fromMethod(def, covered, tracked: tracked, scope: store),
        ];
      case GLStoreKind.geo:
        final coordinates = (def as GLTypeDefinition).fields.single;
        return ['', _geoToStore(coordinates, grammar.geoJsonTypeName(grammar.geoKindOfType(def)!)), '', fromMethod(def, [coordinates], scope: store)];
      case GLStoreKind.document:
        return documentMethods(def as GLInputDefinition, tracked);
      case GLStoreKind.none:
        return const [];
    }
  }

  String _geoToStore(GLField coordinates, String typeName) {
    final entries = [
      '"type": ${_literal(typeName)}',
      _entry(const GLCodecScope.store(), coordinates),
    ];
    return _utils.createMethod(
      methodName: 'to_store',
      arguments: ['self'],
      returnType: _dict,
      statements: ['return {\n${entries.join(',\n').identPy()}\n}'],
    );
  }

  /// `to_store` of an input an insert takes; empty for the other inputs. A null member is left out of the document.
  List<String> documentMethods(GLInputDefinition input, [Set<String> tracked = const {}]) {
    final shape = grammar.documentShapes[input];
    if (shape == null) return const [];
    return [
      '',
      _utils.createMethod(methodName: 'to_store', arguments: ['self'], returnType: _dict, statements: [
        'document: $_dict = {}',
        for (final member in shape.members) ..._documentMember(input, member, tracked),
        'return ${shape.hasColumns ? 'GLStore.flat(document)' : 'document'}',
      ]),
    ];
  }

  List<String> _documentMember(GLInputDefinition input, GLDocumentMember member, Set<String> tracked) {
    final name = 'self.${member.field.codeName}';
    final stored = toExpr(member.field.type, name, scope: storeScopeOf(member.target), context: input);
    final put = 'document[${_literal(member.storedName)}] = $stored';
    if (!member.field.type.nullable) return [put];
    return [
      _utils.ifStatement(condition: '$name is not None', ifBlockStatements: [put]),
      if (tracked.contains(member.field.codeName))
        _utils.ifStatement(condition: '$name is None and "${member.field.codeName}" in self.model_fields_set', ifBlockStatements: [
          for (final key in grammar.isColumns(member.target) ? grammar.columnKeysOf(member.target) : [member.storedName])
            'document[${_literal(key)}] = None'
        ]),
    ];
  }

  /// The methods of an enum: its wire form, and its store form when the store holds it.
  List<String> enumMethods(GLEnumDefinition def) {
    final unknown = def.unknownValue;
    final toJson = _utils.createMethod(
      methodName: 'to_json',
      arguments: ['self'],
      returnType: 'str',
      statements: [
        if (unknown != null)
          _utils.ifStatement(
            condition: 'self is ${def.codeName}.${unknown.codeName}',
            ifBlockStatements: ['raise ValueError("${def.codeName}.${unknown.codeName} cannot be serialized")'],
          ),
        'return self.value',
      ],
    );
    final fromJson = _utils.createMethod(
      decorators: ['@classmethod'],
      methodName: 'from_json',
      arguments: ['cls', 'value: str'],
      returnType: '"${def.codeName}"',
      statements: ['return cls(value)'],
    );
    final missing = unknown == null
        ? null
        : _utils.createMethod(
            decorators: ['@classmethod'],
            methodName: '_missing_',
            arguments: ['cls', 'value: object'],
            returnType: '"${def.codeName}"',
            statements: ['return cls.${unknown.codeName}'],
          );
    return [
      '',
      toJson,
      '',
      fromJson,
      if (missing != null) ...['', missing],
      if (grammar.hasStoreForm(def)) ..._enumStoreMethods(def),
    ];
  }

  List<String> _enumStoreMethods(GLEnumDefinition def) {
    final unknown = def.unknownValue;
    return [
      '',
      _utils.createMethod(methodName: 'to_store', arguments: ['self'], returnType: 'str', statements: [
        if (unknown != null)
          _utils.ifStatement(
            condition: 'self is ${def.codeName}.${unknown.codeName}',
            ifBlockStatements: ['raise GLDbException("${def.codeName}.${unknown.codeName} cannot be serialized")'],
          ),
        'return self.to_json()',
      ]),
      '',
      _utils.createMethod(
        decorators: ['@classmethod'],
        methodName: 'from_store',
        arguments: ['cls', 'value: str'],
        returnType: '"${def.codeName}"',
        statements: [
          'result = cls.from_json(value)',
          if (unknown != null)
            _utils.ifStatement(
              condition: 'result is cls.${unknown.codeName}',
              ifBlockStatements: ['raise GLDbException(f"Unknown ${def.codeName} value in the stored document: {value}", kind=GLDbErrorKind.DECODE)'],
            ),
          'return result',
        ],
      ),
    ];
  }

  /// The conversion methods of an interface class, each after a blank line: `to_json`, and the `from_json`
  /// dispatching to its implementations.
  List<String> interfaceMethods(GLInterfaceDefinition interface) {
    final fields = interface.getSerializableFields(grammar.mode);
    final implementations = interface.getSerializableImplementations(serializer.mode);
    final name = interface.codeName;
    final discriminator = grammar.restDiscriminators[interface.token];
    return [
      if (owner.emitsToJson(interface)) ...['', toMethod(fields)],
      if (owner.emitsFromJson(interface)) ...[
        '',
        if (implementations.isNotEmpty && interface.syntheticImplementation != null)
          syntheticInterfaceFromJson(interface)
        else
          fromMethod(interface, fields,
              dispatch: implementations.isEmpty ? const [] : _dispatch(name, _resolverName(name), _discriminatorResolverName(name), discriminator)),
      ],
    ];
  }

  String _resolverName(String name) => '_${name.toSnakeCase()}_implementations';

  String _discriminatorResolverName(String name) => '_${name.toSnakeCase()}_by_discriminator';

  /// The module functions an interface's `from_json` reads its implementations from.
  List<String> interfaceResolvers(GLInterfaceDefinition interface) {
    final implementations = interface.getSerializableImplementations(serializer.mode);
    if (!owner.emitsFromJson(interface) || implementations.isEmpty || interface.syntheticImplementation != null) return const [];
    final name = interface.codeName;
    final discriminator = grammar.restDiscriminators[interface.token];
    String importOf(GLTypeDefinition impl) => 'from ..${serializer.subdirFor(impl)}.${serializer.moduleNameFor(impl)} import ${impl.codeName}';
    return [
      _utils.createMethod(
        methodName: _resolverName(name),
        returnType: 'Dict[str, Any]',
        statements: [
          ...implementations.map(importOf),
          'return {${implementations.map((impl) => '"${impl.derivedFromType?.tokenInfo.token ?? impl.tokenInfo.token}": ${impl.codeName}').join(', ')}}',
        ],
      ),
      if (discriminator != null)
        _utils.createMethod(
          methodName: _discriminatorResolverName(name),
          returnType: 'Dict[Any, Any]',
          statements: [
            ...implementations.map(importOf),
            'return {${implementations.map((impl) {
              final typeName = impl.derivedFromType?.tokenInfo.token ?? impl.tokenInfo.token;
              return '${_literal(discriminator.valueByType[typeName] ?? typeName)}: ${impl.codeName}';
            }).join(', ')}}',
          ],
        ),
    ];
  }

  String syntheticInterfaceFromJson(GLInterfaceDefinition interface) {
    final impl = interface.syntheticImplementation!;
    return fromMethod(
      interface,
      interface.getSerializableFields(grammar.mode),
      dispatch: [
        _utils.ifStatement(
          condition: 'cls is ${interface.codeName}',
          ifBlockStatements: [
            'from ..${serializer.subdirFor(impl)}.${serializer.moduleNameFor(impl)} import ${impl.codeName}',
            'return ${impl.codeName}.from_json(json)',
          ],
        ),
      ],
    );
  }

  List<String> _dispatch(String name, String resolver, String discriminatorResolver, dynamic discriminator) {
    if (discriminator == null) {
      return [
        _utils.ifStatement(
          condition: 'cls is $name and "__typename" in json',
          ifBlockStatements: _typenameDispatch(name, resolver),
        ),
      ];
    }
    return [
      _utils.ifStatement(
        condition: 'cls is $name',
        ifBlockStatements: [
          _utils.ifStatement(
            condition: '"__typename" in json',
            ifBlockStatements: _typenameDispatch(name, resolver),
          ),
          _utils.constDecl('discriminator', 'json.get(${_literal(discriminator.field)})'),
          _utils.constDecl('target', '$discriminatorResolver().get(discriminator)'),
          _utils.ifStatement(
            condition: 'target is None',
            ifBlockStatements: [
              'raise ValueError(f"Cannot decode $name: unknown or missing \\"${discriminator.field}\\" value ({discriminator})")',
            ],
          ),
          'return target.from_json(json)',
        ],
      ),
    ];
  }

  List<String> _typenameDispatch(String name, String resolver) => [
        _utils.constDecl('typename', 'json["__typename"]'),
        _utils.constDecl('target', '$resolver().get(typename)'),
        _utils.ifStatement(
          condition: 'target is None',
          ifBlockStatements: [
            'raise ValueError(f"Invalid type {typename}. {typename} does not implement $name or not defined")',
          ],
        ),
        'return target.from_json(json)',
      ];

  /// The `from_json` of an error type: the wire fields, then the message of the failure.
  String errorFromMethod(GLTypeDefinition type, List<GLField> fields) {
    final name = type.codeName;
    final args = [
      ...fields.map((f) => '${f.codeName}=${checkedFromExpr(f.type, _jsonAccess(const GLCodecScope(), f, false), '$name.${f.name.token}')}'),
      'message=message',
    ];
    return _utils.createMethod(
      decorators: ['@classmethod'],
      methodName: 'from_json',
      arguments: ['cls', 'json: $_dict', 'message: str = ""'],
      returnType: '"$name"',
      statements: [
        ..._requiredKeyCheck(const GLCodecScope(), type, fields),
        'return cls(\n${args.join(',\n').identPy()}\n)',
      ],
    );
  }

  /// The `to_json` of an error type a server writes.
  String errorToMethod(List<GLField> fields) => _utils.createMethod(
        methodName: 'to_json',
        arguments: ['self'],
        returnType: _dict,
        statements: ['return {${fields.map((f) => '"${f.name.token}": ${toExpr(f.type, 'self.${f.codeName}')}').join(', ')}}'],
      );
}
