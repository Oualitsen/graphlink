import 'package:graphlink/src/code_gen_utils.dart' show Interpolation;
import 'package:graphlink/src/dart_code_gen_utils.dart';
import 'package:graphlink/src/extensions.dart';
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
import 'package:graphlink/src/serializers/dart/dart_serializer.dart';

const _doc = 'Map<String, dynamic>';
const _tagFunction = 'Object? Function(Object?)';

/// The runtime classes and the file of the client that declares each.
const _runtime = {
  'GLDbAdapter': 'graph_link_data.dart',
  'GLDbBinder': 'graph_link_data.dart',
  'GLDbException': 'graph_link_data.dart',
  'GLQuery': 'graph_link_data.dart',
  'GLUpdate': 'graph_link_data.dart',
  'GLStore': 'graph_link_store.dart',
  'GLSelection': 'graph_link_resolving.dart',
  'GLDbContext': 'graph_link_resolving.dart',
  'GLResolving': 'graph_link_resolving.dart',
  'GLResolveException': 'graph_link_resolving.dart',
  'GLResolutionPath': 'graph_link_resolving.dart',
  'GraphLinkDataRows': 'graph_link_data_rows.dart',
  'GraphLinkDataClient': 'graph_link_data_client.dart',
  'GraphLinkDataQueries': 'graph_link_data_queries.dart',
  'GraphLinkDataMutations': 'graph_link_data_mutations.dart',
};

/// The Dart of the database client: the same members and commands as the TypeScript one, with `async` methods and
/// named parameters. Inputs are immutable classes with `toStore` / `writeTo` methods.
class DartDataSerializer {
  final DartSerializer serializer;

  DartDataSerializer(this.serializer);

  GLParser get grammar => serializer.grammar;

  DartCodeGenUtils get _utils => serializer.codeGenUtils;

  String _either(String condition, String yes, String no) =>
      _utils.ternaryOp(condition: condition, positiveStatement: yes, negativeStatement: no);

  String _literal(String value) => serializer.stringLiteral(value);

  static String fileName(String name) => '${name.toSnakeCase()}.dart';

  /// The file of every name the client generates, for the imports of its files.
  late final Map<String, String> _files = {
    for (final entry in _runtime.entries) entry.key: 'client/${entry.value}',
    for (final type in [...grammar.storeTypes, ...grammar.projectedStoreTypes, ...grammar.writeResultTypes])
      type.codeName: 'types/${serializer.getFileNameFor(type)}',
    for (final definition in grammar.enums.values) definition.codeName: 'enums/${serializer.getFileNameFor(definition)}',
    for (final input in [
      ...grammar.filterInputs,
      ...grammar.generatedComparisonTypes,
      ...grammar.patchInputs,
      ...grammar.generatedUpdateTypes.keys,
      ...grammar.documentShapes.keys,
    ])
      input.codeName: 'inputs/${serializer.getFileNameFor(input)}',
    for (final options in grammar.optionsTypes.values) options.name: 'inputs/${fileName(options.name)}',
    for (final entity in grammar.resolverInterfaces.keys)
      grammar.resolverInterfaceName(entity): 'resolvers/${fileName(grammar.resolverInterfaceName(entity))}',
    for (final calls in grammar.resolverInterfaces.values)
      for (final call in calls)
        if (call.resolver.keyClassName != null) call.resolver.keyClassName!: 'resolvers/${fileName(call.resolver.keyClassName!)}',
  };

  /// [body] with the imports of the generated names it mentions, besides [own].
  String _withImports(String body, {String? own}) {
    final files = {
      for (final entry in _files.entries)
        if (entry.key != own && RegExp('\\b${RegExp.escape(entry.key)}\\b').hasMatch(body)) entry.value,
    };
    return [for (final file in files) serializer.serializeImport('${serializer.importPrefix}/$file'), '', body].join('\n');
  }

  /// The imports of the runtime file [fileName] for what it mentions of the client.
  String runtimeFile(String fileName, String body) => _withImports(body, own: _runtime.entries
      .firstWhere((e) => e.value == fileName, orElse: () => const MapEntry('', ''))
      .key)
      .replaceAll(RegExp("import '[^']*/client/$fileName';\n"), '');

  String _method(String returnType, String name, List<String> arguments, List<String> statements) =>
      _utils.createMethod(returnType: returnType, methodName: name, arguments: arguments, namedArguments: false, statements: statements);

  GLType _nonNull(GLType type) {
    if (!type.nullable) return type;
    if (type is GLListType) return GLListType(type.type, false, wrapper: type.wrapper, wrapperImport: type.wrapperImport);
    return GLType(type.tokenInfo, false, wrapper: type.wrapper, wrapperImport: type.wrapperImport, externalImport: type.externalImport);
  }

  Set<String> _locals = const {};

  /// Builds a method body that declares [locals] (parameters and variables), so a member of the same name is still reached through `this`.
  List<String> _within(Set<String> locals, List<String> Function() body) {
    final outer = _locals;
    _locals = locals;
    try {
      return body();
    } finally {
      _locals = outer;
    }
  }

  String _member(GLField field) => _locals.contains(field.codeName) ? 'this.${field.codeName}' : field.codeName;

  /// The stored key `prefix + name`, followed by the value of [then] when it is given.
  String _prefixed(String name, {String? then}) {
    final quoted = _literal(name);
    return _utils.interpolate([
      const Interpolation('prefix'),
      quoted.substring(1, quoted.length - 1),
      if (then != null) Interpolation(then),
    ]);
  }

  /// [name] once it is known not to be null.
  String _present(GLField field) => field.type.nullable ? '${_member(field)}!' : _member(field);

