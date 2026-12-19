import 'package:graphlink/src/code_gen_utils.dart';
import 'package:graphlink/src/extensions.dart';
import 'package:graphlink/src/go_code_gen_utils.dart';
import 'package:graphlink/src/model/gl_argument.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_store_dialect.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/model/reserved_words.dart';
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
import 'package:graphlink/src/serializers/go/go_serializer.dart';

const _doc = 'map[string]any';
const _tagFunction = 'func(any) (any, error)';

/// The Go of the database client, on the official driver: the same members and commands as the Java one.
/// Errors are values: a filter or a patch records the first one and returns it from `ToMap`.
class GoDataSerializer {
  final GoSerializer serializer;

  GoDataSerializer(this.serializer);

  GLParser get grammar => serializer.grammar;

  GoCodeGenUtils get _utils => serializer.codeGenUtils;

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

  String fileName(String name) => '${serializer.fileStem(name)}.go';

  String _file(List<String> blocks) => serializer.assembleFile(blocks.join('\n\n'));

  String _method(String receiver, String name, List<String> arguments, String returnType, List<String> statements) =>
      _utils.createMethod(receiver: receiver, methodName: name, arguments: arguments, returnType: returnType, statements: statements);

  String _member(GLField field) => 'v.${field.codeName}';

  bool _canBeNil(GLType type) => type.nullable || type is GLListType;

  String _ifPresent(GLType type, String name, List<String> statements) =>
      _canBeNil(type) ? _utils.ifStatement(condition: '$name != nil', ifBlockStatements: statements) : statements.join('\n');

  GLType _required(GLType type) => GLType(type.tokenInfo, false);

  // ── Encoders ────────────────────────────────────────────────────────────────

  /// The encoder (`func(T) (any, error)`) of a value of [type] as [field] stores it.
  String _encoder(GLType type, {GLField? field, GLStoreTag? tag}) {
    if (type is GLListType) {
      final inner = (type).type;
      if (_isDocument(inner)) return 'glEncList(${_encoder(inner, field: field)})';
      return serializer.codec.storeEncoder(type, field: field, tag: tag) ?? 'glEncSelf[${serializer.serializeType(type)}]';
    }
    if (_isDocument(type)) {
      final base = _documentEncoder(type);
      return serializer.usesPointer(type) ? 'glEncPtr($base)' : base;
    }
    return serializer.codec.storeEncoder(type, field: field, tag: tag) ??
        (serializer.usesPointer(type)
            ? 'glEncPtr(glEncSelf[${serializer.nonPointerType(type)}])'
            : 'glEncSelf[${serializer.serializeType(type)}]');
  }

  bool _isDocument(GLType type) => type is! GLListType && grammar.inputs.containsKey(type.token);

  String _documentEncoder(GLType type) {
    final name = serializer.resolveCodeName(type.token);
    return grammar.filterInputs.any((f) => f.token == type.token) ? 'glDbEncFilter[$name]' : 'glEncStore[$name]';
  }

  /// The encoder of a required value of [type] (a scalar, an enum or an input), before the tag a caller passes.
  String _baseEncoder(GLType type) {
    final required = _required(type);
    if (_isDocument(required)) return _documentEncoder(required);
    return serializer.codec.storeEncoder(required) ?? 'glEncSelf[${serializer.nonPointerType(required)}]';
  }

  String _tagged(GLType type) => 'glStoreWrite(tag, ${_baseEncoder(type)})';

  // ── Filters ─────────────────────────────────────────────────────────────────

  /// The methods the plain input path adds to [input]: what a filter, a patch or a document stores.
  List<String> inputMethods(GLInputDefinition input) {
    final kind = grammar.dataInputKindOf(input);
    if (kind == null) return documentMethods(input);
    final name = input.codeName;
    switch (kind) {
      case GLDataInputKind.geoCompanion:
        return [_geoCompanionToStore(input)];
      case GLDataInputKind.geoComparison:
        return [
          _method('v *$name', 'ToStore', [], '($_doc, error)', [
            _utils.ifStatement(condition: 'v == nil', ifBlockStatements: ['return nil, nil']),
            _utils.constDecl('operators', '$_doc{}'),
            for (final f in input.fields) _geoOperatorMerge(f),
            _utils.ifStatement(condition: 'len(operators) == 0', ifBlockStatements: ['return nil, nil']),
            'return operators, nil',
          ]),
        ];
      case GLDataInputKind.comparison:
        return [
          _method('v *$name', 'ToStore', ['tag $_tagFunction'], '($_doc, error)', [
            _utils.ifStatement(condition: 'v == nil', ifBlockStatements: ['return nil, nil']),
            _utils.constDecl('operators', '$_doc{}'),
            for (final f in input.fields) ..._requirement(input, f),
            for (final f in input.fields) _operator(f),
            _utils.ifStatement(condition: 'len(operators) == 0', ifBlockStatements: ['return nil, nil']),
            'return operators, nil',
          ]),
        ];
      case GLDataInputKind.filter:
        return [
          _method('v $name', 'ToStore', [], '($_doc, error)', ['return v.ToStoreAt("")']),
          _method('v $name', 'ToStoreAt', ['prefix string'], '($_doc, error)', [
            _utils.constDecl('query', 'NewGLQuery()'),
            'v.WriteTo(query, prefix)',
            'return query.ToMap()',
          ]),
          _method('v $name', 'WriteTo', ['query *GLQuery', 'prefix string'], '', [
            for (final f in input.fields)
              if (grammar.filterMemberOf(f)!.kind != GLFilterMemberKind.operators) _write(input, f),
          ]),
        ];
      case GLDataInputKind.edit:
        return [_writeEdit(input)];
      case GLDataInputKind.update:
        return [
          _method('v *$name', 'WriteTo', ['update *GLUpdate', 'key string', 'tag $_tagFunction'], '', [
            _utils.ifStatement(condition: 'v == nil', ifBlockStatements: ['return']),
            for (final f in input.fields) _updateOperator(input, f),
          ]),
        ];
      case GLDataInputKind.patch:
        return [
          _method('v $name', 'ToStore', [], '($_doc, error)', [
            _utils.constDecl('update', 'NewGLUpdate()'),
            'v.WriteTo(update, "")',
            'return update.ToMap()',
          ]),
          _method('v $name', 'WriteTo', ['update *GLUpdate', 'prefix string'], '', [for (final f in input.fields) _patchMember(f)]),
        ];
    }
  }

