import 'package:graphlink/src/code_gen_utils.dart';
import 'package:graphlink/src/kotlin_code_gen_utils.dart';
import 'package:graphlink/src/model/gl_argument.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_store_dialect.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_geo_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_native_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_sort_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/serializers/kotlin/kotlin_data_resolver_serializer.dart';
import 'package:graphlink/src/serializers/kotlin/kotlin_imports.dart';
import 'package:graphlink/src/serializers/kotlin/kotlin_serializer.dart';

const _map = 'Map<String, Any?>';
const _tagFunction = '(Any?) -> Any?';

/// The Kotlin of the database client: the same members and commands as the Java one, with `suspend` methods.
class KotlinDataSerializer {
  final KotlinSerializer serializer;

  KotlinDataSerializer(this.serializer);

  GLParser get grammar => serializer.grammar;

  String get _package => serializer.importPrefix;

  KotlinCodeGenUtils get _utils => serializer.codeGenUtils;

  String _either(String condition, String yes, String no) =>
      _utils.ternaryOp(condition: condition, positiveStatement: yes, negativeStatement: no);

  String _literal(String value) => serializer.stringLiteral(value);

  /// The stored key `prefix` followed by [name], then by the value of [then] when it is given.
  String _prefixed(String name, {String? then}) {
    final quoted = _literal(name);
    return _utils.interpolate([
      const Interpolation('prefix', isText: true),
      quoted.substring(1, quoted.length - 1),
      if (then != null) Interpolation(then, isText: true),
    ]);
  }

  /// Qualified, so a field named like a local of the generated method (`query`, `prefix`, `update`) is not shadowed.
  String _memberRef(GLField field) => 'this.${field.codeName}';

  /// The methods the plain input path adds to [input]: what a filter, a patch or a document stores.
  List<String> inputMethods(GLInputDefinition input) {
    switch (grammar.dataInputKindOf(input)) {
      case GLDataInputKind.filter:
        _filterImports(input);
        return _filterToStore(input);
      case GLDataInputKind.comparison:
        _filterImports(input);
        return [_comparisonToStore(input)];
      case GLDataInputKind.geoComparison:
        _filterImports(input);
        return [_geoComparisonToStore(input)];
      case GLDataInputKind.geoCompanion:
        _filterImports(input);
        return [_geoCompanion(input)];
      case GLDataInputKind.patch:
      case GLDataInputKind.update:
      case GLDataInputKind.edit:
        input.addImport('$_package.client.GLUpdate');
        return _patchMethods(input);
      case null:
        return documentMethods(input);
    }
  }

  void _filterImports(GLInputDefinition input) {
    input.addImport('$_package.client.GLQuery');
    input.addImport('$_package.client.GLDbException');
  }

  List<String> _filterToStore(GLInputDefinition input) => [
        _utils.createMethod(returnType: _map, methodName: 'toStore', statements: [
          _utils.constDecl('query', 'GLQuery()'),
          'writeTo(query, "")',
          'return query.toMap()',
        ]),
        _utils.createMethod(methodName: 'writeTo', arguments: ['query: GLQuery', 'prefix: String'], statements: [
          for (final f in input.fields)
            if (grammar.filterMemberOf(f)!.kind != GLFilterMemberKind.operators) _write(input, f),
        ]),
      ];

  String _write(GLInputDefinition input, GLField field) {
    final member = grammar.filterMemberOf(field)!;
    final dialect = grammar.store.dialect;
    final name = _memberRef(field);
    final key = _prefixed(member.storedName ?? '');
    switch (member.kind) {
      case GLFilterMemberKind.equality:
        final operators = input.fields
            .where((f) =>
                grammar.filterMemberOf(f)!.kind == GLFilterMemberKind.operators &&
                grammar.filterMemberOf(f)!.entityField == member.entityField)
            .toList();
        final entityField = member.entityField!;
        final value = _stored(input, entityField, field.type, name);
        if (operators.isEmpty) return 'query.field($key, $value, null)';
        final other = _memberRef(operators.single);
        if (grammar.isGeoValueField(entityField)) {
          return 'query.field($key, ${_either('$other != null', 'null', value)}, $other?.toStore())';
        }
        return 'query.field($key, $value, $other?.toStore(${_tagger(input, entityField)}))';
      case GLFilterMemberKind.nested:
        final nested = member.elementMatch
            ? 'query.elementMatch($key, ${_literal(dialect.elementMatch)}, $name.toStore())'
            : '$name.writeTo(query, ${_prefixed(grammar.nestedStoredPrefixOf(member.entityField!))})';
        return _utils.ifStatement(condition: '$name != null', ifBlockStatements: [nested]);
      case GLFilterMemberKind.and:
      case GLFilterMemberKind.or:
        final method = member.kind == GLFilterMemberKind.and ? 'and' : 'or';
        return _utils.ifStatement(condition: '$name != null', ifBlockStatements: [
          'query.$method(${KotlinCodeGenUtils.mapCall(receiver: name, param: 'filter', body: _childQuery('filter'))})',
        ]);
      case GLFilterMemberKind.not:
        return _utils.ifStatement(condition: '$name != null', ifBlockStatements: ['query.not(${_childQuery(name)})']);
      case GLFilterMemberKind.operators:
        throw StateError('written with its equality member');
    }
  }

