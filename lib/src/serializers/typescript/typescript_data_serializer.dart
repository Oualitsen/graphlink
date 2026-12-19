import 'package:graphlink/src/code_gen_utils.dart';
import 'dart:convert';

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
import 'package:graphlink/src/serializers/typescript/typescript_serializer.dart';
import 'package:graphlink/src/typescript_code_gen_utils.dart';

const _doc = 'Record<string, unknown>';
const _tagFunction = '(value: unknown) => unknown';
const _dataModule = '../client/graph-link-data.js';
const _storeModule = '../client/graph-link-store.js';
const _jsonModule = '../client/graph-link-json.js';
const _resolvingModule = '../client/graph-link-resolving.js';

/// The TypeScript of the database client: the same members and commands as the Java one, with `async` methods.
/// Inputs are interfaces with a namespace of functions, like the models.
class TypeScriptDataSerializer {
  final TypeScriptSerializer serializer;

  TypeScriptDataSerializer(this.serializer);

  GLParser get grammar => serializer.grammar;

  TypeScriptCodeGenUtils get _utils => serializer.codeGenUtils;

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

  static String fileName(String name) => '${name.toKebabCase()}.ts';

  /// The module of every name the client generates, for the imports of its files.
  late final Map<String, String> _modules = {
    for (final type in [...grammar.storeTypes, ...grammar.projectedStoreTypes, ...grammar.writeResultTypes])
      type.codeName: '../types/${serializer.getFileNameFor(type).replaceAll('.ts', '.js')}',
    for (final definition in grammar.enums.values)
      definition.codeName: '../enums/${serializer.getFileNameFor(definition).replaceAll('.ts', '.js')}',
    for (final input in [
      ...grammar.filterInputs,
      ...grammar.generatedComparisonTypes,
      ...grammar.patchInputs,
      ...grammar.generatedUpdateTypes.keys,
      ...grammar.documentShapes.keys,
    ])
      input.codeName: '../inputs/${serializer.getFileNameFor(input).replaceAll('.ts', '.js')}',
    for (final options in grammar.optionsTypes.values) options.name: '../inputs/${fileName(options.name).replaceAll('.ts', '.js')}',
    for (final entity in grammar.resolverInterfaces.keys)
      grammar.resolverInterfaceName(entity): '../resolvers/${fileName(grammar.resolverInterfaceName(entity)).replaceAll('.ts', '.js')}',
    for (final calls in grammar.resolverInterfaces.values)
      for (final call in calls)
        if (call.resolver.keyClassName != null)
          call.resolver.keyClassName!: '../resolvers/${fileName(call.resolver.keyClassName!).replaceAll('.ts', '.js')}',
  };

  /// [body] with the imports of the generated names it mentions, besides [own].
  String _withImports(String body, {String? own, List<String> extra = const []}) {
    final imports = [
      ...extra,
      for (final entry in _modules.entries)
        if (entry.key != own && RegExp('\\b${RegExp.escape(entry.key)}\\b').hasMatch(body))
          "import { ${entry.key} } from '${entry.value}';",
      if (body.contains('GLStore.')) "import { GLStore } from '$_storeModule';",
      if (body.contains('GraphLinkJson.')) "import * as GraphLinkJson from '$_jsonModule';",
    ];
    final runtime = [
      for (final name in ['GLQuery', 'GLUpdate', 'GLDbBinder', 'GLDbException'])
        if (RegExp('\\b$name\\b').hasMatch(body)) name,
    ];
    return [
      if (runtime.isNotEmpty) "import { ${runtime.join(', ')} } from '$_dataModule';",
      ...imports,
      '',
      body,
    ].join('\n');
  }

  String _function(String name, List<String> arguments, String returnType, List<String> statements) =>
      _utils.createFunction(exported: true, functionName: name, arguments: arguments, returnType: returnType, statements: statements);

  String _checkMembers(GLInputDefinition input) =>
      'GLQuery.checkMembers(obj, ${_literal(input.codeName)}, [${input.fields.map((f) => _literal(f.codeName)).join(', ')}]);';

  String _typeName(GLType type) => serializer.resolveCodeName(type.firstType.token);

  /// The functions the plain input path adds to the namespace of [input]: what a filter, a patch or a document stores.
  List<String> inputMethods(GLInputDefinition input) {
    final kind = grammar.dataInputKindOf(input);
    if (kind == null) return documentMethods(input);
    final functions = _dataFunctions(input, kind);
    final text = functions.join('\n');
    final runtime = [
      for (final name in ['GLQuery', 'GLUpdate', 'GLDbBinder', 'GLDbException'])
        if (RegExp('\\b$name\\b').hasMatch(text)) name,
    ];
    if (runtime.isNotEmpty) input.addImport("import { ${runtime.join(', ')} } from '$_dataModule';");
    if (text.contains('GLStore.')) input.addImport("import { GLStore } from '$_storeModule';");
    if (text.contains('GraphLinkJson.')) input.addImport("import * as GraphLinkJson from '$_jsonModule';");
    return functions;
  }