  /// The methods the plain input path adds to [input]: what a filter, a patch or a document stores.
  List<String> inputMethods(GLInputDefinition input) {
    final kind = grammar.dataInputKindOf(input);
    if (kind == null) return documentMethods(input);
    final methods = _dataMethods(input, kind);
    final text = methods.join('\n');
    for (final entry in _runtime.entries) {
      if (RegExp('\\b${entry.key}\\b').hasMatch(text)) {
        input.addImport('${serializer.importPrefix}/client/${entry.value}');
      }
    }
    return methods;
  }

  List<String> _dataMethods(GLInputDefinition input, GLDataInputKind kind) {
    switch (kind) {
      case GLDataInputKind.geoCompanion:
        return [_method(_doc, 'toStore', [], _geoCompanion(input))];
      case GLDataInputKind.geoComparison:
        return [
          _method('$_doc?', 'toStore', [], _within({'operators'}, () => [
            _utils.constDecl('operators', '<String, dynamic>{}'),
            for (final f in input.fields) _geoOperatorMerge(input, f),
            'return ${_either('operators.isEmpty', 'null', 'operators')};',
          ])),
        ];
      case GLDataInputKind.comparison:
        return [
          _method('$_doc?', 'toStore', ['$_tagFunction tag'], _within({'tag', 'operators'}, () => [
            _utils.constDecl('operators', '<String, dynamic>{}'),
            for (final f in input.fields) ..._requirement(input, f),
            for (final f in input.fields) _operator(input, f),
            'return ${_either('operators.isEmpty', 'null', 'operators')};',
          ])),
        ];
      case GLDataInputKind.filter:
        return [
          _method(_doc, 'toStore', ["[String prefix = '']"], [
            _utils.constDecl('query', 'GLQuery()'),
            'writeTo(query, prefix);',
            'return query.toMap();',
          ]),
          _method('void', 'writeTo', ['GLQuery query', 'String prefix'], _within({'query', 'prefix'}, () => [
            for (final f in input.fields)
              if (grammar.filterMemberOf(f)!.kind != GLFilterMemberKind.operators) _write(input, f),
          ])),
        ];
      case GLDataInputKind.edit:
        return [_writeEdit(input)];
      case GLDataInputKind.update:
        return [
          _method('void', 'writeTo', ['GLUpdate update', 'String key', '$_tagFunction tag'],
              _within({'update', 'key', 'tag'}, () => [for (final f in input.fields) _updateOperator(input, f)])),
        ];
      case GLDataInputKind.patch:
        return [
          _method(_doc, 'toStore', [], [
            _utils.constDecl('update', 'GLUpdate()'),
            "writeTo(update, '');",
            'return update.toMap();',
          ]),
          _method('void', 'writeTo', ['GLUpdate update', 'String prefix'],
              _within({'update', 'prefix'}, () => [for (final f in input.fields) _patchMember(input, f)])),
        ];
    }
  }

  List<String> _requirement(GLInputDefinition input, GLField field) {
    final needed = grammar.requiredMemberOf(input, field);
    if (needed == null) return const [];
    return [
      _utils.ifStatement(
          condition: '${_member(field)} != null && ${_member(needed)} == null',
          ifBlockStatements: ["throw const GLDbException('${field.name.token} needs ${needed.name.token}');"])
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
        final value = _stored(input, member.entityField!, field.type, name);
        if (operators.isEmpty) return 'query.field($key, $value, null);';
        final other = operators.single;
        if (grammar.isGeoValueField(member.entityField!)) {
          return 'query.field($key, ${_either('${_member(other)} != null', 'null', value)}, '
              '${_member(other)}?.toStore());';
        }
        return 'query.field($key, $value, ${_member(other)}?.toStore(${_tagger(member.entityField!)}));';
      case GLFilterMemberKind.nested:
        final nested = member.elementMatch
            ? 'query.elementMatch($key, ${_literal(grammar.store.dialect.elementMatch)}, ${_present(field)}.toStore());'
            : '${_present(field)}.writeTo(query, ${_prefixed(grammar.nestedStoredPrefixOf(member.entityField!))});';
        return _utils.ifStatement(condition: '$name != null', ifBlockStatements: [nested]);
      case GLFilterMemberKind.and:
      case GLFilterMemberKind.or:
        final method = member.kind == GLFilterMemberKind.and ? 'and' : 'or';
        return _utils.ifStatement(
            condition: '$name != null',
            ifBlockStatements: ['query.$method([for (final filter in ${_present(field)}) filter.toStore(prefix)]);']);
      case GLFilterMemberKind.not:
        return _utils.ifStatement(condition: '$name != null', ifBlockStatements: ['query.not(${_present(field)}.toStore(prefix));']);
      case GLFilterMemberKind.operators:
        throw StateError('written with its equality member');
    }
  }

  String _tagged(GLInputDefinition input, GLType of, String source) =>
      'tag(${serializer.inStoreForm(() => serializer.toJsonExpr(_nonNull(of), source, context: input))})';

  String _encodedList(GLListType type, String name, String Function(GLType of, String source) encode) =>
      'GLQuery.list($name, (element) => ${encode(type.type, 'element')})';

  String _operator(GLInputDefinition input, GLField field) {
    final operator = grammar.filterOperatorOf(field)!;
    final name = _present(field);
    final type = field.type;
    final String value;
    var key = _literal(operator == GLFilterOperator.isNull ? grammar.store.dialect.isNullKey : grammar.store.dialect.filterOperator(operator));
    switch (operator) {
      case GLFilterOperator.isNull:
        value = _utils.ternaryOp(
            condition: name,
            positiveStatement: '{${_literal(grammar.store.dialect.isNullCondition(true).keys.single)}: null}',
            negativeStatement: '{${_literal(grammar.store.dialect.isNullCondition(false).keys.single)}: null}');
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
        condition: '${_member(field)} != null',
        ifBlockStatements: ['operators[$key] = $value;']);
  }