  String _childQuery(String filter) => 'GLQuery().also { child -> $filter.writeTo(child, prefix) }.toMap()';

  String _comparisonToStore(GLInputDefinition input) =>
      _utils.createMethod(returnType: '$_map?', methodName: 'toStore', arguments: ['tag: $_tagFunction'], statements: [
        _utils.constDecl('operators', 'LinkedHashMap<String, Any?>()'),
        for (final f in input.fields) ..._requirement(input, f),
        for (final f in input.fields) _operator(input, f),
        'return ${_either('operators.isEmpty()', 'null', 'operators')}',
      ]);

  String _geoComparisonToStore(GLInputDefinition input) =>
      _utils.createMethod(returnType: '$_map?', methodName: 'toStore', statements: [
        _utils.constDecl('operators', 'LinkedHashMap<String, Any?>()'),
        for (final f in input.fields) _geoOperatorMerge(f),
        'return ${_either('operators.isEmpty()', 'null', 'operators')}',
      ]);

  String _geoOperatorMerge(GLField field) => _utils.ifStatement(
      condition: '${_memberRef(field)} != null',
      ifBlockStatements: ['operators.putAll(${_memberRef(field)}.toStore())']);

  String _geoCompanion(GLInputDefinition input) =>
      _utils.createMethod(returnType: _map, methodName: 'toStore',
          statements: _geoFragment(input, grammar.geoCompanionOperatorOf(input)!));

  String _geoOperand(GLInputDefinition input, GLField field) => _stored(input, field, field.type, _memberRef(field));

  List<String> _geoFragment(GLInputDefinition input, GLGeoFilterOperator operator) {
    final dialect = grammar.store.dialect;
    final key = _literal(dialect.geoOperatorKey(operator));
    final shape = dialect.geoWithinShape(operator);
    final fields = input.fields.toList();
    if (shape == null && grammar.isGeoJsonCompanion(input)) {
      return [
        _utils.constDecl('geometry', 'LinkedHashMap<String, Any?>()'),
        'geometry[${_literal(r'$geometry')}] = ${_geoOperand(input, fields.first)}',
        for (final f in fields.skip(1))
          _utils.ifStatement(
              condition: '${_memberRef(f)} != null',
              ifBlockStatements: ['geometry[${_literal('\$${f.name.token}')}] = ${_geoOperand(input, f)}']),
        'return mapOf($key to geometry)',
      ];
    }
    if (shape == null) {
      return [
        _utils.constDecl('operators', 'LinkedHashMap<String, Any?>()'),
        'operators[$key] = ${_geoOperand(input, fields.first)}',
        for (final f in fields.skip(1))
          _utils.ifStatement(
              condition: '${_memberRef(f)} != null',
              ifBlockStatements: ['operators[${_literal('\$${f.name.token}')}] = ${_geoOperand(input, f)}']),
        'return operators',
      ];
    }
    final value = fields.length == 1
        ? _geoOperand(input, fields.single)
        : 'listOf(${fields.map((f) => _geoOperand(input, f)).join(', ')})';
    return ['return mapOf($key to mapOf(${_literal(shape)} to $value))'];
  }

  List<String> _requirement(GLInputDefinition input, GLField field) {
    final needed = grammar.requiredMemberOf(input, field);
    if (needed == null) return const [];
    return [
      _utils.ifStatement(
          condition: '${_memberRef(field)} != null && ${_memberRef(needed)} == null',
          ifBlockStatements: ['throw GLDbException(${_literal('${field.name.token} needs ${needed.name.token}')})'])
    ];
  }

  String _tagged(GLInputDefinition input, GLType of, String source) =>
      'tag(${serializer.inStoreForm(() => serializer.toJsonExpr(of, source, context: input))})';

  String _encodedList(GLListType type, String name, String Function(GLType of, String source) encode) =>
      'GLQuery.list($name) ${KotlinCodeGenUtils.lambda(encode(type.type, 'element'), param: 'element')}';

