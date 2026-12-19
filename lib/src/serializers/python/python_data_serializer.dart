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
import 'package:graphlink/src/python_code_gen_utils.dart';
import 'package:graphlink/src/serializers/python/python_serializer.dart';

const _doc = 'Dict[str, Any]';
const _tagFunction = 'Callable[[Any], Any]';

/// The Python of the database client, on the synchronous `pymongo` driver: the same members and commands as the Java one.
/// Filters, patches and update types are pydantic models with `to_store` / `write_to`.
class PythonDataSerializer {
  final PythonSerializer serializer;

  PythonDataSerializer(this.serializer);

  GLParser get grammar => serializer.grammar;

  PythonCodeGenUtils get _utils => serializer.codeGenUtils;

  String _either(String condition, String yes, String no) =>
      _utils.ternaryOp(condition: condition, positiveStatement: yes, negativeStatement: no);

  String _literal(String value) => serializer.pythonStringLiteral(value);

  /// The stored key `prefix` followed by [name], then by the value of [then] when it is given.
  String _prefixed(String name, {String? then}) {
    final quoted = _literal(name);
    return _utils.interpolate([
      const Interpolation('prefix', isText: true),
      quoted.substring(1, quoted.length - 1),
      if (then != null) Interpolation(then, isText: true),
    ]);
  }

  static String moduleName(String name) => name.toSnakeCaseWords().toLowerCase();

  static String fileName(String name) => '${moduleName(name)}.py';

  /// The module of every name the client generates, for the imports of its files.
  late final Map<String, String> _modules = {
    for (final type in [...grammar.storeTypes, ...grammar.projectedStoreTypes, ...grammar.writeResultTypes])
      type.codeName: '..types.${serializer.moduleNameFor(type)}',
    for (final definition in grammar.enums.values) definition.codeName: '..enums.${serializer.moduleNameFor(definition)}',
    for (final input in [
      ...grammar.filterInputs,
      ...grammar.generatedComparisonTypes,
      ...grammar.patchInputs,
      ...grammar.generatedUpdateTypes.keys,
      ...grammar.documentShapes.keys,
    ])
      input.codeName: '..inputs.${serializer.moduleNameFor(input)}',
    for (final options in grammar.optionsTypes.values) options.name: '..inputs.${moduleName(options.name)}',
    for (final entity in grammar.resolverInterfaces.keys)
      grammar.resolverInterfaceName(entity): '..resolvers.${moduleName(grammar.resolverInterfaceName(entity))}',
    for (final calls in grammar.resolverInterfaces.values)
      for (final call in calls)
        if (call.resolver.keyClassName != null) call.resolver.keyClassName!: '..resolvers.${moduleName(call.resolver.keyClassName!)}',
  };

  /// [body] with the imports of the generated names it mentions, besides [own]. [typeChecking] names are imported for annotations only.
  String _module(String body, {String? own, List<String> extra = const [], Set<String> typeChecking = const {}}) {
    final runtime = <String>[];
    final annotations = <String>[];
    for (final entry in _modules.entries) {
      if (entry.key == own || !RegExp('\\b${RegExp.escape(entry.key)}\\b').hasMatch(body)) continue;
      final line = 'from ${entry.value} import ${entry.key}';
      (typeChecking.contains(entry.key) ? annotations : runtime).add(line);
    }
    final data = [
      for (final name in ['GLQuery', 'GLUpdate', 'GLDbBinder', 'GLDbAdapter', 'GLDbErrorKind', 'GLDbException'])
        if (RegExp('\\b$name\\b').hasMatch(body)) name,
    ];
    return [
      'from __future__ import annotations',
      '',
      'from typing import Annotated, Any, Callable, Dict, List, NamedTuple, Optional, Protocol, TYPE_CHECKING, Union',
      '',
      if (body.contains('ConfigDict(')) 'from pydantic import ConfigDict',
      if (body.contains('Field(')) 'from pydantic import Field',
      if (body.contains('GraphLinkModel')) 'from ..client.graph_link_model import GraphLinkModel',
      if (data.isNotEmpty) 'from ..client.graph_link_data import ${data.join(', ')}',
      if (body.contains('GLStore.')) 'from ..client.graph_link_store import GLStore',
      if (body.contains('graph_link_json.')) 'from ..client import graph_link_json',
      ...extra,
      ...runtime,
      if (annotations.isNotEmpty) ...['', _utils.ifStatement(condition: 'TYPE_CHECKING', ifBlockStatements: annotations)],
      '',
      '',
      body.trimRight(),
      '',
    ].join('\n');
  }

  String _method(String name, List<String> arguments, String returnType, List<String> statements) =>
      _utils.createMethod(methodName: name, arguments: ['self', ...arguments], returnType: returnType, statements: statements);

  String _member(GLField field) => 'self.${field.codeName}';

  String _ifPresent(String name, List<String> statements) =>
      _utils.ifStatement(condition: '$name is not None', ifBlockStatements: statements);