  /// A member of a geo comparison type: merge the companion's fragment, which is keyed with its own operator.
  String _geoOperatorMerge(GLInputDefinition input, GLField field) => _utils.ifStatement(
      condition: '${_member(field)} != null',
      ifBlockStatements: ['operators.addAll(${_member(field)}!.toStore());']);

  /// The operand of a geo companion field, in the store form of its geometry field.
  String _geoOperand(GLInputDefinition input, GLField field) => _stored(input, field, field.type, _member(field));

  /// The fragment a geo companion produces: the operator key and its operand. A flat operator (`$near`) holds the
  /// first operand under the key and the rest as sibling keys; a `$geoWithin` operator nests a one- or two-operand
  /// shape.
  List<String> _geoCompanion(GLInputDefinition input) {
    final operator = grammar.geoCompanionOperatorOf(input)!;
    final dialect = grammar.store.dialect;
    final key = _literal(dialect.geoOperatorKey(operator));
    final shape = dialect.geoWithinShape(operator);
    final fields = input.fields;
    if (shape == null && grammar.isGeoJsonCompanion(input)) {
      return [
        _utils.constDecl('geometry', '<String, dynamic>{${_literal(r'$geometry')}: ${_geoOperand(input, fields.first)}}'),
        for (final f in fields.skip(1))
          _utils.ifStatement(
              condition: '${_member(f)} != null',
              ifBlockStatements: ['geometry[${_literal('\$${f.name.token}')}] = ${_geoOperand(input, f)};']),
        'return {$key: geometry};',
      ];
    }
    if (shape == null) {
      return [
        _utils.constDecl('operators', '<String, dynamic>{$key: ${_geoOperand(input, fields.first)}}'),
        for (final f in fields.skip(1))
          _utils.ifStatement(
              condition: '${_member(f)} != null',
              ifBlockStatements: ['operators[${_literal('\$${f.name.token}')}] = ${_geoOperand(input, f)};']),
        'return operators;',
      ];
    }
    final value = fields.length == 1
        ? _geoOperand(input, fields.single)
        : '[${fields.map((f) => _geoOperand(input, f)).join(', ')}]';
    return ['return {$key: {${_literal(shape)}: $value}};'];
  }

  /// `toStore` of an input an insert takes; empty for the other inputs. A null member is left out of the document.
  List<String> documentMethods(GLInputDefinition input) {
    final shape = grammar.documentShapes[input];
    if (shape == null) return const [];
    if (shape.hasColumns || shape.members.any((m) => grammar.storeTagOf(m.target) != null)) {
      input.addImport('${serializer.importPrefix}/client/graph_link_store.dart');
    }
    return [
      _method(_doc, 'toStore', [], _within({'document'}, () => [
        _utils.constDecl('document', '<String, dynamic>{}'),
        for (final member in shape.members) _documentMember(input, member),
        'return ${shape.hasColumns ? 'GLStore.flat(document)' : 'document'};',
      ])),
    ];
  }

  String _documentMember(GLInputDefinition input, GLDocumentMember member) {
    final name = _member(member.field);
    final put = 'document[${_literal(member.storedName)}] = ${_stored(input, member.target, member.field.type, name)};';
    if (!member.field.type.nullable) return put;
    return _utils.ifStatement(condition: '$name != null', ifBlockStatements: [put]);
  }

  /// [value], of type [type], as [entityField] stores it.
  String _stored(GLInputDefinition? context, GLField entityField, GLType type, String value) => serializer.inStoreForm(
      () => serializer.forField(entityField, () => serializer.toJsonExpr(type, value, context: context)));

  String _tagger(GLField entityField) {
    final tag = grammar.storeTagOf(entityField);
    return tag == null ? '(value) => value' : 'GLStore.${tag.write}';
  }

  String _writeEdit(GLInputDefinition input) {
    final names = _within({'update', 'key', 'prefix'}, () => [
      _member(input.getFieldByName('filter')!),
      _member(input.getFieldByName('patch')!),
    ]);
    final filter = names[0];
    final patch = names[1];
    return _method('void', 'writeTo', ['GLUpdate update', 'String key'],
        ['update.edit(key, $filter.toStore(), (prefix) => $patch.writeTo(update, prefix));']);
  }

  String _patchMember(GLInputDefinition input, GLField field) {
    final member = grammar.patchMemberOf(field)!;
    final name = _member(field);
    final present = _present(field);
    final key = _prefixed(member.storedName);
    final set = _literal(grammar.store.dialect.setOperator);
    final nestedPrefix = grammar.nestedStoredPrefixOf(member.entityField);
    final nested = _prefixed(nestedPrefix);
    final String statement;
    switch (member.kind) {
      case GLPatchMemberKind.set:
        statement = 'update.add($set, $key, ${_stored(input, member.entityField, _nonNull(field.type), present)});';
        break;
      case GLPatchMemberKind.update:
        statement = '$present.writeTo(update, $key, ${_tagger(member.entityField)});';
        break;
      case GLPatchMemberKind.nested:
        statement = '$present.writeTo(update, $nested);';
        break;
      case GLPatchMemberKind.replace:
        statement = member.columnKeys.isEmpty
            ? 'update.add($set, $key, ${_stored(input, member.entityField, _nonNull(field.type), present)});'
            : 'update.replace($set, ${_literal(_unsetOperator())}, $nested, $present.toStore(), ${_keys(member)});';
        break;
      case GLPatchMemberKind.unset:
        statement = member.columnKeys.isEmpty
            ? '$present.writeTo(update, $key, ${_tagger(member.entityField)});'
            : _utils.forEachLoop(
                variable: 'column',
                iterable: _keys(member),
                statements: ['$present.writeTo(update, ${_prefixed(nestedPrefix, then: 'column')}, ${_tagger(member.entityField)});']);
        break;
    }
    if (!field.type.nullable) return statement;
    return _utils.ifStatement(condition: '$name != null', ifBlockStatements: [statement]);
  }