  String _operator(GLInputDefinition input, GLField field) {
    final operator = grammar.filterOperatorOf(field)!;
    final name = _memberRef(field);
    final type = field.type;
    final String value;
    var key = _literal(operator == GLFilterOperator.isNull ? grammar.store.dialect.isNullKey : grammar.store.dialect.filterOperator(operator));
    switch (operator) {
      case GLFilterOperator.isNull:
        value = _utils.ternaryOp(
            condition: name,
            positiveStatement: 'mapOf(${_literal(grammar.store.dialect.isNullCondition(true).keys.single)} to null)',
            negativeStatement: 'mapOf(${_literal(grammar.store.dialect.isNullCondition(false).keys.single)} to null)');
        break;
      case GLFilterOperator.size:
      case GLFilterOperator.regex:
      case GLFilterOperator.regexOptions:
        value = name;
        break;
      default:
        String tagged(GLType of, String source) => _tagged(input, of, source);
        value = type is GLListType ? _encodedList(type, name, tagged) : tagged(type, name);
    }
    return _utils.ifStatement(
        condition: '$name != null',
        ifBlockStatements: ['operators[$key] = $value']);
  }

  /// `toStore` of an input an insert takes; empty for the other inputs. A null member is left out of the document.
  List<String> documentMethods(GLInputDefinition input) {
    final shape = grammar.documentShapes[input];
    if (shape == null) return const [];
    if (shape.hasColumns || shape.members.any((m) => grammar.storeTagOf(m.target) != null)) {
      input.addImport('$_package.client.GLStore');
    }
    return [
      _utils.createMethod(returnType: _map, methodName: 'toStore', statements: [
        _utils.constDecl('document', 'LinkedHashMap<String, Any?>()'),
        for (final member in shape.members) _documentMember(input, member),
        'return ${shape.hasColumns ? 'GLStore.flat(document)' : 'document'}',
      ]),
    ];
  }

  String _documentMember(GLInputDefinition input, GLDocumentMember member) {
    final name = _memberRef(member.field);
    final put = 'document[${_literal(member.storedName)}] = ${_stored(input, member.target, member.field.type, name)}';
    if (!member.field.type.nullable) return put;
    return _utils.ifStatement(condition: '$name != null', ifBlockStatements: [put]);
  }

  /// [value], of type [type], as [entityField] stores it.
  String _stored(GLInputDefinition context, GLField entityField, GLType type, String value) {
    if (grammar.storeTagOf(entityField) != null) context.addImport('$_package.client.GLStore');
    return serializer.inStoreForm(
        () => serializer.forField(entityField, () => serializer.toJsonExpr(type, value, context: context)));
  }

  String _tagger(GLInputDefinition input, GLField entityField) {
    final tag = grammar.storeTagOf(entityField);
    if (tag == null) return '{ value -> value }';
    input.addImport('$_package.client.GLStore');
    return 'GLStore::${tag.write}';
  }

  List<String> _patchMethods(GLInputDefinition input) {
    switch (grammar.dataInputKindOf(input)!) {
      case GLDataInputKind.edit:
        return [_writeEdit()];
      case GLDataInputKind.update:
        return [_writeUpdate(input)];
      default:
        return [
          _utils.createMethod(returnType: _map, methodName: 'toStore', statements: [
            _utils.constDecl('update', 'GLUpdate()'),
            'writeTo(update, "")',
            'return update.toMap()',
          ]),
          _utils.createMethod(
              methodName: 'writeTo',
              arguments: ['update: GLUpdate', 'prefix: String'],
              statements: [for (final f in input.fields) _patchMember(input, f)]),
        ];
    }
  }

  String _patchMember(GLInputDefinition input, GLField field) {
    final member = grammar.patchMemberOf(field)!;
    final name = _memberRef(field);
    final key = _prefixed(member.storedName);
    final set = _literal(grammar.store.dialect.setOperator);
    final nestedName = grammar.nestedStoredPrefixOf(member.entityField);
    final nested = _prefixed(nestedName);
    final String statement;
    switch (member.kind) {
      case GLPatchMemberKind.set:
        statement = 'update.add($set, $key, ${_stored(input, member.entityField, field.type, name)})';
        break;
      case GLPatchMemberKind.update:
        statement = '$name.writeTo(update, $key, ${_tagger(input, member.entityField)})';
        break;
      case GLPatchMemberKind.nested:
        statement = '$name.writeTo(update, $nested)';
        break;
      case GLPatchMemberKind.replace:
        statement = member.columnKeys.isEmpty
            ? 'update.add($set, $key, ${_stored(input, member.entityField, field.type, name)})'
            : 'update.replace($set, ${_literal(_unsetOperator())}, $nested, $name.toStore(), ${_keys(member)})';
        break;
      case GLPatchMemberKind.unset:
        statement = member.columnKeys.isEmpty
            ? '$name.writeTo(update, $key, ${_tagger(input, member.entityField)})'
            : _utils.forEachLoop(
                variable: 'column',
                iterable: _keys(member),
                statements: ['$name.writeTo(update, ${_prefixed(nestedName, then: 'column')}, ${_tagger(input, member.entityField)})']);
        break;
    }
    return _utils.ifStatement(condition: '$name != null', ifBlockStatements: [statement]);
  }