  List<String> _dataFunctions(GLInputDefinition input, GLDataInputKind kind) {
    final type = input.codeName;
    switch (kind) {
      case GLDataInputKind.geoCompanion:
        return [
          _function('toStore', ['obj: $type'], _doc, [
            _checkMembers(input),
            ..._geoFragment(input, grammar.geoCompanionOperatorOf(input)!),
          ]),
        ];
      case GLDataInputKind.geoComparison:
        return [
          _function('toStore', ['obj: $type'], '$_doc | null', [
            _checkMembers(input),
            _utils.constDecl('operators', '{}', type: '$_doc'),
            for (final f in input.fields) _geoOperatorMerge(input, f),
            'return ${_either('Object.keys(operators).length === 0', 'null', 'operators')};',
          ]),
        ];
      case GLDataInputKind.comparison:
        return [
          _function('toStore', ['obj: $type', 'tag: $_tagFunction'], '$_doc | null', [
            _checkMembers(input),
            _utils.constDecl('operators', '{}', type: '$_doc'),
            for (final f in input.fields) ..._requirement(input, f),
            for (final f in input.fields) _operator(input, f),
            'return ${_either('Object.keys(operators).length === 0', 'null', 'operators')};',
          ]),
        ];
      case GLDataInputKind.filter:
        return [
          _function('toStore', ['obj: $type', 'prefix: string = ""'], _doc, [
            _utils.constDecl('query', 'new GLQuery()'),
            'writeTo(obj, query, prefix);',
            'return query.toMap();',
          ]),
          _function('writeTo', ['obj: $type', 'query: GLQuery', 'prefix: string'], 'void', [
            _checkMembers(input),
            for (final f in input.fields)
              if (grammar.filterMemberOf(f)!.kind != GLFilterMemberKind.operators) _write(input, f),
          ]),
        ];
      case GLDataInputKind.edit:
        return [_writeEdit(input)];
      case GLDataInputKind.update:
        return [
          _function('writeTo', ['obj: $type', 'update: GLUpdate', 'key: string', 'tag: $_tagFunction'], 'void',
              [_checkMembers(input), for (final f in input.fields) _updateOperator(input, f)]),
        ];
      case GLDataInputKind.patch:
        return [
          _function('toStore', ['obj: $type'], _doc, [
            _utils.constDecl('update', 'new GLUpdate()'),
            'writeTo(obj, update, "");',
            'return update.toMap();',
          ]),
          _function('writeTo', ['obj: $type', 'update: GLUpdate', 'prefix: string'], 'void',
              [_checkMembers(input), for (final f in input.fields) _patchMember(input, f)]),
        ];
    }
  }

  String _member(GLField field) => 'obj.${field.codeName}';

  List<String> _requirement(GLInputDefinition input, GLField field) {
    final needed = grammar.requiredMemberOf(input, field);
    if (needed == null) return const [];
    return [
      _utils.ifStatement(
          condition: '${_member(field)} != null && ${_member(needed)} == null',
          ifBlockStatements: ["throw new GLDbException('${field.name.token} needs ${needed.name.token}');"])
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
        final union = member.operatorType;
        if (union != null) {
          return _utils.ifStatement(
              condition: '$name != null && ${_isObject(name)}',
              ifBlockStatements: ['query.field($key, null, ${_typeName(union)}.toStore($name, ${_tagger(member.entityField!)}));'],
              elseBlockStatements: ['query.field($key, $value, null);']);
        }
        if (operators.isEmpty) return 'query.field($key, $value, null);';
        final other = operators.single;
        if (grammar.isGeoValueField(member.entityField!)) {
          final encoded = '${_typeName(other.type)}.toStore(${_member(other)})';
          return 'query.field($key, '
              '${_utils.ternaryOp(condition: '${_member(other)} != null', positiveStatement: 'null', negativeStatement: value)}, '
              '${_utils.ternaryOp(condition: '${_member(other)} != null', positiveStatement: encoded, negativeStatement: 'null')});';
        }
        final encoded = '${_typeName(other.type)}.toStore(${_member(other)}, ${_tagger(member.entityField!)})';
        return 'query.field($key, $value, ${_utils.ternaryOp(condition: '${_member(other)} != null', positiveStatement: encoded, negativeStatement: 'null')});';
      case GLFilterMemberKind.nested:
        final nested = member.elementMatch
            ? 'query.elementMatch($key, ${_literal(grammar.store.dialect.elementMatch)}, ${_typeName(field.type)}.toStore($name));'
            : '${_typeName(field.type)}.writeTo($name, query, ${_prefixed(grammar.nestedStoredPrefixOf(member.entityField!))});';
        return _utils.ifStatement(condition: '$name != null', ifBlockStatements: [nested]);
      case GLFilterMemberKind.and:
      case GLFilterMemberKind.or:
        final method = member.kind == GLFilterMemberKind.and ? 'and' : 'or';
        return _utils.ifStatement(
            condition: '$name != null', ifBlockStatements: ['query.$method($name.map((filter) => ${_child('filter')}));']);
      case GLFilterMemberKind.not:
        return _utils.ifStatement(condition: '$name != null', ifBlockStatements: ['query.not(${_child(name)});']);
      case GLFilterMemberKind.operators:
        throw StateError('written with its equality member');
    }
  }

  String _isObject(String name) => 'typeof $name === "object"';

  String _child(String filter) => 'toStore($filter, prefix)';

  String _tagged(GLInputDefinition input, GLType of, String source) =>
      'tag(${serializer.inStoreForm(() => serializer.toJsonExpr(of, source, context: input))})';

  String _encodedList(GLListType type, String name, String Function(GLType of, String source) encode) =>
      'GLQuery.list($name, (element) => ${encode(type.type, 'element')})';

  String _operator(GLInputDefinition input, GLField field) {
    final operator = grammar.filterOperatorOf(field)!;
    final name = _member(field);
    final type = field.type;
    final String value;
    var key = _literal(operator == GLFilterOperator.isNull ? grammar.store.dialect.isNullKey : grammar.store.dialect.filterOperator(operator));
    switch (operator) {
      case GLFilterOperator.isNull:
        value = _utils.ternaryOp(
            condition: name,
            positiveStatement: '{ ${_literal(grammar.store.dialect.isNullCondition(true).keys.single)}: null }',
            negativeStatement: '{ ${_literal(grammar.store.dialect.isNullCondition(false).keys.single)}: null }');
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
        ifBlockStatements: ['operators[$key] = $value;']);
  }