  /// The methods the plain input path adds to [input]: what a filter, a patch or a document stores.
  List<String> inputMethods(GLInputDefinition input) {
    final kind = grammar.dataInputKindOf(input);
    if (kind == null) return documentMethods(input);
    switch (kind) {
      case GLDataInputKind.geoCompanion:
        return [_method('to_store', [], _doc, _geoFragment(input, grammar.geoCompanionOperatorOf(input)!))];
      case GLDataInputKind.geoComparison:
        return [
          _method('to_store', [], 'Optional[$_doc]', [
            'operators: $_doc = {}',
            for (final f in input.fields) _geoOperatorMerge(input, f),
            'return ${_either('operators', 'operators', 'None')}',
          ]),
        ];
      case GLDataInputKind.comparison:
        return [
          _method('to_store', ['tag: $_tagFunction'], 'Optional[$_doc]', [
            'operators: $_doc = {}',
            for (final f in input.fields) ..._requirement(input, f),
            for (final f in input.fields) _operator(input, f),
            'return ${_either('operators', 'operators', 'None')}',
          ]),
        ];
      case GLDataInputKind.filter:
        return [
          _method('to_store', ['prefix: str = ""'], _doc, [
            'query = GLQuery()',
            'self.write_to(query, prefix)',
            'return query.to_map()',
          ]),
          _method('write_to', ['query: GLQuery', 'prefix: str'], 'None', [
            for (final f in input.fields)
              if (grammar.filterMemberOf(f)!.kind != GLFilterMemberKind.operators) _write(input, f),
          ]),
        ];
      case GLDataInputKind.edit:
        return [_writeEdit(input)];
      case GLDataInputKind.update:
        return [
          _method('write_to', ['update: GLUpdate', 'key: str', 'tag: $_tagFunction'], 'None',
              [for (final f in input.fields) _updateOperator(input, f)]),
        ];
      case GLDataInputKind.patch:
        return [
          _method('to_store', [], _doc, [
            'update = GLUpdate()',
            'self.write_to(update, "")',
            'return update.to_map()',
          ]),
          _method('write_to', ['update: GLUpdate', 'prefix: str'], 'None', [for (final f in input.fields) _patchMember(input, f)]),
        ];
    }
  }