  String _unsetOperator() => grammar.store.dialect.updateTerm(GLPatchOperator.unset).name;

  String _keys(GLPatchMember member) => 'listOf(${member.columnKeys.map(_literal).join(', ')})';

  String _writeEdit() => _utils.createMethod(
      methodName: 'writeTo',
      arguments: ['update: GLUpdate', 'key: String'],
      statements: ['update.edit(key, this.filter.toStore()) { prefix -> this.patch.writeTo(update, prefix) }']);

  String _writeUpdate(GLInputDefinition input) => _utils.createMethod(
      methodName: 'writeTo',
      arguments: ['update: GLUpdate', 'key: String', 'tag: $_tagFunction'],
      statements: [for (final f in input.fields) _updateOperator(input, f)]);

  String _updateOperator(GLInputDefinition input, GLField field) {
    final operator = grammar.patchOperatorOf(field)!;
    if (operator.isElementEdit) {
      final member = _memberRef(field);
      return _utils.ifStatement(condition: '$member != null', ifBlockStatements: [
        if (grammar.optionalListUpdates.contains(input)) 'update.requireList(key)',
        operator == GLPatchOperator.update
            ? '$member.writeTo(update, key)'
            : 'update.editAll(key) { prefix -> $member.writeTo(update, prefix) }'
      ]);
    }
    final term = grammar.store.dialect.updateTerm(operator);
    final name = _memberRef(field);
    final type = field.type;
    var condition = '$name != null';
    final String value;
    switch (operator) {
      case GLPatchOperator.unset:
        condition = '$name == true';
        value = '""';
        break;
      case GLPatchOperator.pop:
        value = '$name.value';
        break;
      default:
        final document = grammar.inputs.containsKey(type.firstType.token);
        String stored(GLType of, String source) => document ? 'tag($source.toStore())' : _tagged(input, of, source);
        value = type is GLListType ? _encodedList(type, name, stored) : stored(type, name);
    }
    if (type is GLListType) input.addImport('$_package.client.GLQuery');
    final method = term.each ? 'addEach' : 'add';
    return _utils.ifStatement(condition: condition, ifBlockStatements: ['update.$method(${_literal(term.name)}, key, $value)']);
  }

  /// The sort field enums carry their stored path, the sort direction and pop position enums the value of the store.
  String serializeStoreEnum(GLEnumDefinition definition) {
    final dialect = grammar.store.dialect;
    final sortField = definition.token != sortDirectionEnumName && definition.token != popPositionEnumName;
    String literal(GLEnumValue value) {
      if (sortField) return kotlinLiteral(grammar.sortPathOf(value)!);
      final order = grammar.sortOrderOf(value);
      return kotlinLiteral(order != null ? dialect.sortDirection(order) : dialect.popValue(grammar.popPositionOf(value)!));
    }

    return serializer.serializeWithImport(
        definition,
        _utils.enumClass(
            name: definition.codeName,
            params: ['val value: ${sortField ? 'String' : 'Any'}'],
            values: [for (final value in definition.values) '${value.codeName}(${literal(value)})']));
  }

  String serializeOptions(GLOptionsType options) {
    final name = options.name;
    final direction = grammar.enums[sortDirectionEnumName]!.codeName;
    String setter(String method, List<String> arguments, List<String> statements) => _utils.createMethod(
        returnType: name, methodName: method, arguments: arguments, statements: [...statements, 'return this']);
    return [
      'import $_package.enums.${options.sortFields.codeName}',
      'import $_package.enums.$direction',
      '',
      _utils.kotlinClass(name: name, body: [
        'private val sort = ArrayList<Any?>()',
        if (options.paging) ...['private var limit: Int? = null', 'private var skip: Int? = null'],
        if (options.timezone) 'private var timezone: String? = null',
        '',
        setter('sort', ['field: ${options.sortFields.codeName}', 'direction: $direction'],
            ['this.sort.add(listOf(field.value, direction.value))']),
        if (options.paging)
          for (final paging in ['limit', 'skip']) setter(paging, ['$paging: Int?'], ['this.$paging = $paging']),
        if (options.timezone) setter('timezone', ['timezone: String?'], ['this.timezone = timezone']),
        _utils.createMethod(returnType: _map, methodName: 'toStore', statements: [
          _utils.constDecl('options', 'LinkedHashMap<String, Any?>()'),
          'options["sort"] = ${_either('this.sort.isEmpty()', 'null', 'ArrayList(this.sort)')}',
          if (options.paging) ...['options["limit"] = this.limit', 'options["skip"] = this.skip'],
          if (options.timezone) 'options["timezone"] = this.timezone',
          'return options',
        ]),
      ]),
    ].join('\n');
  }