  /// A member of a geo comparison type: merge the companion's fragment into the operators document.
  String _geoOperatorMerge(GLInputDefinition input, GLField field) {
    final name = _member(field);
    return _utils.ifStatement(
        condition: '$name != null',
        ifBlockStatements: ['Object.assign(operators, ${_typeName(field.type)}.toStore($name));']);
  }

  String _geoOperand(GLInputDefinition input, GLField field) => _stored(input, field, field.type, _member(field));

  /// The fragment a geo companion produces: the operator key and its operand.
  List<String> _geoFragment(GLInputDefinition input, GLGeoFilterOperator operator) {
    final dialect = grammar.store.dialect;
    final key = _literal(dialect.geoOperatorKey(operator));
    final shape = dialect.geoWithinShape(operator);
    final fields = input.fields.toList();
    if (shape == null && grammar.isGeoJsonCompanion(input)) {
      return [
        _utils.constDecl('geometry', '{ ${_literal(r'$geometry')}: ${_geoOperand(input, fields.first)} }', type: '$_doc'),
        for (final f in fields.skip(1))
          _utils.ifStatement(
              condition: '${_member(f)} != null',
              ifBlockStatements: ['geometry[${_literal('\$${f.name.token}')}] = ${_geoOperand(input, f)};']),
        'return { $key: geometry };',
      ];
    }
    if (shape == null) {
      return [
        _utils.constDecl('operators', '{ $key: ${_geoOperand(input, fields.first)} }', type: '$_doc'),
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
    return ['return { $key: { ${_literal(shape)}: $value } };'];
  }

  /// `toStore` of an input an insert takes; empty for the other inputs. A null member is left out of the document.
  List<String> documentMethods(GLInputDefinition input) {
    final shape = grammar.documentShapes[input];
    if (shape == null) return const [];
    if (shape.hasColumns || shape.members.any((m) => grammar.storeTagOf(m.target) != null)) {
      input.addImport("import { GLStore } from '$_storeModule';");
    }
    return [
      _function('toStore', ['obj: ${input.codeName}'], _doc, [
        _utils.constDecl('document', '{}', type: '$_doc'),
        for (final member in shape.members) _documentMember(input, member),
        'return ${shape.hasColumns ? 'GLStore.flat(document)' : 'document'};',
      ]),
    ];
  }

  String _documentMember(GLInputDefinition input, GLDocumentMember member) {
    final name = _member(member.field);
    final put = 'document[${_literal(member.storedName)}] = ${_stored(input, member.target, member.field.type, name)};';
    if (!member.field.type.nullable) return put;
    return _utils.ifStatement(condition: '$name != null', ifBlockStatements: [put]);
  }

  /// [value], of type [type], as [entityField] stores it.
  String _stored(GLInputDefinition context, GLField entityField, GLType type, String value) => serializer.inStoreForm(
      () => serializer.forField(entityField, () => serializer.toJsonExpr(type, value, context: context)));

  String _tagger(GLField entityField) {
    final tag = grammar.storeTagOf(entityField);
    return tag == null ? '(value) => value' : 'GLStore.${tag.write}';
  }

  String _writeEdit(GLInputDefinition input) {
    final filter = input.getFieldByName('filter')!;
    final patch = input.getFieldByName('patch')!;
    final apply = '${_typeName(patch.type)}.writeTo(${_member(patch)}, update, prefix)';
    return _function('writeTo', ['obj: ${input.codeName}', 'update: GLUpdate', 'key: string'], 'void', [
      _checkMembers(input),
      'update.edit(key, ${_typeName(filter.type)}.toStore(${_member(filter)}), (prefix) => $apply);',
    ]);
  }

  String _patchMember(GLInputDefinition input, GLField field) {
    final member = grammar.patchMemberOf(field)!;
    final name = _member(field);
    final alternative = member.alternative;
    var statement = _patchStatement(input, member, field.type, name);
    if (alternative != null) {
      final update = _patchStatement(input, alternative, member.alternativeType!, name);
      statement = field.type.isList
          ? _utils.ifStatement(condition: 'Array.isArray($name)', ifBlockStatements: [statement], elseBlockStatements: [update])
          : _utils.ifStatement(condition: _isObject(name), ifBlockStatements: [update], elseBlockStatements: [statement]);
    }
    return _utils.ifStatement(condition: '$name != null', ifBlockStatements: [statement]);
  }

  String _patchStatement(GLInputDefinition input, GLPatchMember member, GLType type, String name) {
    final key = _prefixed(member.storedName);
    final set = _literal(grammar.store.dialect.setOperator);
    final nestedName = grammar.nestedStoredPrefixOf(member.entityField);
    final nested = _prefixed(nestedName);
    final memberType = _typeName(type);
    final String statement;
    switch (member.kind) {
      case GLPatchMemberKind.set:
        statement = 'update.add($set, $key, ${_stored(input, member.entityField, type, name)});';
        break;
      case GLPatchMemberKind.update:
        statement = '$memberType.writeTo($name, update, $key, ${_tagger(member.entityField)});';
        break;
      case GLPatchMemberKind.nested:
        statement = '$memberType.writeTo($name, update, $nested);';
        break;
      case GLPatchMemberKind.replace:
        statement = member.columnKeys.isEmpty
            ? 'update.add($set, $key, ${_stored(input, member.entityField, type, name)});'
            : 'update.replace($set, ${_literal(_unsetOperator())}, $nested, $memberType.toStore($name), ${_keys(member)});';
        break;
      case GLPatchMemberKind.unset:
        statement = member.columnKeys.isEmpty
            ? '$memberType.writeTo($name, update, $key, ${_tagger(member.entityField)});'
            : _utils.forEachLoop(
                variable: 'column',
                iterable: _keys(member),
                statements: ['$memberType.writeTo($name, update, ${_prefixed(nestedName, then: 'column')}, ${_tagger(member.entityField)});']);
        break;
    }
    return statement;
  }

  String _unsetOperator() => grammar.store.dialect.updateTerm(GLPatchOperator.unset).name;

  String _keys(GLPatchMember member) => '[${member.columnKeys.map(_literal).join(', ')}]';

  String _updateOperator(GLInputDefinition input, GLField field) {
    final operator = grammar.patchOperatorOf(field)!;
    if (operator.isElementEdit) {
      final member = _member(field);
      final type = _typeName(field.type);
      return _utils.ifStatement(condition: '$member != null', ifBlockStatements: [
        if (grammar.optionalListUpdates.contains(input)) 'update.requireList(key);',
        operator == GLPatchOperator.update
            ? '$type.writeTo($member, update, key);'
            : 'update.editAll(key, (prefix) => $type.writeTo($member!, update, prefix));'
      ]);
    }
    final term = grammar.store.dialect.updateTerm(operator);
    final name = _member(field);
    final type = field.type;
    var condition = '$name != null';
    final String value;
    switch (operator) {
      case GLPatchOperator.unset:
        condition = '$name === true';
        value = '""';
        break;
      case GLPatchOperator.pop:
        value = name;
        break;
      default:
        final document = grammar.inputs.containsKey(type.firstType.token);
        String stored(GLType of, String source) =>
            document ? 'tag(${_typeName(of)}.toStore($source))' : _tagged(input, of, source);
        value = type is GLListType ? _encodedList(type, name, stored) : stored(type, name);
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
      return jsonEncode(order != null ? dialect.sortDirection(order) : dialect.popValue(grammar.popPositionOf(value)!));
    }

    return _utils.createEnum(
        enumName: definition.codeName,
        enumValues: [for (final value in definition.values) value.codeName],
        literals: {for (final value in definition.values) value.codeName: literal(value)});
  }

  String serializeOptions(GLOptionsType options) {
    final name = options.name;
    final direction = grammar.enums[sortDirectionEnumName]!.codeName;
    String setter(String method, List<String> arguments, List<String> statements) => _utils.createMethod(
        returnType: 'this', methodName: method, arguments: arguments, statements: [...statements, 'return this;']);
    return _withImports(
        _utils.createClass(className: name, statements: [
          'private readonly sorts: unknown[] = [];',
          if (options.paging) ...['private limitValue: number | null = null;', 'private skipValue: number | null = null;'],
          if (options.timezone) 'private timezoneValue: string | null = null;',
          '',
          setter('sort', ['field: ${options.sortFields.codeName}', 'direction: $direction'], ['this.sorts.push([field, direction]);']),
          if (options.paging)
            for (final paging in ['limit', 'skip'])
              setter(paging, ['$paging: number | null'], ['this.${paging}Value = $paging;']),
          if (options.timezone) setter('timezone', ['timezone: string | null'], ['this.timezoneValue = timezone;']),
          _utils.createMethod(returnType: _doc, methodName: 'toStore', statements: [
            'return ${_utils.block([
                  'sort: ${_either('this.sorts.length === 0', 'null', '[...this.sorts]')},',
                  if (options.paging) ...['limit: this.limitValue,', 'skip: this.skipValue,'],
                  if (options.timezone) 'timezone: this.timezoneValue,',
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

  List<String> _resolverParameters(List<GLTypeDefinition> entities) =>
      [for (final entity in entities) '${_resolverVariable(entity)}: ${grammar.resolverInterfaceName(entity)}'];

  static String moduleOf(String className) => '${className.toKebabCase()}.js';

  /// The class of the client methods for the operations of one root: queries, mutations or rows.
  String serializeOperations(String className, List<GLDataProjection> operations) {
    final resolves = _resolves(operations);
    final entities = resolvedEntitiesOf(operations);
    final fields = [
      'adapter: GLDbAdapter',
      if (resolves) ...['client: GraphLinkDataClient', ..._resolverParameters(entities)],
    ];
    final steps = {for (final operation in operations) operation: grammar.resolutionStepsOf(operation)};
    final body = [
      for (final operation in operations)
        _utils.constDecl('${_constantName(operation)}', '${jsonEncode(grammar.commandOf(operation))}', type: '$_doc'),
      for (final entry in steps.entries)
        for (final step in entry.value)
          if (step.call.query == null)
            _utils.constDecl('${_stepConstant(entry.key, step)}', 'new GLSelection(${jsonEncode(step.call.selection)})')
          else
            _utils.constDecl('${_stepConstant(entry.key, step)}', '${jsonEncode(grammar.relationCommandOf(step.call.query!))}', type: '$_doc'),
      '',
      _utils.createClass(className: className, statements: [
        _utils.createMethod(methodName: 'constructor', arguments: [for (final f in fields) 'private readonly $f'], statements: []),
        for (final operation in operations) ...[_method(operation), ..._resolveMethods(operation)],
      ]),
    ].join('\n');
    final runtime = [
      if (entities.isNotEmpty) 'GLDbContext',
      if (resolves) 'GLResolving',
      if (entities.isNotEmpty) 'GLSelection',
    ];
    return _withImports(body, extra: [
      "import type { GLDbAdapter } from '$_dataModule';",
      if (resolves) ...[
        "import type { GraphLinkDataClient } from './${moduleOf('GraphLinkDataClient')}';",
        "import { ${runtime.join(', ')} } from '$_resolvingModule';",
      ],
    ]);
  }

  /// [classes] maps each field of the client to the class of its operations and what they call.
  String serializeClient(Map<String, MapEntry<String, List<GLDataProjection>>> classes) {
    final entities = resolvedEntitiesOf([for (final operations in classes.values) ...operations.value]);
    final rows = entities.isNotEmpty;
    final resolves = grammar.resolvers.isNotEmpty;
    String construct(MapEntry<String, List<GLDataProjection>> operations) {
      final used = resolvedEntitiesOf(operations.value);
      final arguments = [
        'adapter',
        if (_resolves(operations.value)) ...['this', ...used.map(_resolverVariable)],
      ];
      return 'new ${operations.key}(${arguments.join(', ')})';
    }

    final parameters = [
      if (rows) ...[
        'private readonly adapter: GLDbAdapter',
        for (final parameter in _resolverParameters(entities)) 'private readonly $parameter',
        'readonly path: GLResolutionPath = GLResolutionPath.NONE',
      ] else
        'adapter: GLDbAdapter',
    ];
    final names = ['this.adapter', for (final entity in entities) 'this.${_resolverVariable(entity)}'];
    return _withImports(
        _utils.createClass(className: 'GraphLinkDataClient', statements: [
          for (final entry in classes.entries) 'readonly ${entry.key}: ${entry.value.key};',
          if (rows) ...['/** Reads of stored fields only: what a resolver uses. */', 'readonly rows: GraphLinkDataRows;'],
          if (resolves && !rows) 'readonly path = GLResolutionPath.NONE;',
          '',
          'constructor(${parameters.join(', ')}) ${_utils.block([
                for (final entity in entities)
                  _utils.ifStatement(
                      condition: '${_resolverVariable(entity)} == null',
                      ifBlockStatements: ["throw new GLDbException('GraphLinkDataClient: ${_resolverVariable(entity)} is missing');"]),
                if (rows) 'this.rows = new GraphLinkDataRows(adapter);',
                for (final entry in classes.entries) 'this.${entry.key} = ${construct(entry.value)};',
              ])}',
          if (rows) ...[
            '/** The same client, for a resolver: reading through it cannot loop back into [below]. */',
            _utils.createMethod(
                methodName: 'within',
                arguments: ['below: GLResolutionPath'],
                returnType: 'GraphLinkDataClient',
                statements: ['return new GraphLinkDataClient(${[...names, 'below'].join(', ')});']),
          ],
        ]),
        extra: [
          "import type { GLDbAdapter } from '$_dataModule';",
          for (final entry in classes.values) "import { ${entry.key} } from './${moduleOf(entry.key)}';",
          if (rows) "import { GraphLinkDataRows } from './${moduleOf('GraphLinkDataRows')}';",
          if (resolves) "import { GLResolutionPath } from '$_resolvingModule';",
        ]);
  }

  String methodName(GLDataProjection projection) => projection.query.tokenInfo.token;

  String _constantName(GLDataProjection projection) => 'GL_${methodName(projection)}';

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
        return '$result[]';
      case GLOperationKind.findOne:
      case GLOperationKind.updateOne:
      case GLOperationKind.deleteOne:
        return '$result | null';
      case GLOperationKind.count:
        return 'number';
      case GLOperationKind.exists:
        return 'boolean';
      case GLOperationKind.insertOne:
      case GLOperationKind.insertMany:
        return serializer.serializeType(field.type);
      case GLOperationKind.updateMany:
      case GLOperationKind.upsert:
      case GLOperationKind.deleteMany:
        return grammar.types[field.type.token]!.codeName;
      case GLOperationKind.aggregate:
        return field.type.isList ? '$result[]' : result!;
      case GLOperationKind.native:
        final native = projection.operation.native!;
        if (native.returnsDocuments) return field.type.isList ? '$result[]' : '$result | null';
        if (native.command == GLNativeCommand.count) return 'number';
        return serializer.serializeType(field.type);
    }
  }

  /// Nullable parameters are optional only when no required one follows them.
  List<String> _arguments(GLDataProjection projection) {
    final options = grammar.optionsTypeOf(projection.operation);
    final parameters = [
      for (final argument in grammar.parametersOf(projection))
        MapEntry(_parameter(projection, argument), argument.type),
    ];
    final arguments = <String>[];
    var optional = true;
    for (final parameter in parameters.reversed) {
      optional = optional && parameter.value.nullable;
      final type = serializer.serializeType(parameter.value);
      arguments.insert(0, optional ? '${parameter.key}?: $type' : '${parameter.key}: $type');
    }
    return [...arguments, if (options != null) 'options?: ${options.name} | null'];
  }

  String _method(GLDataProjection projection) {
    final native = projection.operation.native != null;
    final aggregate = projection.operation.aggregate != null;
    final writes = projection.operation.native?.command.isWrite ?? false;
    final command = 'GLDbBinder.bind(${_constantName(projection)}, gl_variables__)';
    return _utils.createMethod(
        async: true,
        methodName: methodName(projection),
        arguments: _arguments(projection),
        returnType: _returnType(projection),
        statements: [
          _utils.constDecl('gl_variables__', '{}', type: '$_doc'),
          if (native) ...[
            ..._bindNative(projection),
            if (writes) _utils.constDecl('gl_bound__', '$command'),
            ..._guardNative(projection),
          ] else ...[
            ..._bindFilter(projection),
            ..._bindHaving(projection),
            ..._bindPatch(projection),
            ..._bindDocument(projection),
            ..._bindOptions(projection),
          ],
          _utils.constDecl('gl_result__', 'await this.adapter.execute(${native || aggregate ? '{ native: ${writes ? 'gl_bound__' : command} }' : command})'),
          ..._decode(projection),
        ]);
  }

  /// A native write is refused when its bound filter or update is empty, as a built write is.
  List<String> _guardNative(GLDataProjection projection) {
    final native = projection.operation.native!;
    if (!native.command.isWrite) return const [];
    final statements = native.statementKey == null ? 'null' : _literal(native.statementKey!);
    String guard(String method, String key) =>
        'GLDbBinder.$method(GLDbBinder.part(gl_bound__, $statements, ${_literal(key)}), ${_literal(methodName(projection))});';
    return [
      if (projection.operation.rejectsEmptyFilter) guard('requireFilter', native.filterKey),
      if (native.updateKey != null) guard('requireUpdate', native.updateKey!),
    ];
  }

  String _throwIf(String condition, String message, {bool decode = false}) => _utils.ifStatement(
      condition: condition,
      ifBlockStatements: ['throw ${decode ? 'GLDbException.decode' : 'new GLDbException'}(${_literal(message)});']);

  List<String> _bindFilter(GLDataProjection projection) {
    final operation = projection.operation;
    final filter = operation.filter;
    final passed = projection.passes(filter);
    if (!passed && !operation.rejectsEmptyFilter) return const [];
    final type = passed ? serializer.resolveCodeName(filter!.type.token) : '';
    return [
      _utils.constDecl('gl_where__', '${passed ? _either('filter != null', '$type.toStore(filter)', 'null') : 'null'}', type: '$_doc | null'),
      if (operation.rejectsEmptyFilter)
        _throwIf('gl_where__ == null || GLQuery.matchesAll(gl_where__)', '${methodName(projection)}: the filter is empty or matches every document'),
      'gl_variables__["filter"] = gl_where__;',
    ];
  }

  List<String> _bindHaving(GLDataProjection projection) {
    final having = projection.operation.having;
    if (!projection.passes(having)) return const [];
    final type = serializer.resolveCodeName(having!.type.token);
    return ['gl_variables__["$glHavingSlot"] = ${_either('having != null', '$type.toStore(having)', 'null')};'];
  }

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
          'gl_variables__[${_literal(argument.bareName)}] = '
              '${_nativeValue(projection, argument, _parameter(projection, argument))};'
      ];

  List<String> _bindPatch(GLDataProjection projection) {
    final operation = projection.operation;
    if (operation.patch == null) return const [];
    final setOnInsert = grammar.store.dialect.updateTerm(GLPatchOperator.setOnInsert).name;
    return [
      if (operation.editsElements) ...[
        _utils.constDecl('gl_update__', 'new GLUpdate()'),
        '${serializer.resolveCodeName(operation.patch!.type.token)}.writeTo(patch, gl_update__, "");',
        if (operation.kind == GLOperationKind.upsert) 'gl_update__.refuseInsert(${_literal(methodName(projection))});',
        _utils.constDecl('gl_changes__', 'gl_update__.toMap()'),
        'gl_variables__["$glArrayFiltersSlot"] = gl_update__.arrayFilters();',
        'gl_variables__["filter"] = gl_update__.guard(gl_where__);',
      ] else
        _utils.constDecl('gl_changes__', '${serializer.resolveCodeName(operation.patch!.type.token)}.toStore(patch)'),
      if (operation.rejectsSetOnInsert)
        _throwIf('${_literal(setOnInsert)} in gl_changes__', '${methodName(projection)}: setOnInsert only applies to an upsert'),
      if (operation.kind == GLOperationKind.upsert)
        'GLDbBinder.requireInsertable(gl_where__, gl_changes__, ${jsonEncode(grammar.requiredStoredPathsOf(operation.entity))}, ${_literal(methodName(projection))});',
      'gl_variables__["patch"] = gl_changes__;',
    ];
  }

  List<String> _bindDocument(GLDataProjection projection) {
    final document = projection.operation.document;
    if (document == null) return const [];
    final name = _parameter(projection, document);
    final type = serializer.resolveCodeName(document.type.firstType.token);
    if (projection.operation.kind == GLOperationKind.insertOne) {
      return ['gl_variables__["$glDocumentSlot"] = $type.toStore($name);'];
    }
    return [
      _utils.ifStatement(condition: '$name.length === 0', ifBlockStatements: ['return [];']),
      'gl_variables__["$glDocumentsSlot"] = $name.map((gl_item__) => $type.toStore(gl_item__));',
    ];
  }

  List<String> _bindOptions(GLDataProjection projection) {
    final options = grammar.optionsTypeOf(projection.operation);
    if (options == null) return const [];
    return [
      _utils.constDecl('gl_store__', 'GLDbBinder.options(${_either('options != null', 'options.toStore()', 'null')}, ${jsonEncode(options.tieBreakers)})'),
      'gl_variables__["options"] = gl_store__;',
      if (options.paging) _utils.ifStatement(condition: 'GLDbBinder.noRows(gl_store__)', ifBlockStatements: ['return [];']),
      if (projection.operation.aggregate?.grouped ?? false)
        'gl_variables__["$glSortDocumentSlot"] = GLDbBinder.sortDocument(${_either('gl_store__ != null', 'gl_store__["sort"]', 'null')});',
      if (projection.operation.kind == GLOperationKind.findOne)
        'gl_variables__["$glMatchLimitSlot"] = ${_either('gl_store__ != null && gl_store__["sort"] != null', '1', '2')};',
    ];
  }

  String _readId(GLDataProjection projection, String stored) {
    final id = grammar.idFieldOf(projection.operation.entity);
    return serializer.inStoreForm(() => serializer.forField(id, () => serializer.fromJsonExpr(id.type, stored)));
  }

  String _decodeAll(String type, String documents) => 'return $documents.map((gl_document__) => $type.fromStore(gl_document__));';

  List<String> _decodeFirst(GLDataProjection projection, String type, String documents, String tooMany) => [
        _utils.constDecl('gl_documents__', 'GLDbBinder.documents(gl_result__)'),
        _throwIf('gl_documents__.length > 1', '${methodName(projection)}: $tooMany', decode: true),
        'return ${_utils.ternaryOp(condition: 'gl_documents__.length === 0', positiveStatement: 'null', negativeStatement: '$type.fromStore($documents[0])')};',
      ];

  List<String> _decode(GLDataProjection projection) {
    final operation = projection.operation;
    final field = operation.field;
    final resolves = grammar.resolvedCallsOf(projection).isNotEmpty;
    String resolved(String documents) => resolves ? '(await this.${resolveMethodName(projection)}($documents))' : documents;
    final type = projection.resultType?.codeName;
    switch (operation.resultKind) {
      case GLOperationKind.findMany:
        return [_decodeAll(type!, resolved('GLDbBinder.documents(gl_result__)'))];
      case GLOperationKind.findOne:
        return _decodeFirst(projection, type!, resolved('gl_documents__'), 'more than one match');
      case GLOperationKind.updateOne:
      case GLOperationKind.deleteOne:
        final one = resolves ? '${resolved('[gl_document__]')}[0]' : 'gl_document__';
        return [
          _utils.constDecl('gl_document__', 'GLDbBinder.document(gl_result__)'),
          'return ${_utils.ternaryOp(condition: 'gl_document__ == null', positiveStatement: 'null', negativeStatement: '$type.fromStore($one)')};',
        ];
      case GLOperationKind.count:
        return ['return Number(gl_result__["n"]);'];
      case GLOperationKind.exists:
        return ['return GLDbBinder.documents(gl_result__).length > 0;'];
      case GLOperationKind.insertOne:
        return ['return ${_readId(projection, 'gl_result__["insertedId"]')};'];
      case GLOperationKind.insertMany:
        return ['return (gl_result__["insertedIds"] as unknown[]).map((gl_id__) => ${_readId(projection, 'gl_id__')});'];
      case GLOperationKind.updateMany:
      case GLOperationKind.deleteMany:
        return ['return ${_returnType(projection)}.fromJson(gl_result__);'];
      case GLOperationKind.upsert:
        final tag = grammar.storeTagOf(grammar.idFieldOf(operation.entity));
        const upsertedId = 'gl_result__["upsertedId"]';
        final read = tag == null ? upsertedId : serializer.readTagged(tag, upsertedId);
        return [
          _utils.constDecl('gl_upsertedId__', '$read'),
          'return ${_returnType(projection)}.fromJson({ ...gl_result__, upsertedId: ${_either('gl_upsertedId__ == null', 'null', 'String(gl_upsertedId__)')} });',
        ];
      case GLOperationKind.aggregate:
        if (field.type.isList) return [_decodeAll(type!, 'GLDbBinder.documents(gl_result__)')];
        return [
          _utils.constDecl('gl_documents__', 'GLDbBinder.documents(gl_result__)'),
          'return $type.fromStore(${_utils.ternaryOp(condition: 'gl_documents__.length === 0', positiveStatement: jsonEncode(operation.aggregate!.emptyRow), negativeStatement: 'gl_documents__[0]')});',
        ];
      case GLOperationKind.native:
        final native = operation.native!;
        if (native.command == GLNativeCommand.count) return ['return Number(gl_result__["n"]);'];
        if (native.returnsDocuments) {
          if (field.type.isList) return [_decodeAll(type!, resolved('GLDbBinder.documents(gl_result__)'))];
          return _decodeFirst(projection, type!, resolved('gl_documents__'), 'more than one result');
        }
        final context = field.type.token == 'ID'
            ? grammar.idFieldOf(operation.entity)
            : GLField(name: field.name, type: field.type, arguments: [], directives: []);
        final read = serializer.inStoreForm(() => serializer.forField(
            context, () => serializer.checkedFromJsonExpr(field.type, 'gl_result__["values"]', operation.valuesPath!)));
        return ['return $read;'];
    }
  }

  // ── @glResolved ─────────────────────────────────────────────────────────────

  String _keyType(GLResolver resolver) =>
      resolver.keyClassName ?? serializer.serializeType(resolver.keyFields.single.type).replaceAll(' | null', '');

  String _valueType(GLResolvedCall call) => serializer.serializeType(grammar.resolverReturnType(call.resolver));

  String _nullable(String type) => type.endsWith(' | null') ? type : '$type | null';

  String serializeResolverInterface(GLTypeDefinition entity, List<GLResolvedCall> calls) {
    final name = grammar.resolverInterfaceName(entity);
    String signature(GLResolvedCall call) {
      final key = _keyType(call.resolver);
      final batch = call.resolver.batch;
      return _utils.createMethod(
        methodName: call.method,
        arguments: ['context: GLDbContext', batch ? 'keys: $key[]' : 'key: $key'],
        returnType: 'Promise<${batch ? 'Map<$key, ${_valueType(call)}>' : _nullable(_valueType(call))}>',
      );
    }

    final body = _utils.createInterface(interfaceName: name, fields: calls.map(signature).toList());
    return _withImports(body, own: name, extra: ["import type { GLDbContext } from '$_resolvingModule';"]);
  }

  String serializeKeyClass(GLResolver resolver) {
    final name = resolver.keyClassName!;
    final fields = resolver.keyFields;
    String typeOf(GLField field) => serializer.serializeType(field.type).replaceAll(' | null', '');
    final body = [
      _utils.createInterface(interfaceName: name, fields: [for (final f in fields) 'readonly ${f.codeName}: ${typeOf(f)};']),
      _utils.createNamespace(namespaceName: name, statements: [
        '/** Null when a part of the key is null. */',
        _function('of', [for (final f in fields) '${f.codeName}: ${typeOf(f)} | null'], '$name | null', [
          'return ${_utils.ternaryOp(
            condition: fields.map((f) => '${f.codeName} == null').join(' || '),
            positiveStatement: 'null',
            negativeStatement: '{ ${fields.map((f) => f.codeName).join(', ')} }',
          )};',
        ]),
      ]),
    ].join('\n');
    return _withImports(body, own: name);
  }