  List<String> _requirement(GLInputDefinition input, GLField field) {
    final needed = grammar.requiredMemberOf(input, field);
    if (needed == null) return const [];
    return [
      _utils.ifStatement(
          condition: '${_member(field)} != nil && ${_member(needed)} == nil',
          ifBlockStatements: ['return nil, glInvalid(${_literal('${field.name.token} needs ${needed.name.token}')})'])
    ];
  }

  String _write(GLInputDefinition input, GLField field) {
    final member = grammar.filterMemberOf(field)!;
    final name = _member(field);
    final key = _prefixed(member.storedName ?? '');
    switch (member.kind) {
      case GLFilterMemberKind.equality:
        final operators = input.fields.where((f) =>
            grammar.filterMemberOf(f)!.kind == GLFilterMemberKind.operators &&
            grammar.filterMemberOf(f)!.entityField == member.entityField);
        final value = 'query.Value(${_encoder(field.type, field: member.entityField)}($name))';
        if (grammar.isGeoValueField(member.entityField!)) {
          if (operators.isEmpty) return 'query.Field($key, $value, nil)';
          final other = _member(operators.single);
          return _utils.ifStatement(
              condition: '$other != nil',
              ifBlockStatements: ['query.Field($key, nil, query.Doc($other.ToStore()))'],
              elseBlockStatements: ['query.Field($key, $value, nil)']);
        }
        final ops = operators.isEmpty ? 'nil' : 'query.Doc(${_member(operators.single)}.ToStore(${_tagger(member.entityField!)}))';
        return 'query.Field($key, $value, $ops)';
      case GLFilterMemberKind.nested:
        final nested = member.elementMatch
            ? 'query.ElementMatch($key, ${_literal(grammar.store.dialect.elementMatch)}, query.Doc($name.ToStoreAt("")))'
            : '$name.WriteTo(query, ${_prefixed(grammar.nestedStoredPrefixOf(member.entityField!))})';
        return _ifPresent(field.type, name, [nested]);
      case GLFilterMemberKind.and:
      case GLFilterMemberKind.or:
        final method = member.kind == GLFilterMemberKind.and ? 'And' : 'Or';
        return _ifPresent(field.type, name, ['query.$method(GLDbFilters(query, $name, prefix))']);
      case GLFilterMemberKind.not:
        return _ifPresent(field.type, name, ['query.Not(query.Doc($name.ToStoreAt(prefix)))']);
      case GLFilterMemberKind.operators:
        throw StateError('written with its equality member');
    }
  }

  String _tagger(GLField? entityField) {
    final tag = entityField == null ? null : grammar.storeTagOf(entityField);
    return tag == null ? 'glEncSelf[any]' : 'GLStore${tag.write.firstUp}';
  }

  /// `operators[key] = value`, failing on an error of the encoder.
  String _put(String target, String key, String encoded) => _utils.ifStatement(
        condition: 'value, err := $encoded; err != nil',
        ifBlockStatements: ['return nil, err'],
        elseBlockStatements: ['$target[$key] = value'],
      );

  String _operator(GLField field) {
    final operator = grammar.filterOperatorOf(field)!;
    final name = _member(field);
    final type = field.type;
    final String statement;
    if (operator == GLFilterOperator.isNull) {
      final test = serializer.usesPointer(type) ? '*$name' : name;
      final isNullKey = _literal(grammar.store.dialect.isNullKey);
      return _ifPresent(type, name, [
        _utils.ifStatement(
            condition: test,
            ifBlockStatements: ['operators[$isNullKey] = $_doc{${_literal(grammar.store.dialect.isNullCondition(true).keys.single)}: nil}'],
            elseBlockStatements: ['operators[$isNullKey] = $_doc{${_literal(grammar.store.dialect.isNullCondition(false).keys.single)}: nil}'])
      ]);
    }
    final key = _literal(grammar.store.dialect.filterOperator(operator));
    switch (operator) {
      case GLFilterOperator.size:
      case GLFilterOperator.regex:
      case GLFilterOperator.regexOptions:
        statement = 'operators[$key] = ${serializer.usesPointer(type) ? '*$name' : name}';
        break;
      default:
        statement = type is GLListType
            ? _put('operators', key, 'glEncList(${_tagged(type.type)})($name)')
            : _put('operators', key, '${_tagged(type)}(${serializer.usesPointer(type) ? '*$name' : name})');
    }
    return _ifPresent(type, name, [statement]);
  }

  String _geoCompanionToStore(GLInputDefinition input) => _method('v *${input.codeName}', 'ToStore',
      [], '($_doc, error)', _geoFragment(input, grammar.geoCompanionOperatorOf(input)!));

  String _geoOperatorMerge(GLField field) {
    final name = _member(field);
    return _utils.ifStatement(condition: '$name != nil', ifBlockStatements: [
      'fragment, err := $name.ToStore()',
      _utils.ifStatement(condition: 'err != nil', ifBlockStatements: ['return nil, err']),
      _utils.forEachLoop(variable: 'k, v', iterable: 'fragment', statements: ['operators[k] = v']),
    ]);
  }

  String _geoEncode(GLField field) => '${_encoder(field.type, field: field)}(${_member(field)})';

  String _geoEncoded(String encoded, String success) => _utils.ifStatement(
      condition: 'value, err := $encoded; err != nil',
      ifBlockStatements: ['return nil, err'],
      elseBlockStatements: [success]);