  KotlinDataResolverSerializer get resolving => KotlinDataResolverSerializer(this);

  List<GLTypeDefinition> resolvedEntitiesOf(List<GLDataProjection> operations) =>
      grammar.handWrittenEntitiesOf(operations);

  bool _resolves(List<GLDataProjection> operations) =>
      operations.any((operation) => grammar.resolvedCallsOf(operation).isNotEmpty);

  List<String> _resolverParameters(List<GLTypeDefinition> entities) =>
      [for (final entity in entities) '${resolving.variableOf(entity)}: ${grammar.resolverInterfaceName(entity)}'];

  /// The class of the client methods for the operations of one root: queries, mutations or rows.
  String serializeOperations(String className, List<GLDataProjection> operations, Iterable<String> packages) {
    final fields = [
      'adapter: GLDbAdapter',
      if (_resolves(operations)) ...[
        'client: GraphLinkDataClient',
        ..._resolverParameters(resolvedEntitiesOf(operations)),
      ],
    ];
    return [
      for (final subPackage in packages) 'import $_package.$subPackage.*',
      'import ${KotlinImports.bigDecimal}',
      '',
      _utils.kotlinClass(name: '$className internal constructor', params: [for (final f in fields) 'private val $f'], body: [
        for (final operation in operations) ...[..._methods(operation), ...resolving.members(operation)],
        _utils.companionObject([
          for (final operation in operations)
            'private val ${_constantName(operation)}: $_map = ${kotlinLiteral(grammar.commandOf(operation))}',
          for (final operation in operations) ...resolving.constants(operation),
        ]),
      ]),
    ].join('\n');
  }

  /// [classes] maps each field of the client to the class of its operations and what they call.
  String serializeClient(Map<String, MapEntry<String, List<GLDataProjection>>> classes, Iterable<String> packages) {
    final entities = resolvedEntitiesOf([for (final operations in classes.values) ...operations.value]);
    final rows = entities.isNotEmpty;
    String construct(MapEntry<String, List<GLDataProjection>> operations) {
      final used = resolvedEntitiesOf(operations.value);
      final arguments = [
        'adapter',
        if (_resolves(operations.value)) ...['this', ...used.map(resolving.variableOf)],
      ];
      return '${operations.key}(${arguments.join(', ')})';
    }

    final parameters = ['adapter: GLDbAdapter', ..._resolverParameters(entities)];
    final names = ['adapter', ...entities.map(resolving.variableOf)];
    final operations = [
      for (final entry in classes.entries) 'val ${entry.key}: ${entry.value.key} = ${construct(entry.value)}'
    ];
    return [
      if (rows) ...[for (final subPackage in packages) 'import $_package.$subPackage.*', ''],
      if (!rows)
        _utils.kotlinClass(name: 'GraphLinkDataClient', params: parameters, body: [
          if (grammar.resolvers.isNotEmpty) 'internal val path = GLResolutionPath.NONE',
          ...operations,
        ])
      else
        _utils.kotlinClass(name: 'GraphLinkDataClient private constructor', params: [
          for (final parameter in parameters) 'private val $parameter',
          'internal val path: GLResolutionPath',
        ], body: [
          'constructor(${parameters.join(', ')}) : this(${[...names, 'GLResolutionPath.NONE'].join(', ')})',
          '/** Reads of stored fields only: what a resolver uses. */',
          'val rows: GraphLinkDataRows = GraphLinkDataRows(adapter)',
          ...operations,
          '/** The same client, for a resolver: reading through it cannot loop back into [below]. */',
          _utils.createMethod(
              returnType: 'GraphLinkDataClient',
              methodName: 'within',
              arguments: ['below: GLResolutionPath'],
              statements: ['return GraphLinkDataClient(${[...names, 'below'].join(', ')})']),
        ]),
    ].join('\n');
  }

  String methodName(GLDataProjection projection) => projection.query.tokenInfo.token;

  String _constantName(GLDataProjection projection) => 'GL_${methodName(projection)}';

  /// The name of the method parameter that fills [argument].
  String _parameter(GLDataProjection projection, GLArgumentDefinition argument) {
    if (projection.operation.native != null) return argument.codeName;
    if (argument == projection.operation.filter) return 'filter';
    if (argument == projection.operation.patch) return 'patch';
    if (argument == projection.operation.having) return 'having';
    return projection.operation.kind == GLOperationKind.insertMany ? glDocumentsSlot : glDocumentSlot;
  }