  String _unsetOperator() => grammar.store.dialect.updateTerm(GLPatchOperator.unset).name;

  String _keys(GLPatchMember member) => '[${member.columnKeys.map(_literal).join(', ')}]';

  String _updateOperator(GLInputDefinition input, GLField field) {
    final operator = grammar.patchOperatorOf(field)!;
    if (operator.isElementEdit) {
      final present = _present(field);
      return _utils.ifStatement(condition: '${_member(field)} != null', ifBlockStatements: [
        if (grammar.optionalListUpdates.contains(input)) 'update.requireList(key);',
        operator == GLPatchOperator.update
            ? '$present.writeTo(update, key);'
            : 'update.editAll(key, (prefix) => $present.writeTo(update, prefix));'
      ]);
    }
    final term = grammar.store.dialect.updateTerm(operator);
    final name = _member(field);
    final present = _present(field);
    final type = field.type;
    var condition = '$name != null';
    final String value;
    switch (operator) {
      case GLPatchOperator.unset:
        condition = '$name == true';
        value = "''";
        break;
      case GLPatchOperator.pop:
        value = '$present.store';
        break;
      default:
        final document = grammar.inputs.containsKey(type.firstType.token);
        String stored(GLType of, String source) => document ? 'tag($source.toStore())' : _tagged(input, of, source);
        value = type is GLListType ? _encodedList(type, present, stored) : stored(type, present);
    }
    final method = term.each ? 'addEach' : 'add';
    return _utils.ifStatement(condition: condition, ifBlockStatements: ['update.$method(${_literal(term.name)}, key, $value);']);
  }

  /// The sort field enums hold their stored path, the sort direction and pop position enums the value of the store.
  String serializeStoreEnum(GLEnumDefinition definition) {
    final dialect = grammar.store.dialect;
    final sortField = definition.token != sortDirectionEnumName && definition.token != popPositionEnumName;
    String literal(GLEnumValue value) {
      if (sortField) return _literal(grammar.sortPathOf(value)!);
      final order = grammar.sortOrderOf(value);
      return '${order != null ? dialect.sortDirection(order) : dialect.popValue(grammar.popPositionOf(value)!)}';
    }

    return _utils.createEnum(
      enumName: definition.codeName,
      enumValues: [for (final value in definition.values) '${value.codeName}(${literal(value)})'],
      methods: [
        _utils.createMethod(
            methodName: definition.codeName, isConst: true, namedArguments: false, positionalArguments: ['this.store']),
        '',
        'final ${sortField ? 'String' : 'int'} store;',
      ],
    );
  }