  List<String> _requirement(GLInputDefinition input, GLField field) {
    final needed = grammar.requiredMemberOf(input, field);
    if (needed == null) return const [];
    return [
      _utils.ifStatement(
          condition: '${_member(field)} is not None and ${_member(needed)} is None',
          ifBlockStatements: ["raise GLDbException('${field.name.token} needs ${needed.name.token}')"])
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
              condition: _isInstance(name, union),
              ifBlockStatements: ['query.field($key, None, $name.to_store(${_tagger(member.entityField!)}))'],
              elseBlockStatements: ['query.field($key, $value, None)']);
        }
        if (operators.isEmpty) return 'query.field($key, $value, None)';
        final other = _member(operators.single);
        if (grammar.isGeoValueField(member.entityField!)) {
          final encoded = '$other.to_store()';
          return 'query.field($key, ${_either('$other is not None', 'None', value)}, ${_utils.nullSafe(other, encoded, true)})';
        }
        final encoded = '$other.to_store(${_tagger(member.entityField!)})';
        return 'query.field($key, $value, ${_utils.nullSafe(other, encoded, true)})';
      case GLFilterMemberKind.nested:
        final nested = member.elementMatch
            ? 'query.element_match($key, ${_literal(grammar.store.dialect.elementMatch)}, $name.to_store())'
            : '$name.write_to(query, ${_prefixed(grammar.nestedStoredPrefixOf(member.entityField!))})';
        return _ifPresent(name, [nested]);
      case GLFilterMemberKind.and:
      case GLFilterMemberKind.or:
        final method = member.kind == GLFilterMemberKind.and ? 'and_' : 'or_';
        final children = _utils.listComprehension(expression: 'child.to_store(prefix)', variable: 'child', iterable: name);
        return _ifPresent(name, ['query.$method($children)']);
      case GLFilterMemberKind.not:
        return _ifPresent(name, ['query.not_($name.to_store(prefix))']);
      case GLFilterMemberKind.operators:
        throw StateError('written with its equality member');
    }
  }

  String _isInstance(String name, GLType type) => 'isinstance($name, ${serializer.resolveCodeName(type.token)})';

  String _tagged(GLInputDefinition input, GLType of, String source) =>
      'tag(${serializer.inStoreForm(() => serializer.toJsonExpr(of, source, context: input))})';

  String _encodedList(GLListType type, String name, String Function(GLType of, String source) encode) =>
      'GLQuery.list($name, ${_utils.lambda(['element'], encode(type.type, 'element'))})';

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
            positiveStatement: '{${_literal(grammar.store.dialect.isNullCondition(true).keys.single)}: None}',
            negativeStatement: '{${_literal(grammar.store.dialect.isNullCondition(false).keys.single)}: None}');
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
    return _ifPresent(name, ['operators[$key] = $value']);
  }

  /// A member of a geo comparison type: merge the companion's fragment into the operators document.
  String _geoOperatorMerge(GLInputDefinition input, GLField field) {
    final name = _member(field);
    return _ifPresent(name, ['operators.update($name.to_store())']);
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
        'geometry: $_doc = {${_literal(r'$geometry')}: ${_geoOperand(input, fields.first)}}',
        for (final f in fields.skip(1))
          _ifPresent(_member(f), ['geometry[${_literal('\$${f.name.token}')}] = ${_geoOperand(input, f)}']),
        'return {$key: geometry}',
      ];
    }
    if (shape == null) {
      return [
        'operators: $_doc = {$key: ${_geoOperand(input, fields.first)}}',
        for (final f in fields.skip(1))
          _ifPresent(_member(f), ['operators[${_literal('\$${f.name.token}')}] = ${_geoOperand(input, f)}']),
        'return operators',
      ];
    }
    final value = fields.length == 1
        ? _geoOperand(input, fields.single)
        : '[${fields.map((f) => _geoOperand(input, f)).join(', ')}]';
    return ['return {$key: {${_literal(shape)}: $value}}'];
  }

  /// `to_store` of an input an insert takes; empty for the other inputs. A null member is left out of the document.
  List<String> documentMethods(GLInputDefinition input) {
    final shape = grammar.documentShapes[input];
    if (shape == null) return const [];
    return [
      _method('to_store', [], _doc, [
        'document: $_doc = {}',
        for (final member in shape.members) _documentMember(input, member),
        'return ${shape.hasColumns ? 'GLStore.flat(document)' : 'document'}',
      ]),
    ];
  }

  String _documentMember(GLInputDefinition input, GLDocumentMember member) {
    final name = _member(member.field);
    final put = 'document[${_literal(member.storedName)}] = ${_stored(input, member.target, member.field.type, name)}';
    if (!member.field.type.nullable) return put;
    return _ifPresent(name, [put]);
  }

  /// [value], of type [type], as [entityField] stores it.
  String _stored(GLInputDefinition context, GLField entityField, GLType type, String value) => serializer.inStoreForm(
      () => serializer.forField(entityField, () => serializer.toJsonExpr(type, value, context: context)));

  String _tagger(GLField entityField) {
    final tag = grammar.storeTagOf(entityField);
    return tag == null ? 'lambda value: value' : 'GLStore.${tag.write}';
  }

  String _writeEdit(GLInputDefinition input) {
    final filter = _member(input.getFieldByName('filter')!);
    final patch = _member(input.getFieldByName('patch')!);
    return _method('write_to', ['update: GLUpdate', 'key: str'], 'None',
        ['update.edit(key, $filter.to_store(), lambda prefix: $patch.write_to(update, prefix))']);
  }

  String _patchMember(GLInputDefinition input, GLField field) {
    final member = grammar.patchMemberOf(field)!;
    final name = _member(field);
    final alternative = member.alternative;
    var statement = _patchStatement(input, member, field.type, name);
    if (alternative != null) {
      statement = _utils.ifStatement(
          condition: _isInstance(name, member.alternativeType!),
          ifBlockStatements: [_patchStatement(input, alternative, member.alternativeType!, name)],
          elseBlockStatements: [statement]);
    }
    return _ifPresent(name, [statement]);
  }

  String _patchStatement(GLInputDefinition input, GLPatchMember member, GLType type, String name) {
    final key = _prefixed(member.storedName);
    final set = _literal(grammar.store.dialect.setOperator);
    final nestedName = grammar.nestedStoredPrefixOf(member.entityField);
    final nested = _prefixed(nestedName);
    final String statement;
    switch (member.kind) {
      case GLPatchMemberKind.set:
        statement = 'update.add($set, $key, ${_stored(input, member.entityField, type, name)})';
        break;
      case GLPatchMemberKind.update:
        statement = '$name.write_to(update, $key, ${_tagger(member.entityField)})';
        break;
      case GLPatchMemberKind.nested:
        statement = '$name.write_to(update, $nested)';
        break;
      case GLPatchMemberKind.replace:
        statement = member.columnKeys.isEmpty
            ? 'update.add($set, $key, ${_stored(input, member.entityField, type, name)})'
            : 'update.replace($set, ${_literal(_unsetOperator())}, $nested, $name.to_store(), ${_keys(member)})';
        break;
      case GLPatchMemberKind.unset:
        statement = member.columnKeys.isEmpty
            ? '$name.write_to(update, $key, ${_tagger(member.entityField)})'
            : _utils.forEachLoop(
                variable: 'column',
                iterable: _keys(member),
                statements: ['$name.write_to(update, ${_prefixed(nestedName, then: 'column')}, ${_tagger(member.entityField)})']);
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
      return _utils.ifStatement(condition: '$member is not None', ifBlockStatements: [
        if (grammar.optionalListUpdates.contains(input)) 'update.require_list(key)',
        operator == GLPatchOperator.update
            ? '$member.write_to(update, key)'
            : 'update.edit_all(key, lambda prefix: $member.write_to(update, prefix))'
      ]);
    }
    final term = grammar.store.dialect.updateTerm(operator);
    final name = _member(field);
    final type = field.type;
    var condition = '$name is not None';
    final String value;
    switch (operator) {
      case GLPatchOperator.unset:
        condition = '$name is True';
        value = '""';
        break;
      case GLPatchOperator.pop:
        value = '$name.value';
        break;
      default:
        final document = grammar.inputs.containsKey(type.firstType.token);
        String stored(GLType of, String source) => document ? 'tag($source.to_store())' : _tagged(input, of, source);
        value = type is GLListType ? _encodedList(type, name, stored) : stored(type, name);
    }
    final method = term.each ? 'add_each' : 'add';
    return _utils.ifStatement(condition: condition, ifBlockStatements: ['update.$method(${_literal(term.name)}, key, $value)']);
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

    return [
      'from __future__ import annotations',
      '',
      'from enum import Enum',
      '',
      '',
      _utils.createClass(
          className: definition.codeName,
          baseClassNames: ['Enum'],
          statements: [for (final value in definition.values) '${value.codeName} = ${literal(value)}']),
      '',
    ].join('\n');
  }

  String serializeOptions(GLOptionsType options) {
    final name = options.name;
    final direction = grammar.enums[sortDirectionEnumName]!.codeName;
    String setter(String method, List<String> arguments, List<String> statements) =>
        _method(method, arguments, '"$name"', [...statements, 'return self']);
    return _module(
        _utils.createClass(className: name, statements: [
          _method('__init__', [], 'None', [
            'self._sorts: List[Any] = []',
            if (options.paging) ...['self._limit: Optional[int] = None', 'self._skip: Optional[int] = None'],
            if (options.timezone) 'self._timezone: Optional[str] = None',
          ]),
          '',
          setter('sort', ['field: ${options.sortFields.codeName}', 'direction: $direction'],
              ['self._sorts.append([field.value, direction.value])']),
          if (options.paging)
            for (final paging in ['limit', 'skip']) ...['', setter(paging, ['$paging: Optional[int]'], ['self._$paging = $paging'])],
          if (options.timezone) ...['', setter('timezone', ['timezone: Optional[str]'], ['self._timezone = timezone'])],
          '',
          _method('to_store', [], _doc, [
            'return {\n${[
              '"sort": ${_either('self._sorts', 'list(self._sorts)', 'None')}',
              if (options.paging) ...['"limit": self._limit', '"skip": self._skip'],
              if (options.timezone) '"timezone": self._timezone',
            ].join(',\n').identPy()}\n}',
          ]),
        ]),
        own: name);
  }

  // ── Operations ──────────────────────────────────────────────────────────────

  List<GLTypeDefinition> resolvedEntitiesOf(List<GLDataProjection> operations) =>
      grammar.handWrittenEntitiesOf(operations);

  bool _resolves(List<GLDataProjection> operations) =>
      operations.any((operation) => grammar.resolvedCallsOf(operation).isNotEmpty);

  String _resolverVariable(GLTypeDefinition entity) => moduleName(grammar.resolverInterfaceName(entity));

  List<String> _resolverParameters(List<GLTypeDefinition> entities) =>
      [for (final entity in entities) '${_resolverVariable(entity)}: ${grammar.resolverInterfaceName(entity)}'];

  /// The class of the client methods for the operations of one root: queries, mutations or rows.
  String serializeOperations(String className, List<GLDataProjection> operations) {
    final resolves = _resolves(operations);
    final entities = resolvedEntitiesOf(operations);
    final fields = [
      'adapter: GLDbAdapter',
      if (resolves) ...['client: GraphLinkDataClient', ..._resolverParameters(entities)],
    ];
    final body = [
      for (final operation in operations) '${_constantName(operation)}: $_doc = ${_pythonLiteral(grammar.commandOf(operation))}',
      for (final operation in operations)
        for (final step in grammar.resolutionStepsOf(operation))
          if (step.call.query == null)
            '${_stepConstant(operation, step)} = GLSelection(${_pythonLiteral(step.call.selection)})'
          else
            '${_stepConstant(operation, step)}: $_doc = ${_pythonLiteral(grammar.relationCommandOf(step.call.query!))}',
      '',
      '',
      _utils.createClass(className: className, statements: [
        _method('__init__', fields, 'None', [for (final f in fields) 'self._${f.split(':').first} = ${f.split(':').first}']),
        for (final operation in operations) ...['', _operation(operation), ..._resolveMethods(operation)],
      ]),
    ].join('\n');
    final runtime = [
      if (entities.isNotEmpty) 'GLDbContext',
      if (resolves) 'GLResolving',
      if (entities.isNotEmpty) 'GLSelection',
    ];
    return _module(body,
        extra: [
          if (resolves) ...[
            'from .graph_link_resolving import ${runtime.join(', ')}',
            '',
            _utils.ifStatement(condition: 'TYPE_CHECKING', ifBlockStatements: ['from .graph_link_data_client import GraphLinkDataClient']),
          ],
        ],
        typeChecking: {for (final entity in entities) grammar.resolverInterfaceName(entity)});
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
        if (_resolves(operations.value)) ...['self', ...used.map(_resolverVariable)],
      ];
      return '${operations.key}(${arguments.join(', ')})';
    }

    final names = ['adapter', ...entities.map(_resolverVariable)];
    return _module(
        _utils.createClass(className: 'GraphLinkDataClient', statements: [
          _method('__init__', [
            'adapter: GLDbAdapter',
            ..._resolverParameters(entities),
            if (rows) 'path: GLResolutionPath = GLResolutionPath.NONE',
          ], 'None', [
            for (final entity in entities)
              _utils.ifStatement(
                  condition: '${_resolverVariable(entity)} is None',
                  ifBlockStatements: ["raise GLDbException('GraphLinkDataClient: ${_resolverVariable(entity)} is missing')"]),
            if (rows) ...[
              for (final name in names) 'self._$name = $name',
              'self.path = path',
              '# Reads of stored fields only: what a resolver uses.',
              'self.rows = GraphLinkDataRows(adapter)',
            ] else if (resolves)
              'self.path = GLResolutionPath.NONE',
            for (final entry in classes.entries) 'self.${entry.key} = ${construct(entry.value)}',
          ]),
          if (rows) ...[
            '',
            _method('within', ['below: GLResolutionPath'], '"GraphLinkDataClient"', [
              '# The same client, for a resolver: reading through it cannot loop back into below.',
              'return GraphLinkDataClient(${[for (final name in names) 'self._$name', 'below'].join(', ')})',
            ]),
          ],
        ]),
        extra: [
          for (final entry in classes.values) 'from .${moduleName(entry.key)} import ${entry.key}',
          if (rows) 'from .${moduleName('GraphLinkDataRows')} import GraphLinkDataRows',
          if (resolves) 'from .graph_link_resolving import GLResolutionPath',
        ],
        typeChecking: {for (final entity in entities) grammar.resolverInterfaceName(entity)});
  }

  /// [value] as a Python literal: JSON with `None`, `True` and `False`.
  String _pythonLiteral(Object? value) {
    if (value == null) return 'None';
    if (value is bool) return value ? 'True' : 'False';
    if (value is String) return jsonEncode(value);
    if (value is List) return '[${value.map(_pythonLiteral).join(', ')}]';
    if (value is Map) return '{${value.entries.map((e) => '${jsonEncode(e.key)}: ${_pythonLiteral(e.value)}').join(', ')}}';
    return '$value';
  }

  String methodName(GLDataProjection projection) => projection.query.tokenInfo.token.toSnakeCase();

  String _constantName(GLDataProjection projection) => '_GL_${methodName(projection).toUpperCase()}';

  String _slot(GLArgumentDefinition argument) => argument.token.replaceFirst(r'$', '');

  String _parameter(GLDataProjection projection, GLArgumentDefinition argument) {
    if (projection.operation.native != null) return argument.codeName.toSnakeCase();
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
        return 'List[$result]';
      case GLOperationKind.findOne:
      case GLOperationKind.updateOne:
      case GLOperationKind.deleteOne:
        return 'Optional[$result]';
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
        return field.type.isList ? 'List[$result]' : result!;
      case GLOperationKind.native:
        final native = projection.operation.native!;
        if (native.returnsDocuments) return field.type.isList ? 'List[$result]' : 'Optional[$result]';
        if (native.command == GLNativeCommand.count) return 'int';
        return serializer.serializeType(field.type);
    }
  }

  /// Nullable parameters default to None only when no required one follows them.
  List<String> _arguments(GLDataProjection projection) {
    final options = grammar.optionsTypeOf(projection.operation);
    final parameters = [
      for (final argument in grammar.parametersOf(projection)) MapEntry(_parameter(projection, argument), argument.type),
    ];
    final arguments = <String>[];
    var optional = true;
    for (final parameter in parameters.reversed) {
      optional = optional && parameter.value.nullable;
      final type = serializer.serializeType(parameter.value);
      arguments.insert(0, optional ? '${parameter.key}: $type = None' : '${parameter.key}: $type');
    }
    return [...arguments, if (options != null) 'options: Optional[${options.name}] = None'];
  }

  String _operation(GLDataProjection projection) {
    final native = projection.operation.native != null;
    final aggregate = projection.operation.aggregate != null;
    final writes = projection.operation.native?.command.isWrite ?? false;
    final command = 'GLDbBinder.bind(${_constantName(projection)}, gl_variables__)';
    return _method(methodName(projection), _arguments(projection), _returnType(projection), [
      'gl_variables__: $_doc = {}',
      if (native) ...[
        ..._bindNative(projection),
        if (writes) 'gl_bound__ = $command',
        ..._guardNative(projection),
      ] else ...[
        ..._bindFilter(projection),
        ..._bindHaving(projection),
        ..._bindPatch(projection),
        ..._bindDocument(projection),
        ..._bindOptions(projection),
      ],
      'gl_result__ = self._adapter.execute(${native || aggregate ? '{"native": ${writes ? 'gl_bound__' : command}}' : command})',
      ..._decode(projection),
    ]);
  }

  /// A native write is refused when its bound filter or update is empty, as a built write is.
  List<String> _guardNative(GLDataProjection projection) {
    final native = projection.operation.native!;
    if (!native.command.isWrite) return const [];
    final statements = native.statementKey == null ? 'None' : _literal(native.statementKey!);
    String guard(String method, String key) =>
        'GLDbBinder.$method(GLDbBinder.part(gl_bound__, $statements, ${_literal(key)}), ${_literal(methodName(projection))})';
    return [
      if (projection.operation.rejectsEmptyFilter) guard('require_filter', native.filterKey),
      if (native.updateKey != null) guard('require_update', native.updateKey!),
    ];
  }

  String _raiseIf(String condition, String message, {bool decode = false}) => _utils.ifStatement(
      condition: condition,
      ifBlockStatements: ['raise GLDbException(${_literal(message)}${decode ? ', kind=GLDbErrorKind.DECODE' : ''})']);

  List<String> _bindFilter(GLDataProjection projection) {
    final operation = projection.operation;
    final filter = operation.filter;
    final passed = projection.passes(filter);
    if (!passed && !operation.rejectsEmptyFilter) return const [];
    return [
      'gl_where__: Optional[$_doc] = ${passed ? _utils.nullSafe('filter', 'filter.to_store()', true) : 'None'}',
      if (operation.rejectsEmptyFilter)
        _raiseIf('gl_where__ is None or GLQuery.matches_all(gl_where__)', '${methodName(projection)}: the filter is empty or matches every document'),
      'gl_variables__["filter"] = gl_where__',
    ];
  }

  List<String> _bindHaving(GLDataProjection projection) {
    final having = projection.operation.having;
    if (!projection.passes(having)) return const [];
    return ['gl_variables__["$glHavingSlot"] = ${_utils.nullSafe('having', 'having.to_store()', true)}'];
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
          'gl_variables__[${_literal(_slot(argument))}] = ${_nativeValue(projection, argument, _parameter(projection, argument))}'
      ];

  List<String> _bindPatch(GLDataProjection projection) {
    final operation = projection.operation;
    if (operation.patch == null) return const [];
    final setOnInsert = grammar.store.dialect.updateTerm(GLPatchOperator.setOnInsert).name;
    return [
      if (operation.editsElements) ...[
        'gl_update__ = GLUpdate()',
        'patch.write_to(gl_update__, "")',
        if (operation.kind == GLOperationKind.upsert) 'gl_update__.refuse_insert(${_literal(methodName(projection))})',
        'gl_changes__ = gl_update__.to_map()',
        'gl_variables__["$glArrayFiltersSlot"] = gl_update__.array_filters()',
        'gl_variables__["filter"] = gl_update__.guard(gl_where__)',
      ] else
        'gl_changes__ = patch.to_store()',
      if (operation.rejectsSetOnInsert)
        _raiseIf('${_literal(setOnInsert)} in gl_changes__', '${methodName(projection)}: setOnInsert only applies to an upsert'),
      if (operation.kind == GLOperationKind.upsert)
        'GLDbBinder.require_insertable(gl_where__, gl_changes__, ${jsonEncode(grammar.requiredStoredPathsOf(operation.entity))}, ${_literal(methodName(projection))})',
      'gl_variables__["patch"] = gl_changes__',
    ];
  }

  List<String> _bindDocument(GLDataProjection projection) {
    final document = projection.operation.document;
    if (document == null) return const [];
    final name = _parameter(projection, document);
    if (projection.operation.kind == GLOperationKind.insertOne) {
      return ['gl_variables__["$glDocumentSlot"] = $name.to_store()'];
    }
    return [
      _utils.ifStatement(condition: 'not $name', ifBlockStatements: ['return []']),
      'gl_variables__["$glDocumentsSlot"] = ${_utils.listComprehension(expression: 'gl_item__.to_store()', variable: 'gl_item__', iterable: name)}',
    ];
  }

  List<String> _bindOptions(GLDataProjection projection) {
    final options = grammar.optionsTypeOf(projection.operation);
    if (options == null) return const [];
    return [
      'gl_store__ = GLDbBinder.options(${_utils.nullSafe('options', 'options.to_store()', true)}, ${jsonEncode(options.tieBreakers)})',
      'gl_variables__["options"] = gl_store__',
      if (options.paging) _utils.ifStatement(condition: 'GLDbBinder.no_rows(gl_store__)', ifBlockStatements: ['return []']),
      if (projection.operation.aggregate?.grouped ?? false)
        'gl_variables__["$glSortDocumentSlot"] = GLDbBinder.sort_document(${_utils.ternaryOp(condition: 'gl_store__ is not None', positiveStatement: 'gl_store__["sort"]', negativeStatement: 'None')})',
      if (projection.operation.kind == GLOperationKind.findOne)
        'gl_variables__["$glMatchLimitSlot"] = ${_utils.ternaryOp(condition: 'gl_store__ is not None and gl_store__["sort"] is not None', positiveStatement: '1', negativeStatement: '2')}',
    ];
  }

  String _readId(GLDataProjection projection, String stored) {
    final id = grammar.idFieldOf(projection.operation.entity);
    return serializer.inStoreForm(() => serializer.forField(id, () => serializer.fromJsonExpr(id.type, stored)));
  }

  String _decodeAll(String type, String documents) =>
      'return ${_utils.listComprehension(expression: '$type.from_store(gl_document__)', variable: 'gl_document__', iterable: documents)}';

  List<String> _decodeFirst(GLDataProjection projection, String type, String documents, String tooMany) => [
        'gl_documents__ = GLDbBinder.documents(gl_result__)',
        _raiseIf('len(gl_documents__) > 1', '${methodName(projection)}: $tooMany', decode: true),
        'return ${_utils.ternaryOp(condition: 'not gl_documents__', positiveStatement: 'None', negativeStatement: '$type.from_store($documents[0])')}',
      ];

  List<String> _decode(GLDataProjection projection) {
    final operation = projection.operation;
    final field = operation.field;
    final resolves = grammar.resolvedCallsOf(projection).isNotEmpty;
    String resolved(String documents) => resolves ? 'self.${resolveMethodName(projection)}($documents)' : documents;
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
          'gl_document__ = GLDbBinder.document(gl_result__)',
          'return ${_utils.ternaryOp(condition: 'gl_document__ is None', positiveStatement: 'None', negativeStatement: '$type.from_store($one)')}',
        ];
      case GLOperationKind.count:
        return ['return int(gl_result__["n"])'];
      case GLOperationKind.exists:
        return ['return len(GLDbBinder.documents(gl_result__)) > 0'];
      case GLOperationKind.insertOne:
        return ['return ${_readId(projection, 'gl_result__["insertedId"]')}'];
      case GLOperationKind.insertMany:
        return ['return ${_utils.listComprehension(expression: _readId(projection, 'gl_value__'), variable: 'gl_value__', iterable: 'gl_result__["insertedIds"]')}'];
      case GLOperationKind.updateMany:
      case GLOperationKind.deleteMany:
        return ['return ${_returnType(projection)}.from_json(gl_result__)'];
      case GLOperationKind.upsert:
        final tag = grammar.storeTagOf(grammar.idFieldOf(operation.entity));
        const upsertedId = 'gl_result__.get("upsertedId")';
        final read = tag == null ? upsertedId : serializer.readTagged(tag, upsertedId);
        return [
          'gl_upserted_id__ = $read',
          'return ${_returnType(projection)}.from_json({**gl_result__, "upsertedId": ${_utils.nullSafe('gl_upserted_id__', 'str(gl_upserted_id__)', true)}})',
        ];
      case GLOperationKind.aggregate:
        if (field.type.isList) return [_decodeAll(type!, 'GLDbBinder.documents(gl_result__)')];
        return [
          'gl_documents__ = GLDbBinder.documents(gl_result__)',
          'return $type.from_store(${_utils.ternaryOp(condition: 'not gl_documents__', positiveStatement: _pythonLiteral(operation.aggregate!.emptyRow), negativeStatement: 'gl_documents__[0]')})',
        ];
      case GLOperationKind.native:
        final native = operation.native!;
        if (native.command == GLNativeCommand.count) return ['return int(gl_result__["n"])'];
        if (native.returnsDocuments) {
          if (field.type.isList) return [_decodeAll(type!, resolved('GLDbBinder.documents(gl_result__)'))];
          return _decodeFirst(projection, type!, resolved('gl_documents__'), 'more than one result');
        }
        final context = field.type.token == 'ID'
            ? grammar.idFieldOf(operation.entity)
            : GLField(name: field.name, type: field.type, arguments: [], directives: []);
        final read = serializer.inStoreForm(() => serializer.forField(
            context, () => serializer.checkedFromJsonExpr(field.type, 'gl_result__["values"]', operation.valuesPath!)));
        return ['return $read'];
    }
  }

  // ── @glResolved ─────────────────────────────────────────────────────────────

  String _nonNull(String type) =>
      type.startsWith('Optional[') && type.endsWith(']') ? type.substring('Optional['.length, type.length - 1) : type;

  String _keyType(GLResolver resolver) => resolver.keyClassName ?? _nonNull(serializer.serializeType(resolver.keyFields.single.type));

  String _valueType(GLResolvedCall call) => serializer.serializeType(grammar.resolverReturnType(call.resolver));

  String _nullable(String type) => type.startsWith('Optional[') ? type : 'Optional[$type]';

  String serializeResolverInterface(GLTypeDefinition entity, List<GLResolvedCall> calls) {
    final name = grammar.resolverInterfaceName(entity);
    String signature(GLResolvedCall call) {
      final key = _keyType(call.resolver);
      final batch = call.resolver.batch;
      return _utils.createMethod(
        methodName: call.method.toSnakeCase(),
        arguments: ['self', 'context: GLDbContext', batch ? 'keys: List[$key]' : 'key: $key'],
        returnType: batch ? 'Dict[$key, ${_valueType(call)}]' : _nullable(_valueType(call)),
      );
    }

    return _module(_utils.createClass(className: name, baseClassNames: ['Protocol'], statements: [
      for (final call in calls) ...[signature(call), ''],
    ]),
        own: name,
        extra: ['', _utils.ifStatement(condition: 'TYPE_CHECKING', ifBlockStatements: ['from ..client.graph_link_resolving import GLDbContext'])],
        typeChecking: _modules.keys.toSet());
  }

  String serializeKeyClass(GLResolver resolver) {
    final name = resolver.keyClassName!;
    final fields = resolver.keyFields;
    String typeOf(GLField field) => _nonNull(serializer.serializeType(field.type));
    return _module(
        _utils.createClass(className: name, baseClassNames: ['NamedTuple'], statements: [
          for (final f in fields) '${f.codeName}: ${typeOf(f)}',
          '',
          _utils.createMethod(
            decorators: ['@staticmethod'],
            methodName: 'of',
            arguments: [for (final f in fields) '${f.codeName}: Optional[${typeOf(f)}]'],
            returnType: 'Optional["$name"]',
            statements: [
              '"""None when a part of the key is None."""',
              _utils.ifStatement(condition: fields.map((f) => '${f.codeName} is None').join(' or '), ifBlockStatements: ['return None']),
              'return $name(${fields.map((f) => f.codeName).join(', ')})',
            ],
          ),
        ]),
        own: name);
  }

  /// The value of [field] in the stored dict [map], decoded; None when it has none.
  String _read(GLField field, String map, String path) {
    final value = '$map.get("${grammar.storedNameOf(field)}")';
    return _utils.nullSafe(
        value,
        serializer.inStoreForm(() => serializer.forField(field, () => serializer.checkedFromJsonExpr(field.type, value, path))),
        true);
  }

  String _key(GLResolver resolver) {
    final parts = [for (final field in resolver.keyFields) _read(field, 'document', resolver.keyPathOf(field))];
    return resolver.keyClassName == null ? parts.single : '${resolver.keyClassName}.of(${parts.join(', ')})';
  }

  String _stepConstant(GLDataProjection projection, GLResolutionStep step) =>
      '_GL_${methodName(projection).toUpperCase()}_${step.name.toUpperCase()}';

  String _readName(GLDataProjection projection, GLResolutionStep step) => '_read_${methodName(projection)}_${step.name}';

  String resolveMethodName(GLDataProjection projection) => '_resolve_${methodName(projection)}';

  String _documentsOf(GLResolutionStep step) => step.parent == null ? 'resolved' : 'documents_${step.parent!.name}';

  List<String> _resolveMethods(GLDataProjection projection) {
    final steps = grammar.resolutionStepsOf(projection);
    if (steps.isEmpty) return const [];
    final statements = <String>['resolved = GLResolving.copies(documents)'];
    for (final step in steps) {
      final resolve = _call(projection, step);
      if (!step.hasChildren) {
        statements.add(resolve);
        continue;
      }
      statements.add('path_${step.name} = $resolve');
      statements.add('documents_${step.name} = '
          'GLResolving.documents(${_documentsOf(step)}, ${_literal(step.call.resolver.field.name.token)})');
    }
    statements.add('return resolved');
    return [
      '',
      _method(resolveMethodName(projection), ['documents: List[$_doc]'], 'List[$_doc]', statements),
      for (final step in steps)
        if (step.call.query != null) ...['', _readMethod(projection, step)],
    ];
  }

  /// A generated resolver: one read for all the keys, grouped by the matched field.
  String _readMethod(GLDataProjection projection, GLResolutionStep step) {
    final resolver = step.call.resolver;
    final relation = resolver.relation!;
    final matched = relation.matchedField;
    final encoded = serializer.inStoreForm(() => serializer.forField(
        matched, () => serializer.toJsonExpr(GLType.makeNonNull(matched.type), 'key', context: null)));
    final read = _utils.lambda(['row'], _read(matched, 'row', relation.matchedPath));
    final group = relation.many
        ? 'GLResolving.group_many(rows, $read)'
        : 'GLResolving.group_one(rows, ${_literal('${resolver.entity.token}.${resolver.field.name.token}')}, $read)';
    return _method(_readName(projection, step), ['keys: List[${_keyType(resolver)}]'], 'Dict[Any, Any]', [
      'stored = ${_utils.listComprehension(expression: encoded, variable: 'key', iterable: 'keys')}',
      'gl_result__ = self._adapter.execute(GLDbBinder.bind(${_stepConstant(projection, step)}, {"$glKeysSlot": stored}))',
      'rows = GLResolving.copies(GLDbBinder.documents(gl_result__))',
      'return $group',
    ]);
  }

  String _call(GLDataProjection projection, GLResolutionStep step) {
    final resolver = step.call.resolver;
    final path = '${resolver.entity.token}.${resolver.field.name.token}';
    final String missing;
    switch (resolver.onMissing) {
      case GLMissingResult.nullValue:
        missing = _utils.lambda(['key'], 'None');
        break;
      case GLMissingResult.emptyList:
        missing = _utils.lambda(['key'], '[]');
        break;
      case GLMissingResult.error:
        missing = 'GLResolving.required(${_literal(path)})';
        break;
    }
    return _utils.callExpression('GLResolving.resolve', [
      _documentsOf(step),
      _literal(resolver.field.name.token),
      _literal(path),
      'self._client.path',
      step.parent == null ? 'self._client.path' : 'path_${step.parent!.name}',
      _utils.lambda(['document'], _key(resolver)),
      step.call.query != null
          ? _utils.lambda(['keys', 'below'], 'self.${_readName(projection, step)}(keys)')
          : _utils.lambda(['keys', 'below'], _invoke(projection, step)),
      missing,
    ]);
  }

  /// The call of a hand-written resolver, its values converted to their stored form.
  String _invoke(GLDataProjection projection, GLResolutionStep step) {
    final resolver = step.call.resolver;
    final target = 'self._${_resolverVariable(resolver.entity)}.${step.call.method.toSnakeCase()}';
    final context = 'GLDbContext(self._client.within(below), self._client.rows, ${_stepConstant(projection, step)})';
    final found = resolver.batch
        ? '$target($context, keys)'
        : 'GLResolving.each(keys, ${_utils.lambda(['key'], '$target($context, key)')})';
    final type = GLType.makeNonNull(grammar.resolverReturnType(resolver));
    final stored = serializer.inStoreForm(
        () => serializer.forField(resolver.field, () => serializer.toJsonExpr(type, 'value', context: null)));
    return 'GLResolving.stored($found, ${_utils.lambda(['value'], stored)})';
  }
}