  String _countType(GLField field) => field.type.token == 'Int' ? 'Int' : 'Long';

  String _returnType(GLDataProjection projection) {
    final field = projection.operation.field;
    switch (projection.operation.resultKind) {
      case GLOperationKind.findMany:
        return 'List<${projection.resultType!.codeName}>';
      case GLOperationKind.findOne:
      case GLOperationKind.updateOne:
      case GLOperationKind.deleteOne:
        return '${projection.resultType!.codeName}?';
      case GLOperationKind.count:
        return _countType(field);
      case GLOperationKind.exists:
        return 'Boolean';
      case GLOperationKind.insertOne:
      case GLOperationKind.insertMany:
        return serializer.serializeType(field.type);
      case GLOperationKind.updateMany:
      case GLOperationKind.upsert:
      case GLOperationKind.deleteMany:
        return grammar.types[field.type.token]!.codeName;
      case GLOperationKind.aggregate:
        final type = projection.resultType!.codeName;
        return field.type.isList ? 'List<$type>' : type;
      case GLOperationKind.native:
        final native = projection.operation.native!;
        if (native.returnsDocuments) {
          final type = projection.resultType!.codeName;
          return field.type.isList ? 'List<$type>' : '$type?';
        }
        if (native.command == GLNativeCommand.count) return _countType(field);
        return serializer.serializeType(field.type);
    }
  }

  List<String> _methods(GLDataProjection projection) {
    final options = grammar.optionsTypeOf(projection.operation);
    final arguments = [
      for (final argument in grammar.parametersOf(projection))
        '${_parameter(projection, argument)}: ${serializer.serializeType(argument.type)}${argument.type.nullable ? ' = null' : ''}',
      if (options != null) 'options: ${options.name}? = null',
    ];
    final native = projection.operation.native != null;
    final aggregate = projection.operation.aggregate != null;
    final writes = projection.operation.native?.command.isWrite ?? false;
    final command = 'GLDbBinder.bind(${_constantName(projection)}, glVariables__)';
    return [
      _utils.suspendFun(name: methodName(projection), arguments: arguments, returnType: _returnType(projection), statements: [
        _utils.constDecl('glVariables__', 'LinkedHashMap<String, Any?>()'),
        if (native) ...[
          ..._bindNative(projection),
          if (writes) _utils.constDecl('glBound__', '$command'),
          ..._guardNative(projection),
        ] else ...[
          ..._bindFilter(projection),
          ..._bindHaving(projection),
          ..._bindPatch(projection),
          ..._bindDocument(projection),
          ..._bindOptions(projection),
        ],
        _utils.constDecl('glResult__', 'this.adapter.execute(${native || aggregate ? 'mapOf("native" to ${writes ? 'glBound__' : command})' : command})'),
        ..._decode(projection),
      ]),
    ];
  }

  /// A native write is refused when its bound filter or update is empty, as a built write is.
  List<String> _guardNative(GLDataProjection projection) {
    final native = projection.operation.native!;
    if (!native.command.isWrite) return const [];
    final statements = native.statementKey == null ? 'null' : _literal(native.statementKey!);
    String guard(String method, String key) =>
        'GLDbBinder.$method(GLDbBinder.part(glBound__, $statements, ${_literal(key)}), ${_literal(methodName(projection))})';
    return [
      if (projection.operation.rejectsEmptyFilter) guard('requireFilter', native.filterKey),
      if (native.updateKey != null) guard('requireUpdate', native.updateKey!),
    ];
  }

  String _throwIf(String condition, String exception, String message) =>
      _utils.ifStatement(condition: condition, ifBlockStatements: ['throw $exception(${_literal(message)})']);

  List<String> _bindFilter(GLDataProjection projection) {
    final operation = projection.operation;
    final filter = operation.filter;
    final passed = projection.passes(filter);
    if (!passed && !operation.rejectsEmptyFilter) return const [];
    final where = !passed ? 'null' : (filter!.type.nullable ? 'filter?.toStore()' : 'filter.toStore()');
    return [
      _utils.constDecl('glWhere__', '$where', type: '$_map?'),
      if (operation.rejectsEmptyFilter)
        _throwIf('glWhere__ == null || GLQuery.matchesAll(glWhere__)', 'GLDbException',
            '${methodName(projection)}: the filter is empty or matches every document'),
      'glVariables__["filter"] = glWhere__',
    ];
  }