  List<String> _geoFragment(GLInputDefinition input, GLGeoFilterOperator operator) {
    final dialect = grammar.store.dialect;
    final key = _literal(dialect.geoOperatorKey(operator));
    final shape = dialect.geoWithinShape(operator);
    final fields = input.fields.toList();
    if (shape == null && grammar.isGeoJsonCompanion(input)) {
      return [
        _utils.constDecl('geometry', '$_doc{}'),
        _geoEncoded(_geoEncode(fields.first), 'geometry[${_literal(r'$geometry')}] = value'),
        for (final f in fields.skip(1))
          _ifPresent(f.type, _member(f),
              [_geoEncoded(_geoEncode(f), 'geometry[${_literal('\$${f.name.token}')}] = value')]),
        'return $_doc{$key: geometry}, nil',
      ];
    }
    if (shape == null) {
      return [
        _utils.constDecl('operators', '$_doc{}'),
        _geoEncoded(_geoEncode(fields.first), 'operators[$key] = value'),
        for (final f in fields.skip(1))
          _ifPresent(f.type, _member(f),
              [_geoEncoded(_geoEncode(f), 'operators[${_literal('\$${f.name.token}')}] = value')]),
        'return operators, nil',
      ];
    }
    if (fields.length == 1) {
      return [
        _utils.constDecl('operators', '$_doc{}'),
        _geoEncoded(_geoEncode(fields.single), 'operators[$key] = $_doc{${_literal(shape)}: value}'),
        'return operators, nil',
      ];
    }
    return [
      _utils.constDecl('operand', '[]any{}'),
      for (final f in fields) _geoEncoded(_geoEncode(f), 'operand = append(operand, value)'),
      'return $_doc{$key: $_doc{${_literal(shape)}: operand}}, nil',
    ];
  }

  // ── Documents ───────────────────────────────────────────────────────────────

  /// `ToStore` of an input an insert takes; empty for the other inputs. A nil member is left out of the document.
  List<String> documentMethods(GLInputDefinition input) {
    final shape = grammar.documentShapes[input];
    if (shape == null) return const [];
    return [
      _method('v ${input.codeName}', 'ToStore', [], '(JsonObject, error)', [
        _utils.constDecl('m', 'NewJsonObject()'),
        for (final member in shape.members) _documentMember(member),
        'return ${shape.hasColumns ? 'GLDbFlat(m)' : 'm'}, nil',
      ]),
    ];
  }

  String _documentMember(GLDocumentMember member) {
    final name = _member(member.field);
    final put = _utils.ifStatement(
      condition: 'value, err := ${_encoder(member.field.type, field: member.target)}($name); err != nil',
      ifBlockStatements: ['return JsonObject{}, glFieldError(${_literal(member.field.name.token)}, ${_literal(member.storedName)}, err)'],
      elseBlockStatements: ['m.Set(${_literal(member.storedName)}, value)'],
    );
    return _ifPresent(member.field.type, name, [put]);
  }

  // ── Patches ─────────────────────────────────────────────────────────────────

  String _writeEdit(GLInputDefinition input) {
    final filter = _member(input.getFieldByName('filter')!);
    final patch = _member(input.getFieldByName('patch')!);
    final apply = _utils.functionLiteral(['prefix string'], ['$patch.WriteTo(update, prefix)']);
    return _method('v *${input.codeName}', 'WriteTo', ['update *GLUpdate', 'key string'], '', [
      _utils.ifStatement(condition: 'v == nil', ifBlockStatements: ['return']),
      'filter, err := $filter.ToStore()',
      'update.Edit(key, update.Value(filter, err), $apply)',
    ]);
  }

  String _patchMember(GLField field) {
    final member = grammar.patchMemberOf(field)!;
    final name = _member(field);
    final key = _prefixed(member.storedName);
    final set = _literal(grammar.store.dialect.setOperator);
    final nestedName = grammar.nestedStoredPrefixOf(member.entityField);
    final nested = _prefixed(nestedName);
    final value = 'update.Value(${_encoder(field.type, field: member.entityField)}($name))';
    final String statement;
    switch (member.kind) {
      case GLPatchMemberKind.set:
        statement = 'update.Add($set, $key, $value)';
        break;
      case GLPatchMemberKind.update:
        statement = '$name.WriteTo(update, $key, ${_tagger(member.entityField)})';
        break;
      case GLPatchMemberKind.nested:
        statement = '$name.WriteTo(update, $nested)';
        break;
      case GLPatchMemberKind.replace:
        statement = member.columnKeys.isEmpty
            ? 'update.Add($set, $key, $value)'
            : 'update.Replace($set, ${_literal(_unsetOperator())}, $nested, $value, ${_keys(member)})';
        break;
      case GLPatchMemberKind.unset:
        statement = member.columnKeys.isEmpty
            ? '$name.WriteTo(update, $key, ${_tagger(member.entityField)})'
            : _utils.forEachLoop(
                variable: 'column',
                iterable: _keys(member),
                statements: ['$name.WriteTo(update, ${_prefixed(nestedName, then: 'column')}, ${_tagger(member.entityField)})']);
        break;
    }
    return _ifPresent(field.type, name, [statement]);
  }

  String _unsetOperator() => grammar.store.dialect.updateTerm(GLPatchOperator.unset).name;

  String _keys(GLPatchMember member) => '[]string{${member.columnKeys.map(_literal).join(', ')}}';

  String _updateOperator(GLInputDefinition input, GLField field) {
    final operator = grammar.patchOperatorOf(field)!;
    if (operator.isElementEdit) {
      final member = _member(field);
      final apply = _utils.functionLiteral(['prefix string'], ['$member.WriteTo(update, prefix)']);
      return _ifPresent(field.type, member, [
        if (grammar.optionalListUpdates.contains(input)) 'update.RequireList(key)',
        operator == GLPatchOperator.update ? '$member.WriteTo(update, key)' : 'update.EditAll(key, $apply)'
      ]);
    }
    final term = grammar.store.dialect.updateTerm(operator);
    final name = _member(field);
    final type = field.type;
    final op = _literal(term.name);
    switch (operator) {
      case GLPatchOperator.unset:
        return _utils.ifStatement(condition: '$name != nil && *$name', ifBlockStatements: ['update.Add($op, key, "")']);
      case GLPatchOperator.pop:
        return _ifPresent(type, name, ['update.Add($op, key, int(*$name))']);
      default:
        final value = type is GLListType
            ? 'update.Value(glEncList(${_tagged(type.type)})($name))'
            : 'update.Value(${_tagged(type)}(${serializer.usesPointer(type) ? '*$name' : name}))';
        return _ifPresent(type, name, ['update.${term.each ? 'AddEach' : 'Add'}($op, key, $value)']);
    }
  }

  // ── Enums and options ───────────────────────────────────────────────────────