  String serializeOptions(GLOptionsType options) {
    final name = options.name;
    final direction = grammar.enums[sortDirectionEnumName]!.codeName;
    String setter(String method, List<String> arguments, List<String> statements) =>
        _method(name, method, arguments, [...statements, 'return this;']);
    return _withImports(
        _utils.createClass(className: name, statements: [
          'final _sorts = <List<Object>>[];',
          if (options.paging) ...['int? _limit;', 'int? _skip;'],
          if (options.timezone) 'String? _timezone;',
          '',
          setter('sort', ['${options.sortFields.codeName} field', '$direction direction'], ['_sorts.add([field.store, direction.store]);']),
          if (options.paging)
            for (final paging in ['limit', 'skip']) setter(paging, ['int? $paging'], ['_$paging = $paging;']),
          if (options.timezone) setter('timezone', ['String? timezone'], ['_timezone = timezone;']),
          _method(_doc, 'toStore', [], [
            'return ${_utils.block([
                  "'sort': ${_either('_sorts.isEmpty', 'null', '[..._sorts]')},",
                  if (options.paging) ...["'limit': _limit,", "'skip': _skip,"],
                  if (options.timezone) "'timezone': _timezone,",
                ])};',
          ]),
        ]),
        own: name);
  }

  // ── Operations ──────────────────────────────────────────────────────────────

  List<GLTypeDefinition> resolvedEntitiesOf(List<GLDataProjection> operations) =>
      grammar.handWrittenEntitiesOf(operations);

  bool _resolves(List<GLDataProjection> operations) =>
      operations.any((operation) => grammar.resolvedCallsOf(operation).isNotEmpty);

  String _resolverVariable(GLTypeDefinition entity) => grammar.resolverInterfaceName(entity).firstLow;

  /// A Dart literal of a command template or a selection; `$` is escaped.
  String _dartLiteral(Object? value) {
    if (value == null) return 'null';
    if (value is String) return _literal(value);
    if (value is Map) {
      return '<String, dynamic>{${value.entries.map((e) => '${_literal(e.key as String)}: ${_dartLiteral(e.value)}').join(', ')}}';
    }
    if (value is List) return '<dynamic>[${value.map(_dartLiteral).join(', ')}]';
    return '$value';
  }

  /// The class of the client methods for the operations of one root: queries, mutations or rows.
  String serializeOperations(String className, List<GLDataProjection> operations) {
    final entities = resolvedEntitiesOf(operations);
    final fields = [
      'GLDbAdapter _adapter',
      if (_resolves(operations)) ...[
        'GraphLinkDataClient _client',
        for (final entity in entities) '${grammar.resolverInterfaceName(entity)} _${_resolverVariable(entity)}',
      ],
    ];
    final body = [
      for (final operation in operations)
        'const $_doc ${_constantName(operation)} = ${_dartLiteral(grammar.commandOf(operation))};',
      for (final operation in operations)
        for (final step in grammar.resolutionStepsOf(operation))
          if (step.call.query == null)
            'const ${_stepConstant(operation, step)} = GLSelection(<String, String?>{'
                '${step.call.selection.entries.map((e) => '${_literal(e.key)}: ${e.value == null ? 'null' : _literal(e.value!)}').join(', ')}});'
          else
            'const $_doc ${_stepConstant(operation, step)} = ${_dartLiteral(grammar.relationCommandOf(step.call.query!))};',
      '',
      _utils.createClass(className: className, statements: [
        for (final field in fields) 'final $field;',
        '',
        _utils.createMethod(
            methodName: className,
            namedArguments: false,
            positionalArguments: [for (final field in fields) 'this.${field.split(' ').last}']),
        for (final operation in operations) ...[_operationMethod(operation), ..._resolveMethods(operation)],
      ]),
    ].join('\n');
    return _withImports(body, own: className);
  }

  /// [classes] maps each field of the client to the class of its operations and what they call.
  String serializeClient(Map<String, MapEntry<String, List<GLDataProjection>>> classes) {
    final entities = resolvedEntitiesOf([for (final operations in classes.values) ...operations.value]);
    final rows = entities.isNotEmpty;
    String construct(MapEntry<String, List<GLDataProjection>> operations) {
      final used = resolvedEntitiesOf(operations.value);
      final arguments = [
        'adapter',
        if (_resolves(operations.value)) ...['this', ...used.map(_resolverVariable)],
      ];
      return '${operations.key}(${arguments.join(', ')})';
    }

    final named = [
      for (final entity in entities) 'required this.${_resolverVariable(entity)}',
      if (rows) 'this.path = GLResolutionPath.none',
    ];
    return _withImports(
        _utils.createClass(className: 'GraphLinkDataClient', statements: [
          'final GLDbAdapter adapter;',
          for (final entity in entities) 'final ${grammar.resolverInterfaceName(entity)} ${_resolverVariable(entity)};',
          if (rows) ...[
            'final GLResolutionPath path;',
            '/// Reads of stored fields only: what a resolver uses.',
            'late final GraphLinkDataRows rows = GraphLinkDataRows(adapter);',
          ] else if (grammar.resolvers.isNotEmpty)
            'final GLResolutionPath path = GLResolutionPath.none;',
          for (final entry in classes.entries) 'late final ${entry.value.key} ${entry.key} = ${construct(entry.value)};',
          '',
          _utils.createMethod(
              methodName: 'GraphLinkDataClient',
              namedArguments: false,
              positionalArguments: ['this.adapter', if (rows) '{${named.join(', ')}}']),
          if (rows) ...[
            '',
            '/// The same client, for a resolver: reading through it cannot loop back into [below].',
            _method('GraphLinkDataClient', 'within', ['GLResolutionPath below'], [
              'return GraphLinkDataClient(adapter, ${[
                for (final entity in entities) '${_resolverVariable(entity)}: ${_resolverVariable(entity)}',
                'path: below',
              ].join(', ')});',
            ]),
          ],
        ]),
        own: 'GraphLinkDataClient');
  }

  String methodName(GLDataProjection projection) => projection.query.tokenInfo.token;

  String _constantName(GLDataProjection projection) => '_gl${methodName(projection).firstUp}';

  String _parameter(GLDataProjection projection, GLArgumentDefinition argument) {
    if (projection.operation.native != null) return argument.codeName;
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
        return 'List<$result>';
      case GLOperationKind.findOne:
      case GLOperationKind.updateOne:
      case GLOperationKind.deleteOne:
        return '$result?';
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
        return field.type.isList ? 'List<$result>' : result!;
      case GLOperationKind.native:
        final native = projection.operation.native!;
        if (native.returnsDocuments) return field.type.isList ? 'List<$result>' : '$result?';
        if (native.command == GLNativeCommand.count) return 'int';
        return serializer.serializeType(field.type);
    }
  }

  /// Named parameters: required unless nullable.
  List<String> _arguments(GLDataProjection projection) {
    final options = grammar.optionsTypeOf(projection.operation);
    return [
      for (final argument in grammar.parametersOf(projection))
        '${argument.type.nullable ? '' : 'required '}${serializer.serializeType(argument.type)} ${_parameter(projection, argument)}',
      if (options != null) '${options.name}? options',
    ];
  }

  String _operationMethod(GLDataProjection projection) {
    final native = projection.operation.native != null;
    final aggregate = projection.operation.aggregate != null;
    final writes = projection.operation.native?.command.isWrite ?? false;
    final command = 'GLDbBinder.bind(${_constantName(projection)}, glVariables__)';
    final arguments = _arguments(projection);
    return _utils.createMethod(
        async: true,
        methodName: methodName(projection),
        arguments: arguments.isEmpty ? [] : arguments,
        returnType: 'Future<${_returnType(projection)}>',
        statements: [
          _utils.constDecl('glVariables__', '<String, dynamic>{}'),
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
          _utils.constDecl('glResult__', 'await _adapter.execute(${native || aggregate ? "{'native': ${writes ? 'glBound__' : command}}" : command})'),
          ..._decode(projection),
        ]);
  }

  /// A native write is refused when its bound filter or update is empty, as a built write is.
  List<String> _guardNative(GLDataProjection projection) {
    final native = projection.operation.native!;
    if (!native.command.isWrite) return const [];
    final statements = native.statementKey == null ? 'null' : _literal(native.statementKey!);
    String guard(String method, String key) =>
        'GLDbBinder.$method(GLDbBinder.part(glBound__, $statements, ${_literal(key)}), ${_literal(methodName(projection))});';
    return [
      if (projection.operation.rejectsEmptyFilter) guard('requireFilter', native.filterKey),
      if (native.updateKey != null) guard('requireUpdate', native.updateKey!),
    ];
  }

  String _throwIf(String condition, String message, {bool decode = false}) => _utils.ifStatement(
      condition: condition,
      ifBlockStatements: ['throw const GLDbException${decode ? '.decode' : ''}(${_literal(message)});']);

  List<String> _bindFilter(GLDataProjection projection) {
    final operation = projection.operation;
    final filter = operation.filter;
    final passed = projection.passes(filter);
    if (!passed && !operation.rejectsEmptyFilter) return const [];
    final nullable = !passed || filter!.type.nullable;
    return [
      _utils.constDecl('glWhere__', '${passed ? (nullable ? 'filter?.toStore()' : 'filter.toStore()') : 'null'}', type: nullable ? '$_doc?' : _doc),
      if (operation.rejectsEmptyFilter)
        _throwIf(nullable ? 'glWhere__ == null || GLQuery.matchesAll(glWhere__)' : 'GLQuery.matchesAll(glWhere__)',
            '${methodName(projection)}: the filter is empty or matches every document'),
      "glVariables__['filter'] = glWhere__;",
    ];
  }

  List<String> _bindHaving(GLDataProjection projection) {
    final having = projection.operation.having;
    if (!projection.passes(having)) return const [];
    return ["glVariables__['$glHavingSlot'] = ${having!.type.nullable ? 'having?.toStore()' : 'having.toStore()'};"];
  }

  String _nativeValue(GLDataProjection projection, GLArgumentDefinition argument, String name) {
    final field = argument.type.firstType.token == 'ID'
        ? grammar.idFieldOf(projection.operation.entity)
        : GLField(name: argument.tokenInfo, type: argument.type, arguments: [], directives: []);
    return serializer.inStoreForm(() => serializer.forField(field, () => serializer.toJsonExpr(argument.type, name, context: null),
            tag: projection.operation.native?.tagOf(argument)));
  }

  List<String> _bindNative(GLDataProjection projection) => [
        for (final argument in grammar.parametersOf(projection))
          'glVariables__[${_literal(argument.bareName)}] = ${_nativeValue(projection, argument, _parameter(projection, argument))};'
      ];

  List<String> _bindPatch(GLDataProjection projection) {
    final operation = projection.operation;
    if (operation.patch == null) return const [];
    final setOnInsert = grammar.store.dialect.updateTerm(GLPatchOperator.setOnInsert).name;
    return [
      if (operation.editsElements) ...[
        _utils.constDecl('glUpdate__', 'GLUpdate()'),
        "patch.writeTo(glUpdate__, '');",
        if (operation.kind == GLOperationKind.upsert) 'glUpdate__.refuseInsert(${_literal(methodName(projection))});',
        _utils.constDecl('glChanges__', 'glUpdate__.toMap()'),
        "glVariables__['$glArrayFiltersSlot'] = glUpdate__.arrayFilters();",
        "glVariables__['filter'] = glUpdate__.guard(glWhere__);",
      ] else
        _utils.constDecl('glChanges__', 'patch.toStore()'),
      if (operation.rejectsSetOnInsert)
        _throwIf('glChanges__.containsKey(${_literal(setOnInsert)})', '${methodName(projection)}: setOnInsert only applies to an upsert'),
      if (operation.kind == GLOperationKind.upsert)
        'GLDbBinder.requireInsertable(glWhere__, glChanges__, ${_dartLiteral(grammar.requiredStoredPathsOf(operation.entity))}, ${_literal(methodName(projection))});',
      "glVariables__['patch'] = glChanges__;",
    ];
  }

  List<String> _bindDocument(GLDataProjection projection) {
    final document = projection.operation.document;
    if (document == null) return const [];
    final name = _parameter(projection, document);
    if (projection.operation.kind == GLOperationKind.insertOne) {
      return ["glVariables__['$glDocumentSlot'] = $name.toStore();"];
    }
    return [
      _utils.ifStatement(condition: '$name.isEmpty', ifBlockStatements: ['return [];']),
      "glVariables__['$glDocumentsSlot'] = [for (final glItem__ in $name) glItem__.toStore()];",
    ];
  }

  List<String> _bindOptions(GLDataProjection projection) {
    final options = grammar.optionsTypeOf(projection.operation);
    if (options == null) return const [];
    return [
      _utils.constDecl('glStore__', 'GLDbBinder.options(options?.toStore(), ${_dartLiteral(options.tieBreakers)})'),
      "glVariables__['options'] = glStore__;",
      if (options.paging) _utils.ifStatement(condition: 'GLDbBinder.noRows(glStore__)', ifBlockStatements: ['return [];']),
      if (projection.operation.aggregate?.grouped ?? false) "glVariables__['$glSortDocumentSlot'] = GLDbBinder.sortDocument(glStore__?['sort']);",
      if (projection.operation.kind == GLOperationKind.findOne)
        "glVariables__['$glMatchLimitSlot'] = glStore__ != null && glStore__['sort'] != null ? 1 : 2;",
    ];
  }

  String _readId(GLDataProjection projection, String stored) {
    final id = grammar.idFieldOf(projection.operation.entity);
    return serializer.inStoreForm(() => serializer.forField(id, () => serializer.fromJsonExpr(id.type, stored)));
  }

  String _decodeAll(String type, String documents) => 'return [for (final glDocument__ in $documents) $type.fromStore(glDocument__)];';

  List<String> _decodeFirst(GLDataProjection projection, String type, String documents, String tooMany) => [
        _utils.constDecl('glDocuments__', 'GLDbBinder.documents(glResult__)'),
        _throwIf('glDocuments__.length > 1', '${methodName(projection)}: $tooMany', decode: true),
        'return ${_utils.ternaryOp(condition: 'glDocuments__.isEmpty', positiveStatement: 'null', negativeStatement: '$type.fromStore($documents.first)')};',
      ];

  List<String> _decode(GLDataProjection projection) {
    final operation = projection.operation;
    final field = operation.field;
    final resolves = grammar.resolvedCallsOf(projection).isNotEmpty;
    String resolved(String documents) => resolves ? '(await ${resolveMethodName(projection)}($documents))' : documents;
    final type = projection.resultType?.codeName;
    switch (operation.resultKind) {
      case GLOperationKind.findMany:
        return [_decodeAll(type!, resolved('GLDbBinder.documents(glResult__)'))];
      case GLOperationKind.findOne:
        return _decodeFirst(projection, type!, resolved('glDocuments__'), 'more than one match');
      case GLOperationKind.updateOne:
      case GLOperationKind.deleteOne:
        final one = resolves ? '${resolved('[glDocument__]')}.first' : 'glDocument__';
        return [
          _utils.constDecl('glDocument__', 'GLDbBinder.document(glResult__)'),
          'return ${_utils.ternaryOp(condition: 'glDocument__ == null', positiveStatement: 'null', negativeStatement: '$type.fromStore($one)')};',
        ];
      case GLOperationKind.count:
        return ["return (glResult__['n'] as num).toInt();"];
      case GLOperationKind.exists:
        return ['return GLDbBinder.documents(glResult__).isNotEmpty;'];
      case GLOperationKind.insertOne:
        return ["return ${_readId(projection, "glResult__['insertedId']")};"];
      case GLOperationKind.insertMany:
        return ["return [for (final glId__ in glResult__['insertedIds'] as List<dynamic>) ${_readId(projection, 'glId__')}];"];
      case GLOperationKind.updateMany:
      case GLOperationKind.deleteMany:
        return ['return ${_returnType(projection)}.fromJson(glResult__);'];
      case GLOperationKind.upsert:
        final tag = grammar.storeTagOf(grammar.idFieldOf(operation.entity));
        const upsertedId = "glResult__['upsertedId']";
        final read = tag == null ? upsertedId : serializer.readTagged(tag, upsertedId);
        return [
          _utils.constDecl('glUpsertedId__', '$read'),
          "return ${_returnType(projection)}.fromJson({...glResult__, 'upsertedId': glUpsertedId__?.toString()});",
        ];
      case GLOperationKind.aggregate:
        if (field.type.isList) return [_decodeAll(type!, 'GLDbBinder.documents(glResult__)')];
        return [
          _utils.constDecl('glDocuments__', 'GLDbBinder.documents(glResult__)'),
          'return $type.fromStore(${_utils.ternaryOp(condition: 'glDocuments__.isEmpty', positiveStatement: _dartLiteral(operation.aggregate!.emptyRow), negativeStatement: 'glDocuments__.first')});',
        ];
      case GLOperationKind.native:
        final native = operation.native!;
        if (native.command == GLNativeCommand.count) return ["return (glResult__['n'] as num).toInt();"];
        if (native.returnsDocuments) {
          if (field.type.isList) return [_decodeAll(type!, resolved('GLDbBinder.documents(glResult__)'))];
          return _decodeFirst(projection, type!, resolved('glDocuments__'), 'more than one result');
        }
        final context = field.type.token == 'ID'
            ? grammar.idFieldOf(operation.entity)
            : GLField(name: field.name, type: field.type, arguments: [], directives: []);
        const values = "glResult__['values']";
        final read = serializer.inStoreForm(() => serializer.forField(context, () => serializer.fromJsonExpr(field.type, values)));
        return ["return GLStore.field('${operation.valuesPath}', $values, () => $read);"];
    }
  }

  // ── @glResolved ─────────────────────────────────────────────────────────────

  String _keyType(GLResolver resolver) =>
      resolver.keyClassName ?? serializer.serializeType(_nonNull(resolver.keyFields.single.type));

  String _valueType(GLResolvedCall call) => serializer.serializeType(grammar.resolverReturnType(call.resolver));

  String _nullable(String type) => type.endsWith('?') ? type : '$type?';

  String serializeResolverInterface(GLTypeDefinition entity, List<GLResolvedCall> calls) {
    final name = grammar.resolverInterfaceName(entity);
    String signature(GLResolvedCall call) {
      final key = _keyType(call.resolver);
      final batch = call.resolver.batch;
      return _utils.createMethod(
          returnType: 'Future<${batch ? 'Map<$key, ${_valueType(call)}>' : _nullable(_valueType(call))}>',
          methodName: call.method,
          namedArguments: false,
          arguments: ['GLDbContext context', batch ? 'List<$key> keys' : '$key key']);
    }

    return _withImports('abstract ${_utils.createClass(className: name, statements: calls.map(signature).toList())}', own: name);
  }

  String serializeKeyClass(GLResolver resolver) {
    final name = resolver.keyClassName!;
    final fields = resolver.keyFields;
    String typeOf(GLField field) => serializer.serializeType(_nonNull(field.type));
    final body = _utils.createClass(className: name, statements: [
      for (final f in fields) 'final ${typeOf(f)} ${f.codeName};',
      '',
      _utils.createMethod(methodName: name, isConst: true, arguments: [for (final f in fields) 'required this.${f.codeName}']),
      '',
      '/// Null when a part of the key is null.',
      _method('static $name?', 'of', [for (final f in fields) '${typeOf(f)}? ${f.codeName}'], [
        'return ${_utils.ternaryOp(
          condition: fields.map((f) => '${f.codeName} == null').join(' || '),
          positiveStatement: 'null',
          negativeStatement: '$name(${fields.map((f) => '${f.codeName}: ${f.codeName}').join(', ')})',
        )};',
      ]),
      '',
      _utils.createMethod(
          override: true,
          returnType: 'bool',
          methodName: 'operator ==',
          namedArguments: false,
          arguments: ['Object other'],
          statements: ['return other is $name && ${fields.map((f) => '${f.codeName} == other.${f.codeName}').join(' && ')};']),
      '',
      '@override',
      'int get hashCode => Object.hashAll([${fields.map((f) => f.codeName).join(', ')}]);',
      '',
      '@override',
      "String toString() => '$name(${fields.map((f) => '${f.codeName}: \$${f.codeName}').join(', ')})';",
    ]);
    return _withImports(body, own: name);
  }

  /// The value of [field] in the stored map [map], decoded; null when it has none.
  String _read(GLField field, String map, String path) {
    final value = "$map['${grammar.storedNameOf(field)}']";
    return _utils.ternaryOp(
        condition: '$value == null',
        positiveStatement: 'null',
        negativeStatement:
            "GLStore.field('$path', $value, () => ${serializer.inStoreForm(() => serializer.forField(field, () => serializer.fromJsonExpr(_nonNull(field.type), value)))})");
  }

  String _key(GLResolver resolver) {
    final parts = [for (final field in resolver.keyFields) _read(field, 'document', resolver.keyPathOf(field))];
    return resolver.keyClassName == null ? parts.single : '${resolver.keyClassName}.of(${parts.join(', ')})';
  }

  String _stepConstant(GLDataProjection projection, GLResolutionStep step) =>
      '_gl${methodName(projection).firstUp}_${step.name}';

  String _readName(GLDataProjection projection, GLResolutionStep step) =>
      '_read${methodName(projection).firstUp}_${step.name}';

  String resolveMethodName(GLDataProjection projection) => '_resolve${methodName(projection).firstUp}';

  String _documentsOf(GLResolutionStep step) => step.parent == null ? 'resolved' : 'documents_${step.parent!.name}';

  List<String> _resolveMethods(GLDataProjection projection) {
    final steps = grammar.resolutionStepsOf(projection);
    if (steps.isEmpty) return const [];
    final statements = <String>['final resolved = GLResolving.copies(documents);'];
    for (final step in steps) {
      final resolve = _call(projection, step);
      if (!step.hasChildren) {
        statements.add('$resolve;');
        continue;
      }
      statements.add('final path_${step.name} = $resolve;');
      statements.add('final documents_${step.name} = '
          'GLResolving.documents(${_documentsOf(step)}, ${_literal(step.call.resolver.field.name.token)});');
    }
    statements.add('return resolved;');
    return [
      _utils.createMethod(
        async: true,
        methodName: resolveMethodName(projection),
        namedArguments: false,
        arguments: ['List<$_doc> documents'],
        returnType: 'Future<List<$_doc>>',
        statements: statements,
      ),
      for (final step in steps)
        if (step.call.query != null) _readMethod(projection, step),
    ];
  }

  /// A generated resolver: one read for all the keys, grouped by the matched field.
  String _readMethod(GLDataProjection projection, GLResolutionStep step) {
    final resolver = step.call.resolver;
    final relation = resolver.relation!;
    final matched = relation.matchedField;
    final key = _keyType(resolver);
    final encoded = serializer.inStoreForm(() =>
        serializer.forField(matched, () => serializer.toJsonExpr(_nonNull(matched.type), 'key', context: null)));
    final read = '(row) => ${_read(matched, 'row', relation.matchedPath)}';
    final group = relation.many
        ? 'GLResolving.groupMany<$key?>(rows, $read)'
        : 'GLResolving.groupOne<$key?>(rows, ${_literal('${resolver.entity.token}.${resolver.field.name.token}')}, $read)';
    return _utils.createMethod(
      async: true,
      methodName: _readName(projection, step),
      namedArguments: false,
      arguments: ['List<$key> keys'],
      returnType: 'Future<Map<$key?, Object?>>',
      statements: [
        _utils.constDecl('stored', '[for (final key in keys) $encoded]'),
        "final glResult__ = await _adapter.execute(GLDbBinder.bind(${_stepConstant(projection, step)}, {'$glKeysSlot': stored}));",
        _utils.constDecl('rows', 'GLResolving.copies(GLDbBinder.documents(glResult__))'),
        'return $group;',
      ],
    );
  }

  String _call(GLDataProjection projection, GLResolutionStep step) {
    final resolver = step.call.resolver;
    final path = '${resolver.entity.token}.${resolver.field.name.token}';
    final String missing;
    switch (resolver.onMissing) {
      case GLMissingResult.nullValue:
        missing = '(_) => null';
        break;
      case GLMissingResult.emptyList:
        missing = '(_) => <dynamic>[]';
        break;
      case GLMissingResult.error:
        missing = 'GLResolving.required(${_literal(path)})';
        break;
    }
    final above = step.parent == null ? '_client.path' : 'path_${step.parent!.name}';
    return 'await GLResolving.resolve<${_keyType(resolver)}>(${_documentsOf(step)}, ${_literal(resolver.field.name.token)}, '
        '${_literal(path)}, _client.path, $above,\n${[
      '(document) => ${_key(resolver)}',
      step.call.query != null
          ? '(keys, below) => ${_readName(projection, step)}(keys)'
          : '(keys, below) async => ${_invoke(projection, step)}',
      missing,
    ].join(',\n').ident()})';
  }

  /// The call of a hand-written resolver, its values converted to their stored form.
  String _invoke(GLDataProjection projection, GLResolutionStep step) {
    final resolver = step.call.resolver;
    final target = '_${_resolverVariable(resolver.entity)}.${step.call.method}';
    final context = 'GLDbContext(_client.within(below), _client.rows, ${_stepConstant(projection, step)})';
    final found =
        resolver.batch ? '$target($context, keys)' : 'GLResolving.each(keys, (key) => $target($context, key))';
    final type = _nonNull(grammar.resolverReturnType(resolver));
    final stored = serializer.inStoreForm(
        () => serializer.forField(resolver.field, () => serializer.toJsonExpr(type, 'value', context: null)));
    return 'GLResolving.stored<${_keyType(resolver)}, ${serializer.serializeType(type)}>(await $found, (value) => $stored)';
  }
}