  /// An argument as the store holds it: tagged when its type has a tag, and `ID` as the `@glId` of the entity.
  String _nativeValue(GLDataProjection projection, GLArgumentDefinition argument, String name) {
    final field = argument.type.firstType.token == 'ID'
        ? grammar.idFieldOf(projection.operation.entity)
        : GLField(name: argument.tokenInfo, type: argument.type, arguments: [], directives: []);
    return serializer.inStoreForm(
        () => serializer.forField(field, () => serializer.toJsonExpr(argument.type, name, context: null),
            tag: projection.operation.native?.tagOf(argument)));
  }

  List<String> _bindNative(GLDataProjection projection) => [
        for (final argument in grammar.parametersOf(projection))
          'glVariables__[${_literal(argument.bareName)}] = '
              '${_nativeValue(projection, argument, _parameter(projection, argument))}'
      ];

  List<String> _bindPatch(GLDataProjection projection) {
    final operation = projection.operation;
    if (operation.patch == null) return const [];
    final setOnInsert = grammar.store.dialect.updateTerm(GLPatchOperator.setOnInsert).name;
    return [
      if (operation.editsElements) ...[
        _utils.constDecl('glUpdate__', 'GLUpdate()'),
        'patch.writeTo(glUpdate__, "")',
        if (operation.kind == GLOperationKind.upsert) 'glUpdate__.refuseInsert(${_literal(methodName(projection))})',
        _utils.constDecl('glChanges__', 'glUpdate__.toMap()'),
        'glVariables__["$glArrayFiltersSlot"] = glUpdate__.arrayFilters()',
        'glVariables__["filter"] = glUpdate__.guard(glWhere__)',
      ] else
        _utils.constDecl('glChanges__', 'patch.toStore()'),
      if (operation.rejectsSetOnInsert)
        _throwIf('glChanges__.containsKey(${_literal(setOnInsert)})', 'GLDbException',
            '${methodName(projection)}: setOnInsert only applies to an upsert'),
      if (operation.kind == GLOperationKind.upsert)
        'GLDbBinder.requireInsertable(glWhere__, glChanges__, ${kotlinLiteral(grammar.requiredStoredPathsOf(operation.entity))}, ${_literal(methodName(projection))})',
      'glVariables__["patch"] = glChanges__',
    ];
  }

  List<String> _bindDocument(GLDataProjection projection) {
    final document = projection.operation.document;
    if (document == null) return const [];
    final name = _parameter(projection, document);
    if (projection.operation.kind == GLOperationKind.insertOne) {
      return ['glVariables__["$glDocumentSlot"] = $name.toStore()'];
    }
    return [
      _utils.ifStatement(condition: '$name.isEmpty()', ifBlockStatements: ['return emptyList()']),
      'glVariables__["$glDocumentsSlot"] = ${KotlinCodeGenUtils.mapCall(receiver: name, param: 'glItem__', body: 'glItem__.toStore()')}',
    ];
  }

  List<String> _bindHaving(GLDataProjection projection) {
    final having = projection.operation.having;
    if (!projection.passes(having)) return const [];
    return ['glVariables__["$glHavingSlot"] = having?.toStore()'];
  }

  List<String> _bindOptions(GLDataProjection projection) {
    final options = grammar.optionsTypeOf(projection.operation);
    if (options == null) return const [];
    return [
      _utils.constDecl('glStore__', 'GLDbBinder.options(options?.toStore(), ${kotlinLiteral(options.tieBreakers)})'),
      'glVariables__["options"] = glStore__',
      if (options.paging) _utils.ifStatement(condition: 'GLDbBinder.noRows(glStore__)', ifBlockStatements: ['return emptyList()']),
      if (projection.operation.aggregate?.grouped ?? false)
        'glVariables__["$glSortDocumentSlot"] = GLDbBinder.sortDocument(glStore__?.get("sort"))',
      if (projection.operation.kind == GLOperationKind.findOne)
        'glVariables__["$glMatchLimitSlot"] = ${_either('glStore__?.get("sort") != null', '1', '2')}',
    ];
  }

  String _count(GLField field) {
    const value = '(glResult__["n"] as Number).toLong()';
    return 'return ${_countType(field) == 'Int' ? 'Math.toIntExact($value)' : value}';
  }

  /// A stored id as the `@glId` field of [projection]'s entity reads it.
  String _readId(GLDataProjection projection, String stored) {
    final id = grammar.idFieldOf(projection.operation.entity);
    return serializer.inStoreForm(() => serializer.forField(id, () => serializer.fromJsonExpr(id.type, stored)));
  }

  String _decodeAll(String type, String documents) =>
      'return ${KotlinCodeGenUtils.mapCall(receiver: documents, param: 'glDocument__', body: '$type.fromStore(glDocument__)')}';