  /// The sort field enums hold their stored path, the sort direction and pop position enums the value of the store.
  String serializeStoreEnum(GLEnumDefinition definition) {
    final dialect = grammar.store.dialect;
    final name = definition.codeName;
    final sortField = definition.token != sortDirectionEnumName && definition.token != popPositionEnumName;
    String literal(GLEnumValue value) {
      if (sortField) return _literal(grammar.sortPathOf(value)!);
      final order = grammar.sortOrderOf(value);
      return '${order != null ? dialect.sortDirection(order) : dialect.popValue(grammar.popPositionOf(value)!)}';
    }

    return _file([
      'type $name ${sortField ? 'string' : 'int'}',
      'const (\n${[
        for (final value in definition.values) '${serializer.enumConstantName(definition, value)} $name = ${literal(value)}',
      ].join('\n').identGo()}\n)',
    ]);
  }

  String serializeOptions(GLOptionsType options) {
    final name = options.name;
    final direction = grammar.enums[sortDirectionEnumName]!.codeName;
    String setter(String method, List<String> arguments, List<String> statements) =>
        _method('o *$name', method, arguments, '*$name', [...statements, 'return o']);
    return _file([
      _utils.structDecl(name, ['sorts []any', if (options.paging) ...['limit *int', 'skip *int'], if (options.timezone) 'timezone *string']),
      _utils.createMethod(methodName: 'New$name', returnType: '*$name', statements: ['return &$name{}']),
      setter('Sort', ['field ${options.sortFields.codeName}', 'direction $direction'],
          ['o.sorts = append(o.sorts, []any{string(field), int(direction)})']),
      if (options.paging)
        for (final paging in ['Limit', 'Skip']) setter(paging, ['n int'], ['o.${paging.toLowerCase()} = &n']),
      if (options.timezone) setter('Timezone', ['zone string'], ['o.timezone = &zone']),
      _method('o *$name', 'ToStore', [], _doc, [
        _utils.ifStatement(condition: 'o == nil', ifBlockStatements: ['return nil']),
        _utils.constDecl('store', '$_doc{}'),
        _utils.ifStatement(condition: 'len(o.sorts) > 0', ifBlockStatements: ['store["sort"] = o.sorts']),
        if (options.paging)
          for (final paging in ['limit', 'skip'])
            _utils.ifStatement(condition: 'o.$paging != nil', ifBlockStatements: ['store["$paging"] = *o.$paging']),
        if (options.timezone)
          _utils.ifStatement(condition: 'o.timezone != nil', ifBlockStatements: ['store["timezone"] = *o.timezone']),
        'return store',
      ]),
    ]);
  }

  // ── Operations ──────────────────────────────────────────────────────────────

  List<GLTypeDefinition> resolvedEntitiesOf(List<GLDataProjection> operations) =>
      grammar.handWrittenEntitiesOf(operations);

  bool _resolves(List<GLDataProjection> operations) =>
      operations.any((operation) => grammar.resolvedCallsOf(operation).isNotEmpty);

  String _resolverVariable(GLTypeDefinition entity) => grammar.resolverInterfaceName(entity).firstLow;

  String serializeOperations(String className, List<GLDataProjection> operations) {
    final resolves = _resolves(operations);
    final entities = resolvedEntitiesOf(operations);
    return _file([
      for (final operation in operations) 'var ${_constantName(operation)} = ${_commandLiteral(operation)}',
      for (final operation in operations)
        for (final step in grammar.resolutionStepsOf(operation))
          if (step.call.query == null)
            'var ${_stepConstant(operation, step)} = NewGLSelection(${_selection(step.call.selection)})'
          else
            'var ${_stepConstant(operation, step)} = ${_goLiteral(grammar.relationCommandOf(step.call.query!))}',
      _utils.structDecl(className, [
        'adapter GLDbAdapter',
        if (resolves) ...[
          'client *GraphLinkDataClient',
          for (final entity in entities) '${_resolverVariable(entity)} ${grammar.resolverInterfaceName(entity)}',
        ],
      ]),
      for (final operation in operations) ...[_operation(className, operation), ..._resolveMethods(className, operation)],
    ]);
  }

  String serializeClient(Map<String, MapEntry<String, List<GLDataProjection>>> classes) {
    final entities = resolvedEntitiesOf([for (final operations in classes.values) ...operations.value]);
    final rows = entities.isNotEmpty;
    String construct(MapEntry<String, List<GLDataProjection>> operations) {
      final used = resolvedEntitiesOf(operations.value);
      final fields = [
        'adapter: adapter',
        if (_resolves(operations.value)) ...[
          'client: client',
          for (final entity in used) '${_resolverVariable(entity)}: ${_resolverVariable(entity)}',
        ],
      ];
      return '&${operations.key}{${fields.join(', ')}}';
    }

    final parameters = [
      'adapter GLDbAdapter',
      for (final entity in entities) '${_resolverVariable(entity)} ${grammar.resolverInterfaceName(entity)}',
    ];
    final names = ['adapter', ...entities.map(_resolverVariable)];
    final assignments = [
      for (final entry in classes.entries) 'client.${entry.key.firstUp} = ${construct(entry.value)}',
      'return client',
    ];
    return _file([
      _utils.structDecl('GraphLinkDataClient', [
        for (final entry in classes.entries) '${entry.key.firstUp} *${entry.value.key}',
        if (rows) ...['// Rows reads stored fields only: what a resolver uses.', 'Rows *GraphLinkDataRows'],
        if (grammar.resolvers.isNotEmpty) 'path GLResolutionPath',
        if (rows) ...parameters,
      ]),
      _utils.createMethod(
        methodName: 'NewGraphLinkDataClient',
        arguments: parameters,
        returnType: '*GraphLinkDataClient',
        statements: rows
            ? [
                for (final entity in entities) 'GLRequireResolver("${_resolverVariable(entity)}", ${_resolverVariable(entity)})',
                'return newGraphLinkDataClient(${[...names, 'GLResolutionPath{}'].join(', ')})',
              ]
            : ['client := &GraphLinkDataClient{}', ...assignments],
      ),
      if (rows) ...[
        _utils.createMethod(
          methodName: 'newGraphLinkDataClient',
          arguments: [...parameters, 'path GLResolutionPath'],
          returnType: '*GraphLinkDataClient',
          statements: [
            _utils.constDecl('client', '&GraphLinkDataClient{${['path: path', for (final name in names) '$name: $name'].join(', ')}}'),
            'client.Rows = &GraphLinkDataRows{adapter: adapter}',
            ...assignments,
          ],
        ),
        '// within is the same client, for a resolver: reading through it cannot loop back into below.\n'
            '${_method('c *GraphLinkDataClient', 'within', ['below GLResolutionPath'], '*GraphLinkDataClient', [
              'return newGraphLinkDataClient(${[for (final name in names) 'c.$name', 'below'].join(', ')})',
            ])}',
      ],
    ]);
  }

  /// The selected paths in their order, then their stored names.
  String _selection(Map<String, Object?> selection) =>
      '[]string{${selection.keys.map(_literal).join(', ')}}, ${_goLiteral(selection)}';

  String _goLiteral(Object? value) {
    if (value == null) return 'nil';
    if (value is bool || value is num) return '$value';
    if (value is String) return _literal(value);
    if (value is List) return '[]any{${value.map(_goLiteral).join(', ')}}';
    if (value is Map) return '$_doc{${value.entries.map((e) => '${_literal('${e.key}')}: ${_goLiteral(e.value)}').join(', ')}}';
    return '$value';
  }

  /// A native command is written by hand, where the order of keys can matter, as in a `sort`. The command and the
  /// statement of an update or delete stay maps, which is what the adapter reads.
  String _commandLiteral(GLDataProjection projection) {
    final command = grammar.commandOf(projection);
    final native = projection.operation.native;
    if (native == null) return _goLiteral(command);
    String plain(Map<Object?, Object?> map, String Function(Object? key, Object? value) member) =>
        '$_doc{${[for (final e in map.entries) '${_literal('${e.key}')}: ${member(e.key, e.value)}'].join(', ')}}';
    return plain(command, (key, value) {
      if (key != native.statementKey) return _orderedLiteral(value);
      return '[]any{${[for (final statement in value as List) plain(statement as Map, (_, v) => _orderedLiteral(v))].join(', ')}}';
    });
  }

  String _orderedLiteral(Object? value) {
    if (value is List) return '[]any{${value.map(_orderedLiteral).join(', ')}}';
    if (value is! Map) return _goLiteral(value);
    final members = [for (final e in value.entries) MapEntry(_literal('${e.key}'), _orderedLiteral(e.value))];
    if (members.length < 2) return '$_doc{${members.map((e) => '${e.key}: ${e.value}').join(', ')}}';
    return 'glDbOrdered(${members.map((e) => '${e.key}, ${e.value}').join(', ')})';
  }

  String methodName(GLDataProjection projection) => projection.query.tokenInfo.token.firstUp;

  // The rows twins share the method names of the queries, in the same package.
  String _constantName(GLDataProjection projection) =>
      projection.element == null ? 'glRows${methodName(projection)}' : 'gl${methodName(projection)}';

  String _slot(GLArgumentDefinition argument) => argument.token.replaceFirst(r'$', '');

  String _parameter(GLDataProjection projection, GLArgumentDefinition argument) {
    if (projection.operation.native != null) {
      final name = _slot(argument);
      return goParameterReservedWords.contains(name) ? '${name}_' : name;
    }
    if (argument == projection.operation.filter) return 'filter';
    if (argument == projection.operation.patch) return 'patch';
    if (argument == projection.operation.having) return 'having';
    return projection.operation.kind == GLOperationKind.insertMany ? glDocumentsSlot : glDocumentSlot;
  }

  String _returnType(GLDataProjection projection) {
    final field = projection.operation.field;
    final result = projection.resultType?.codeName;
    switch (projection.operation.resultKind) {
      case GLOperationKind.findMany:
        return '[]$result';
      case GLOperationKind.findOne:
      case GLOperationKind.updateOne:
      case GLOperationKind.deleteOne:
        return '*$result';
      case GLOperationKind.count:
        return 'int';
      case GLOperationKind.exists:
        return 'bool';
      case GLOperationKind.insertOne:
      case GLOperationKind.insertMany:
        return serializer.serializeType(field.type);
      case GLOperationKind.updateMany:
      case GLOperationKind.upsert:
      case GLOperationKind.deleteMany:
        return grammar.types[field.type.token]!.codeName;
      case GLOperationKind.aggregate:
        return field.type.isList ? '[]$result' : result!;
      case GLOperationKind.native:
        final native = projection.operation.native!;
        if (native.returnsDocuments) return field.type.isList ? '[]$result' : '*$result';
        if (native.command == GLNativeCommand.count) return 'int';
        return serializer.serializeType(field.type);
    }
  }

  String _zero(String type) {
    if (type.startsWith('[]') || type.startsWith('*') || type.startsWith('map[')) return 'nil';
    switch (type) {
      case 'int':
      case 'int64':
      case 'float64':
        return '0';
      case 'bool':
        return 'false';
      case 'string':
        return '""';
    }
    return '$type{}';
  }

  String _operation(String className, GLDataProjection projection) {
    final native = projection.operation.native != null;
    final aggregate = projection.operation.aggregate != null;
    final writes = projection.operation.native?.command.isWrite ?? false;
    final options = grammar.optionsTypeOf(projection.operation);
    final returnType = _returnType(projection);
    final zero = _zero(returnType);
    final command = 'GLDbBind(${_constantName(projection)}, glVariables__)';
    return _method('glClient__ *$className', methodName(projection), [
      'glCtx__ context.Context',
      for (final argument in grammar.parametersOf(projection))
        '${_parameter(projection, argument)} ${serializer.serializeType(argument.type)}',
      if (options != null) 'options *${options.name}',
    ], '($returnType, error)', [
      _utils.constDecl('glVariables__', '$_doc{}'),
      if (native) ...[
        ..._bindNative(projection, zero),
        if (writes) _utils.constDecl('glBound__', '$command'),
        ..._guardNative(projection, zero),
      ] else ...[
        ..._bindFilter(projection, zero),
        ..._bindHaving(projection, zero),
        ..._bindPatch(projection, zero),
        ..._bindDocument(projection, zero),
        ..._bindOptions(projection, zero),
      ],
      'glResult__, glErr__ := glClient__.adapter.Execute(glCtx__, ${native || aggregate ? '$_doc{"native": ${writes ? 'glBound__' : command}}' : command})',
      _fail(zero, 'glErr__'),
      ..._decode(className, projection, zero),
    ]);
  }

  /// A native write is refused when its bound filter or update is empty, as a built write is.
  List<String> _guardNative(GLDataProjection projection, String zero) {
    final native = projection.operation.native!;
    if (!native.command.isWrite) return const [];
    final statements = native.statementKey == null ? '""' : _literal(native.statementKey!);
    String guard(String function, String key) => _utils.ifStatement(
        condition: 'glErr__ := $function(GLDbPart(glBound__, $statements, ${_literal(key)}), '
            '${_literal(projection.query.tokenInfo.token)}); glErr__ != nil',
        ifBlockStatements: ['return $zero, glErr__']);
    return [
      if (projection.operation.rejectsEmptyFilter) guard('GLDbRequireFilter', native.filterKey),
      if (native.updateKey != null) guard('GLDbRequireUpdate', native.updateKey!),
    ];
  }

  String _fail(String zero, [String error = 'err']) =>
      _utils.ifStatement(condition: '$error != nil', ifBlockStatements: ['return $zero, $error']);

  String _failWith(String condition, String zero, String message) =>
      _utils.ifStatement(condition: condition, ifBlockStatements: ['return $zero, glInvalid(${_literal(message)})']);

  List<String> _bindFilter(GLDataProjection projection, String zero) {
    final operation = projection.operation;
    final filter = operation.filter;
    final passed = projection.passes(filter);
    if (!passed && !operation.rejectsEmptyFilter) return const [];
    final store = ['glValue__, glErr__ := filter.ToStore()', _fail(zero, 'glErr__'), 'glWhere__ = glValue__'];
    return [
      'var glWhere__ $_doc',
      if (passed && filter!.type.nullable)
        _utils.ifStatement(condition: 'filter != nil', ifBlockStatements: store)
      else if (passed)
        _utils.braces('', store).trimLeft(),
      if (operation.rejectsEmptyFilter)
        _failWith('glWhere__ == nil || GLQueryMatchesAll(glWhere__)', zero,
            '${projection.query.tokenInfo.token}: the filter is empty or matches every document'),
      'glVariables__["filter"] = glWhere__',
    ];
  }

  List<String> _bindHaving(GLDataProjection projection, String zero) {
    final having = projection.operation.having;
    if (!projection.passes(having)) return const [];
    final store = ['glValue__, glErr__ := having.ToStore()', _fail(zero, 'glErr__'), 'glVariables__["$glHavingSlot"] = glValue__'];
    return [having!.type.nullable ? _utils.ifStatement(condition: 'having != nil', ifBlockStatements: store) : _utils.braces('', store).trimLeft()];
  }

  List<String> _bindNative(GLDataProjection projection, String zero) => [
        for (final argument in grammar.parametersOf(projection))
          _utils.ifStatement(
            condition: 'glValue__, glErr__ := ${_nativeEncoder(projection, argument)}(${_parameter(projection, argument)}); glErr__ != nil',
            ifBlockStatements: ['return $zero, glErr__'],
            elseBlockStatements: ['glVariables__[${_literal(_slot(argument))}] = glValue__'],
          ),
      ];

  String _nativeEncoder(GLDataProjection projection, GLArgumentDefinition argument) {
    final field = argument.type.firstType.token == 'ID'
        ? grammar.idFieldOf(projection.operation.entity)
        : GLField(name: argument.tokenInfo, type: argument.type, arguments: [], directives: []);
    return _encoder(argument.type, field: field, tag: projection.operation.native?.tagOf(argument));
  }

  List<String> _bindPatch(GLDataProjection projection, String zero) {
    final operation = projection.operation;
    if (operation.patch == null) return const [];
    final setOnInsert = grammar.store.dialect.updateTerm(GLPatchOperator.setOnInsert).name;
    return [
      if (operation.editsElements) ...[
        _utils.constDecl('glUpdate__', 'NewGLUpdate()'),
        'patch.WriteTo(glUpdate__, "")',
        if (operation.kind == GLOperationKind.upsert) 'glUpdate__.RefuseInsert(${_literal(projection.query.tokenInfo.token)})',
        'glChanges__, glErr__ := glUpdate__.ToMap()',
        _fail(zero, 'glErr__'),
        'glVariables__["$glArrayFiltersSlot"] = glUpdate__.ArrayFilters()',
        'glVariables__["filter"] = glUpdate__.Guard(glWhere__)',
      ] else ...[
        'glChanges__, glErr__ := patch.ToStore()',
        _fail(zero, 'glErr__'),
      ],
      if (operation.rejectsSetOnInsert)
        _failWith('glChanges__[${_literal(setOnInsert)}] != nil', zero,
            '${projection.query.tokenInfo.token}: setOnInsert only applies to an upsert'),
      if (operation.kind == GLOperationKind.upsert)
        _utils.ifStatement(
            condition: 'glErr__ := GLDbRequireInsertable(glWhere__, glChanges__, ${_goLiteral(grammar.requiredStoredPathsOf(operation.entity)).replaceFirst('[]any{', '[]string{')}, '
                '${_literal(projection.query.tokenInfo.token)}); glErr__ != nil',
            ifBlockStatements: ['return $zero, glErr__']),
      'glVariables__["patch"] = glChanges__',
    ];
  }

  List<String> _bindDocument(GLDataProjection projection, String zero) {
    final document = projection.operation.document;
    if (document == null) return const [];
    final name = _parameter(projection, document);
    if (projection.operation.kind == GLOperationKind.insertOne) {
      return ['glStored__, glErr__ := $name.ToStore()', _fail(zero, 'glErr__'), 'glVariables__["$glDocumentSlot"] = glStored__'];
    }
    return [
      _utils.ifStatement(condition: 'len($name) == 0', ifBlockStatements: ['return ${_returnType(projection)}{}, nil']),
      _utils.constDecl('glItems__', 'make([]any, len($name))'),
      _utils.forEachLoop(variable: 'glI__, glItem__', iterable: name, statements: [
        'glStored__, glErr__ := glItem__.ToStore()',
        _fail(zero, 'glErr__'),
        'glItems__[glI__] = glStored__',
      ]),
      'glVariables__["$glDocumentsSlot"] = glItems__',
    ];
  }

  List<String> _bindOptions(GLDataProjection projection, String zero) {
    final options = grammar.optionsTypeOf(projection.operation);
    if (options == null) return const [];
    return [
      'glStore__, glErr__ := GLDbOptions(options.ToStore(), ${_goLiteral(options.tieBreakers)})',
      _fail(zero, 'glErr__'),
      'glVariables__["options"] = glStore__',
      if (options.paging) _utils.ifStatement(condition: 'GLDbNoRows(glStore__)', ifBlockStatements: ['return $zero, nil']),
      if (projection.operation.aggregate?.grouped ?? false) 'glVariables__["$glSortDocumentSlot"] = GLDbSortDocument(glStore__["sort"])',
      if (projection.operation.kind == GLOperationKind.findOne)
        _utils.ifStatement(
          condition: 'glStore__ != nil && glStore__["sort"] != nil',
          ifBlockStatements: ['glVariables__["$glMatchLimitSlot"] = 1'],
          elseBlockStatements: ['glVariables__["$glMatchLimitSlot"] = 2'],
        ),
    ];
  }

  String _idDecoder(GLDataProjection projection) {
    final id = grammar.idFieldOf(projection.operation.entity);
    return serializer.codec.storeDecoder(_required(id.type), field: id);
  }

  List<String> _decode(String className, GLDataProjection projection, String zero) {
    final operation = projection.operation;
    final field = operation.field;
    final resolves = grammar.resolvedCallsOf(projection).isNotEmpty;
    final type = projection.resultType?.codeName;
    List<String> resolved(String documents, String into) => resolves
        ? ['$into, glErr__ := glClient__.${resolveMethodName(projection)}(glCtx__, $documents)', _fail(zero, 'glErr__')]
        : ['$into := $documents'];
    switch (operation.resultKind) {
      case GLOperationKind.findMany:
        return [...resolved('GLDbDocuments(glResult__)', 'glDocuments__'), 'return GLDbDecodeAll(glDocuments__, ${type}FromStore)'];
      case GLOperationKind.findOne:
        return [
          ...resolved('GLDbDocuments(glResult__)', 'glDocuments__'),
          'return GLDbDecodeOne(glDocuments__, ${type}FromStore, ${_literal('${projection.query.tokenInfo.token}: more than one match')})',
        ];
      case GLOperationKind.updateOne:
      case GLOperationKind.deleteOne:
        return [
          _utils.constDecl('glDocument__', 'GLDbDocument(glResult__)'),
          _utils.ifStatement(condition: 'glDocument__ == nil', ifBlockStatements: ['return nil, nil']),
          ...resolved('[]$_doc{glDocument__}', 'glDocuments__'),
          'return GLDbDecodeOne(glDocuments__, ${type}FromStore, "")',
        ];
      case GLOperationKind.count:
        return ['return glInt(glResult__["n"])'];
      case GLOperationKind.exists:
        return ['return len(GLDbDocuments(glResult__)) > 0, nil'];
      case GLOperationKind.insertOne:
        return ['return ${_idDecoder(projection)}(glResult__["insertedId"])'];
      case GLOperationKind.insertMany:
        return ['return glList(${_idDecoder(projection)})(glResult__["insertedIds"])'];
      case GLOperationKind.updateMany:
      case GLOperationKind.deleteMany:
        return ['return ${_returnType(projection)}FromJson(glResult__)'];
      case GLOperationKind.upsert:
        final tag = grammar.storeTagOf(grammar.idFieldOf(operation.entity));
        return [
          tag == null ? 'glUpsertedId__ := glResult__["upsertedId"]' : 'glUpsertedId__, glErr__ := GLStore${tag.read.firstUp}(glResult__["upsertedId"])',
          if (tag != null) _fail(zero, 'glErr__'),
          _utils.ifStatement(condition: 'glUpsertedId__ != nil', ifBlockStatements: ['glResult__["upsertedId"] = fmt.Sprint(glUpsertedId__)']),
          'return ${_returnType(projection)}FromJson(glResult__)',
        ];
      case GLOperationKind.aggregate:
        if (field.type.isList) return ['return GLDbDecodeAll(GLDbDocuments(glResult__), ${type}FromStore)'];
        return [
          _utils.constDecl('glDocuments__', 'GLDbDocuments(glResult__)'),
          _utils.constDecl('glDocument__', '${_goLiteral(operation.aggregate!.emptyRow)}'),
          _utils.ifStatement(condition: 'len(glDocuments__) > 0', ifBlockStatements: ['glDocument__ = glDocuments__[0]']),
          'return ${type}FromStore(glDocument__)',
        ];
      case GLOperationKind.native:
        final native = operation.native!;
        if (native.command == GLNativeCommand.count) return ['return glInt(glResult__["n"])'];
        if (native.returnsDocuments) {
          if (field.type.isList) {
            return [...resolved('GLDbDocuments(glResult__)', 'glDocuments__'), 'return GLDbDecodeAll(glDocuments__, ${type}FromStore)'];
          }
          return [
            ...resolved('GLDbDocuments(glResult__)', 'glDocuments__'),
            'return GLDbDecodeOne(glDocuments__, ${type}FromStore, ${_literal('${projection.query.tokenInfo.token}: more than one result')})',
          ];
        }
        final element = field.type is GLListType ? (field.type as GLListType).type : field.type;
        final context = field.type.token == 'ID'
            ? grammar.idFieldOf(operation.entity)
            : GLField(name: field.name, type: element, arguments: [], directives: []);
        return ['return GLDbValues(${_literal(projection.operation.valuesPath!)}, glList(${serializer.codec.storeDecoder(element, field: context)}))(glResult__["values"])'];
    }
  }

  // ── @glResolved ─────────────────────────────────────────────────────────────

  String _keyType(GLResolver resolver) =>
      resolver.keyClassName ?? serializer.nonPointerType(_required(resolver.keyFields.single.type));

  String _valueType(GLResolvedCall call) => serializer.serializeType(grammar.resolverReturnType(call.resolver));

  String serializeResolverInterface(GLTypeDefinition entity, List<GLResolvedCall> calls) {
    final name = grammar.resolverInterfaceName(entity);
    String signature(GLResolvedCall call) {
      final key = _keyType(call.resolver);
      final value = _valueType(call);
      return call.resolver.batch
          ? '${call.method.firstUp}(ctx context.Context, dbctx GLDbContext, keys []$key) (map[$key]$value, error)'
          : '${call.method.firstUp}(ctx context.Context, dbctx GLDbContext, key $key) ($value, bool, error)';
    }

    return _file([_utils.interfaceDecl(name, calls.map(signature).toList())]);
  }

  String serializeKeyClass(GLResolver resolver) {
    final name = resolver.keyClassName!;
    return _file([
      _utils.structDecl(name, [
        for (final f in resolver.keyFields) '${f.codeName} ${serializer.nonPointerType(_required(f.type))}',
      ]),
    ]);
  }

  String _keyPart(GLResolver resolver, GLField field) =>
      'GLDbKeyPart(glDocument__, ${_literal(resolver.entity.token)}, ${_literal(grammar.storedNameOf(field))}, '
      '${serializer.codec.storeDecoder(_required(field.type), field: field)})';

  String _key(GLResolver resolver) {
    if (resolver.keyClassName == null) {
      final field = resolver.keyFields.single;
      return 'GLDbKey(${_literal(resolver.entity.token)}, ${_literal(grammar.storedNameOf(field))}, '
          '${serializer.codec.storeDecoder(_required(field.type), field: field)})';
    }
    final name = resolver.keyClassName!;
    final fields = resolver.keyFields;
    return _utils.functionLiteral(['glDocument__ $_doc'], [
      for (var i = 0; i < fields.length; i++) ...[
        'glKey${i}__, glFound__, glErr__ := ${_keyPart(resolver, fields[i])}',
        _utils.ifStatement(condition: 'glErr__ != nil || !glFound__', ifBlockStatements: ['return $name{}, false, glErr__']),
      ],
      'return $name{${[for (var i = 0; i < fields.length; i++) '${fields[i].codeName}: glKey${i}__'].join(', ')}}, true, nil',
    ], returns: '($name, bool, error)');
  }

  String _stepConstant(GLDataProjection projection, GLResolutionStep step) => 'gl${methodName(projection)}_${step.name}';

  String _readName(GLDataProjection projection, GLResolutionStep step) => 'read${methodName(projection)}_${step.name}';

  String resolveMethodName(GLDataProjection projection) => 'resolve${methodName(projection)}';

  String _documentsOf(GLResolutionStep step) => step.parent == null ? 'resolved' : 'documents_${step.parent!.name}';

  List<String> _resolveMethods(String className, GLDataProjection projection) {
    final steps = grammar.resolutionStepsOf(projection);
    if (steps.isEmpty) return const [];
    final statements = <String>['resolved := GLResolvingCopies(documents)'];
    for (final step in steps) {
      final resolve = _call(projection, step);
      if (!step.hasChildren) {
        statements.add(_utils.ifStatement(condition: '_, err := $resolve; err != nil', ifBlockStatements: ['return nil, err']));
        continue;
      }
      statements.add('path_${step.name}, err := $resolve');
      statements.add(_fail('nil'));
      statements.add('documents_${step.name} := '
          'GLResolvingDocuments(${_documentsOf(step)}, ${_literal(step.call.resolver.field.name.token)})');
    }
    statements.add('return resolved, nil');
    return [
      _method('c *$className', resolveMethodName(projection), ['ctx context.Context', 'documents []$_doc'], '([]$_doc, error)',
          statements),
      for (final step in steps)
        if (step.call.query != null) _readMethod(className, projection, step),
    ];
  }

  /// A generated resolver: one read for all the keys, grouped by the matched field.
  String _readMethod(String className, GLDataProjection projection, GLResolutionStep step) {
    final resolver = step.call.resolver;
    final relation = resolver.relation!;
    final matched = relation.matchedField;
    final key = _keyType(resolver);
    final decode = 'GLDbKey(${_literal(relation.target.token)}, ${_literal(grammar.storedNameOf(matched))}, '
        '${serializer.codec.storeDecoder(_required(matched.type), field: matched)})';
    final group = relation.many
        ? 'GLResolveGroupMany(rows, $decode)'
        : 'GLResolveGroupOne(rows, ${_literal('${resolver.entity.token}.${resolver.field.name.token}')}, $decode)';
    return _method('c *$className', _readName(projection, step), ['ctx context.Context', 'keys []$key'],
        '(map[$key]any, error)', [
      'stored, err := glEncList(${_encoder(_required(matched.type), field: matched)})(keys)',
      _fail('nil'),
      'glResult__, err := c.adapter.Execute(ctx, GLDbBind(${_stepConstant(projection, step)}, $_doc{"$glKeysSlot": stored}))',
      _fail('nil'),
      _utils.constDecl('rows', 'GLResolvingCopies(GLDbDocuments(glResult__))'),
      'return $group',
    ]);
  }

  String _call(GLDataProjection projection, GLResolutionStep step) {
    final resolver = step.call.resolver;
    final key = _keyType(resolver);
    final path = '${resolver.entity.token}.${resolver.field.name.token}';
    final String missing;
    switch (resolver.onMissing) {
      case GLMissingResult.nullValue:
        missing = 'GLResolveNull';
        break;
      case GLMissingResult.emptyList:
        missing = 'GLResolveEmpty([]any{})';
        break;
      case GLMissingResult.error:
        missing = 'GLResolveRequired(${_literal(path)})';
        break;
    }
    final above = step.parent == null ? 'c.client.path' : 'path_${step.parent!.name}';
    final read = step.call.query != null
        ? _utils.functionLiteral(['keys []$key', '_ GLResolutionPath'], ['return c.${_readName(projection, step)}(ctx, keys)'],
            returns: '(map[$key]any, error)')
        : _utils.functionLiteral(['keys []$key', 'below GLResolutionPath'], _invoke(projection, step),
            returns: '(map[$key]any, error)');
    return 'GLResolve(${_documentsOf(step)}, ${_literal(resolver.field.name.token)}, ${_literal(path)}, c.client.path, $above, '
        '${_key(resolver)}, $read, $missing)';
  }

  /// The call of a hand-written resolver, its values converted to their stored form.
  List<String> _invoke(GLDataProjection projection, GLResolutionStep step) {
    final resolver = step.call.resolver;
    final key = _keyType(resolver);
    final value = _valueType(step.call);
    final target = 'c.${_resolverVariable(resolver.entity)}.${step.call.method.firstUp}';
    final context =
        'GLDbContext{Client: c.client.within(below), Rows: c.client.Rows, Selection: ${_stepConstant(projection, step)}}';
    final found = resolver.batch
        ? '$target(ctx, $context, keys)'
        : 'GLResolveEach(keys, ${_utils.functionLiteral(['key $key'], ['return $target(ctx, $context, key)'], returns: '($value, bool, error)')})';
    return [
      'found, err := $found',
      _fail('nil'),
      'return GLResolveStored(found, ${_encoder(grammar.resolverReturnType(resolver), field: resolver.field)})',
    ];
  }
}