  /// The value of [field] in the stored object [map], decoded; null when it has none.
  String _read(GLField field, String map, String path) {
    final value = '$map["${grammar.storedNameOf(field)}"]';
    return _utils.ternaryOp(
        condition: '$value == null',
        positiveStatement: 'null',
        negativeStatement: serializer.inStoreForm(
            () => serializer.forField(field, () => serializer.checkedFromJsonExpr(field.type, value, path))));
  }

  String _key(GLResolver resolver) {
    final parts = [for (final field in resolver.keyFields) _read(field, 'document', resolver.keyPathOf(field))];
    return resolver.keyClassName == null ? parts.single : '${resolver.keyClassName}.of(${parts.join(', ')})';
  }

  String _stepConstant(GLDataProjection projection, GLResolutionStep step) => 'GL_${methodName(projection)}_${step.name}';

  String _readName(GLDataProjection projection, GLResolutionStep step) => 'read_${methodName(projection)}_${step.name}';

  String resolveMethodName(GLDataProjection projection) => 'resolve_${methodName(projection)}';

  String _documentsOf(GLResolutionStep step) => step.parent == null ? 'resolved' : 'documents_${step.parent!.name}';

  List<String> _resolveMethods(GLDataProjection projection) {
    final steps = grammar.resolutionStepsOf(projection);
    if (steps.isEmpty) return const [];
    final statements = <String>['const resolved = GLResolving.copies(documents);'];
    for (final step in steps) {
      final resolve = _call(projection, step);
      if (!step.hasChildren) {
        statements.add('$resolve;');
        continue;
      }
      statements.add('const path_${step.name} = $resolve;');
      statements.add('const documents_${step.name} = '
          'GLResolving.documents(${_documentsOf(step)}, ${_literal(step.call.resolver.field.name.token)});');
    }
    statements.add('return resolved;');
    return [
      'private ${_utils.createMethod(
        async: true,
        methodName: resolveMethodName(projection),
        arguments: ['documents: $_doc[]'],
        returnType: '$_doc[]',
        statements: statements,
      )}',
      for (final step in steps)
        if (step.call.query != null) _readMethod(projection, step),
    ];
  }

  /// A generated resolver: one read for all the keys, grouped by the matched field.
  String _readMethod(GLDataProjection projection, GLResolutionStep step) {
    final resolver = step.call.resolver;
    final relation = resolver.relation!;
    final matched = relation.matchedField;
    final encoded = serializer.inStoreForm(() => serializer.forField(
        matched, () => serializer.toJsonExpr(GLType.makeNonNull(matched.type), 'key', context: null)));
    final read = '(row) => ${_read(matched, 'row', relation.matchedPath)}';
    final group = relation.many
        ? 'GLResolving.groupMany(rows, $read)'
        : 'GLResolving.groupOne(rows, ${_literal('${resolver.entity.token}.${resolver.field.name.token}')}, $read)';
    return 'private ${_utils.createMethod(
      async: true,
      methodName: _readName(projection, step),
      arguments: ['keys: ${_keyType(resolver)}[]'],
      returnType: 'Map<${_keyType(resolver)} | null, unknown>',
      statements: [
        _utils.constDecl('stored', 'keys.map((key) => $encoded)'),
        _utils.constDecl('gl_result__', 'await this.adapter.execute(GLDbBinder.bind(${_stepConstant(projection, step)}, { $glKeysSlot: stored }))'),
        _utils.constDecl('rows', 'GLResolving.copies(GLDbBinder.documents(gl_result__))'),
        'return $group;',
      ],
    )}';
  }

  String _call(GLDataProjection projection, GLResolutionStep step) {
    final resolver = step.call.resolver;
    final path = '${resolver.entity.token}.${resolver.field.name.token}';
    final String missing;
    switch (resolver.onMissing) {
      case GLMissingResult.nullValue:
        missing = '() => null';
        break;
      case GLMissingResult.emptyList:
        missing = '() => []';
        break;
      case GLMissingResult.error:
        missing = 'GLResolving.required(${_literal(path)})';
        break;
    }
    final above = step.parent == null ? 'this.client.path' : 'path_${step.parent!.name}';
    return 'await GLResolving.resolve<${_keyType(resolver)}>(${_documentsOf(step)}, ${_literal(resolver.field.name.token)}, '
        '${_literal(path)}, this.client.path, $above,\n${[
      '(document) => ${_key(resolver)}',
      step.call.query != null
          ? '(keys) => this.${_readName(projection, step)}(keys)'
          : '(keys, below) => ${_invoke(projection, step)}',
      missing,
    ].join(',\n').ident()})';
  }

  /// The call of a hand-written resolver, its values converted to their stored form.
  String _invoke(GLDataProjection projection, GLResolutionStep step) {
    final resolver = step.call.resolver;
    final target = 'this.${_resolverVariable(resolver.entity)}.${step.call.method}';
    final context = 'new GLDbContext(this.client.within(below), this.client.rows, ${_stepConstant(projection, step)})';
    final found =
        resolver.batch ? '$target($context, keys)' : 'GLResolving.each(keys, (key) => $target($context, key))';
    final type = GLType.makeNonNull(grammar.resolverReturnType(resolver));
    final stored = serializer.inStoreForm(
        () => serializer.forField(resolver.field, () => serializer.toJsonExpr(type, 'value', context: null)));
    return '$found.then((found) => GLResolving.stored(found, (value) => $stored))';
  }
}