  List<String> _decodeFirst(GLDataProjection projection, String type, String documents, String tooMany) => [
        _utils.constDecl('glDocuments__', 'GLDbBinder.documents(glResult__)'),
        _throwIf('glDocuments__.size > 1', 'GLDbException.decode', '${methodName(projection)}: $tooMany'),
        'return ${_utils.ternaryOp(condition: 'glDocuments__.isEmpty()', positiveStatement: 'null', negativeStatement: '$type.fromStore($documents[0])')}',
      ];

  List<String> _decode(GLDataProjection projection) {
    final operation = projection.operation;
    final field = operation.field;
    final resolves = grammar.resolvedCallsOf(projection).isNotEmpty;
    String resolved(String documents) => resolves ? '${resolving.resolveMethodName(projection)}($documents)' : documents;
    final resultType = projection.resultType?.codeName;
    switch (operation.resultKind) {
      case GLOperationKind.findMany:
        return [_decodeAll(resultType!, resolved('GLDbBinder.documents(glResult__)'))];
      case GLOperationKind.findOne:
        return _decodeFirst(projection, resultType!, resolved('glDocuments__'), 'more than one match');
      case GLOperationKind.updateOne:
      case GLOperationKind.deleteOne:
        final one = resolves ? '${resolved('listOf(glDocument__)')}[0]' : 'glDocument__';
        return [
          _utils.constDecl('glDocument__', 'GLDbBinder.document(glResult__)'),
          'return ${_utils.ternaryOp(condition: 'glDocument__ == null', positiveStatement: 'null', negativeStatement: '$resultType.fromStore($one)')}',
        ];
      case GLOperationKind.count:
        return [_count(field)];
      case GLOperationKind.exists:
        return ['return GLDbBinder.documents(glResult__).isNotEmpty()'];
      case GLOperationKind.insertOne:
        return ['return ${_readId(projection, 'glResult__["insertedId"]')}'];
      case GLOperationKind.insertMany:
        return [
          'return ${KotlinCodeGenUtils.mapCall(receiver: '(glResult__["insertedIds"] as List<*>)', param: 'glId__', body: _readId(projection, 'glId__'))}'
        ];
      case GLOperationKind.updateMany:
      case GLOperationKind.deleteMany:
        return ['return ${_returnType(projection)}.fromJson(glResult__)'];
      case GLOperationKind.upsert:
        final tag = grammar.storeTagOf(grammar.idFieldOf(operation.entity));
        const upsertedId = 'glResult__["upsertedId"]';
        final read = tag == null ? upsertedId : serializer.readTagged(tag, upsertedId);
        return [
          _utils.constDecl('glDecoded__', 'LinkedHashMap<String, Any?>(glResult__)'),
          'glDecoded__["upsertedId"] = $read?.toString()',
          'return ${_returnType(projection)}.fromJson(glDecoded__)',
        ];
      case GLOperationKind.aggregate:
        if (field.type.isList) return [_decodeAll(resultType!, 'GLDbBinder.documents(glResult__)')];
        return [
          _utils.constDecl('glDocuments__', 'GLDbBinder.documents(glResult__)'),
          'return $resultType.fromStore(${_utils.ternaryOp(condition: 'glDocuments__.isEmpty()', positiveStatement: kotlinLiteral(operation.aggregate!.emptyRow), negativeStatement: 'glDocuments__[0]')})',
        ];
      case GLOperationKind.native:
        final native = operation.native!;
        if (native.command == GLNativeCommand.count) return [_count(field)];
        if (native.returnsDocuments) {
          if (field.type.isList) return [_decodeAll(resultType!, resolved('GLDbBinder.documents(glResult__)'))];
          return _decodeFirst(projection, resultType!, resolved('glDocuments__'), 'more than one result');
        }
        final context = field.type.token == 'ID'
            ? grammar.idFieldOf(operation.entity)
            : GLField(name: field.name, type: field.type, arguments: [], directives: []);
        const values = 'glResult__["values"]';
        final read = serializer.inStoreForm(() => serializer.forField(context, () => serializer.fromJsonExpr(field.type, values)));
        return ['return GLStore.field("${operation.valuesPath}", $values) { $read }'];
    }
  }

  /// A command template as Kotlin.
  String kotlinLiteral(Object? value) {
    if (value == null) return 'null';
    if (value is String) return _literal(value);
    if (value == -9223372036854775808) return 'Long.MIN_VALUE';
    if (value is List) return 'listOf<Any?>(${value.map(kotlinLiteral).join(', ')})';
    if (value is Map) {
      return 'mapOf<String, Any?>(${[for (final e in value.entries) '${kotlinLiteral(e.key)} to ${kotlinLiteral(e.value)}'].join(', ')})';
    }
    return '$value';
  }
}
