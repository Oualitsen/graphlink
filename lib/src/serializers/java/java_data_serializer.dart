import 'package:graphlink/src/code_gen_utils.dart';
import 'package:graphlink/src/serializers/java/java_data_resolver_serializer.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/model/gl_store_dialect.dart';
import 'package:graphlink/src/model/gl_argument.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_geo_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_native_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_sort_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/serializers/java/java_imports.dart';
import 'package:graphlink/src/serializers/java/java_serializer.dart';

const _map = 'Map<String, Object>';

/// The Java of the database client: filters, patches, documents, sort enums, options and the client methods. What each member and command
/// means is decided on the IR; the store dialect names the operators.
class JavaDataSerializer {
  final JavaSerializer serializer;

  JavaDataSerializer(this.serializer);

  GLParser get grammar => serializer.grammar;

  String _either(String condition, String yes, String no) =>
      serializer.codeGenUtils.ternaryOp(condition: condition, positiveStatement: yes, negativeStatement: no);

  String get _package => serializer.importPrefix;

  /// The methods the plain input path adds to [input]: what a filter, a patch or a document stores.
  List<String> inputMethods(GLInputDefinition input) {
    switch (grammar.dataInputKindOf(input)) {
      case GLDataInputKind.filter:
        _filterImports(input);
        return _filterStatements(input);
      case GLDataInputKind.comparison:
        _filterImports(input);
        return _comparisonStatements(input);
      case GLDataInputKind.geoComparison:
        _filterImports(input);
        return _geoComparisonStatements(input);
      case GLDataInputKind.geoCompanion:
        _filterImports(input);
        return _geoCompanion(input);
      case GLDataInputKind.patch:
      case GLDataInputKind.update:
      case GLDataInputKind.edit:
        _patchImports(input);
        return _patchStatements(input);
      case null:
        return documentMethods(input);
    }
  }

  void _filterImports(GLInputDefinition input) {
    input
      ..addImport('java.util.Map')
      ..addImport('java.util.List')
      ..addImport('java.util.Arrays')
      ..addImport('java.util.ArrayList')
      ..addImport('java.util.LinkedHashMap')
      ..addImport('java.util.Collections')
      ..addImport('java.util.Objects')
      ..addImport('java.util.function.UnaryOperator')
      ..addImport('$_package.client.GLQuery')
      ..addImport('$_package.client.GLDbException');
  }

  List<String> _filterStatements(GLInputDefinition input) {
    final utils = serializer.codeGenUtils;
    final fields = input.fields.toList();
    return [
      utils.createMethod(returnType: 'public $_map', methodName: 'toStore', statements: [
        'GLQuery query = new GLQuery();',
        'writeTo(query, "");',
        'return query.toMap();',
      ]),
      utils.createMethod(
          returnType: 'public void', methodName: 'writeTo', arguments: ['GLQuery query', 'String prefix'], statements: [
        for (final f in fields)
          if (grammar.filterMemberOf(f)!.kind != GLFilterMemberKind.operators) _write(input, f),
      ]),
    ];
  }

  /// Qualified, so a field named like a local of the generated method (`query`, `prefix`, `update`) is not shadowed.
  /// The stored key `prefix` followed by [name], then by the value of [then] when it is given.
  String _prefixed(String name, {String? then}) => serializer.codeGenUtils.interpolate([
        const Interpolation('prefix', isText: true),
        name,
        if (then != null) Interpolation(then, isText: true),
      ]);

  String _memberRef(GLField field) => 'this.${field.codeName}';

  String _write(GLInputDefinition input, GLField field) {
    final utils = serializer.codeGenUtils;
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
        if (operators.isEmpty) return 'query.field($key, $value, null);';
        final other = _memberRef(operators.single);
        if (grammar.isGeoValueField(entityField)) {
          return 'query.field($key, ${_either('$other != null', 'null', value)}, '
              '${_either('$other == null', 'null', '$other.toStore()')});';
        }
        return 'query.field($key, $value, ${_either('$other == null', 'null', '$other.toStore(${_tagger(input, entityField)})')});';
      case GLFilterMemberKind.nested:
        final nested = member.elementMatch
            ? 'query.elementMatch($key, "${dialect.elementMatch}", $name.toStore());'
            : '$name.writeTo(query, ${_prefixed(grammar.nestedStoredPrefixOf(member.entityField!))});';
        return utils.ifStatement(condition: '$name != null', ifBlockStatements: [nested]);
      case GLFilterMemberKind.and:
      case GLFilterMemberKind.or:
        final method = member.kind == GLFilterMemberKind.and ? 'and' : 'or';
        return utils.ifStatement(condition: '$name != null', ifBlockStatements: [
          'List<$_map> filters = new ArrayList<>();',
          utils.forEachLoop(type: input.codeName, variable: 'filter', iterable: name, statements: [
            'GLQuery child = new GLQuery();',
            'filter.writeTo(child, prefix);',
            'filters.add(child.toMap());',
          ]),
          'query.$method(filters);',
        ]);
      case GLFilterMemberKind.not:
        return utils.ifStatement(condition: '$name != null', ifBlockStatements: [
          'GLQuery child = new GLQuery();',
          '$name.writeTo(child, prefix);',
          'query.not(child.toMap());',
        ]);
      case GLFilterMemberKind.operators:
        throw StateError('written with its equality member');
    }
  }

  List<String> _comparisonStatements(GLInputDefinition input) {
    final utils = serializer.codeGenUtils;
    final fields = input.fields.toList();
    return [
      utils.createMethod(
          returnType: 'public $_map',
          methodName: 'toStore',
          arguments: ['UnaryOperator<Object> tag'],
          statements: [
            '$_map operators = new LinkedHashMap<>();',
            for (final f in fields) ..._requirement(input, f),
            for (final f in fields) _operator(input, f),
            'return ${_either('operators.isEmpty()', 'null', 'operators')};',
          ]),
    ];
  }

  List<String> _geoComparisonStatements(GLInputDefinition input) {
    final fields = input.fields.toList();
    return [
      serializer.codeGenUtils.createMethod(
          returnType: 'public $_map',
          methodName: 'toStore',
          statements: [
            '$_map operators = new LinkedHashMap<>();',
            for (final f in fields) _geoOperatorMerge(f),
            'return ${_either('operators.isEmpty()', 'null', 'operators')};',
          ]),
    ];
  }

  String _geoOperatorMerge(GLField field) => serializer.codeGenUtils.ifStatement(
      condition: '${field.codeName} != null',
      ifBlockStatements: ['operators.putAll(${field.codeName}.toStore());']);

  List<String> _geoCompanion(GLInputDefinition input) {
    return [
      serializer.codeGenUtils.createMethod(
          returnType: 'public $_map',
          methodName: 'toStore',
          statements: _geoFragment(input, grammar.geoCompanionOperatorOf(input)!)),
    ];
  }

  String _geoOperand(GLInputDefinition input, GLField field) => _stored(input, field, field.type, field.codeName);

  List<String> _geoFragment(GLInputDefinition input, GLGeoFilterOperator operator) {
    final utils = serializer.codeGenUtils;
    final dialect = grammar.store.dialect;
    final key = '"${dialect.geoOperatorKey(operator)}"';
    final shape = dialect.geoWithinShape(operator);
    final fields = input.fields.toList();
    if (shape == null && grammar.isGeoJsonCompanion(input)) {
      return [
        '$_map geometry = new LinkedHashMap<>();',
        'geometry.put("\$geometry", ${_geoOperand(input, fields.first)});',
        for (final f in fields.skip(1))
          utils.ifStatement(
              condition: '${f.codeName} != null',
              ifBlockStatements: ['geometry.put("\$${f.name.token}", ${_geoOperand(input, f)});']),
        'return Collections.<String, Object>singletonMap($key, geometry);',
      ];
    }
    if (shape == null) {
      return [
        '$_map operators = new LinkedHashMap<>();',
        'operators.put($key, ${_geoOperand(input, fields.first)});',
        for (final f in fields.skip(1))
          utils.ifStatement(
              condition: '${f.codeName} != null',
              ifBlockStatements: ['operators.put("\$${f.name.token}", ${_geoOperand(input, f)});']),
        'return operators;',
      ];
    }
    final value = fields.length == 1
        ? _geoOperand(input, fields.single)
        : 'Arrays.<Object>asList(${fields.map((f) => _geoOperand(input, f)).join(', ')})';
    return ['return Collections.<String, Object>singletonMap($key, Collections.<String, Object>singletonMap("$shape", $value));'];
  }

  List<String> _requirement(GLInputDefinition input, GLField field) {
    final needed = grammar.requiredMemberOf(input, field);
    if (needed == null) return const [];
    return [
      serializer.codeGenUtils.ifStatement(
          condition: '${field.codeName} != null && ${needed.codeName} == null',
          ifBlockStatements: ['throw new GLDbException("${field.name.token} needs ${needed.name.token}");'])
    ];
  }

  String _operator(GLInputDefinition input, GLField field) {
    final operator = grammar.filterOperatorOf(field)!;
    final name = field.codeName;
    final type = field.type;
    final String value;
    final key = '"${operator == GLFilterOperator.isNull ? grammar.store.dialect.isNullKey : grammar.store.dialect.filterOperator(operator)}"';
    switch (operator) {
      case GLFilterOperator.isNull:
        value = serializer.codeGenUtils.ternaryOp(
            condition: name,
            positiveStatement: 'Collections.<String, Object>singletonMap("${grammar.store.dialect.isNullCondition(true).keys.single}", null)',
            negativeStatement: 'Collections.<String, Object>singletonMap("${grammar.store.dialect.isNullCondition(false).keys.single}", null)');
        break;
      case GLFilterOperator.size:
      case GLFilterOperator.regex:
      case GLFilterOperator.regexOptions:
        value = name;
        break;
      default:
        String tagged(GLType of, String source) =>
            'tag.apply(${serializer.inStoreForm(() => serializer.toJsonExpr(of, source, context: input))})';
        value = type is GLListType ? 'GLQuery.list($name, element -> ${tagged(type.type, 'element')})' : tagged(type, name);
    }
    return serializer.codeGenUtils.ifStatement(
        condition: '$name != null',
        ifBlockStatements: ['operators.put($key, $value);']);
  }

  /// `toStore` of an input an insert takes; empty for the other inputs. A null member is left out of the document.
  List<String> documentMethods(GLInputDefinition input) {
    final shape = grammar.documentShapes[input];
    if (shape == null) return const [];
    final utils = serializer.codeGenUtils;
    input
      ..addImport('java.util.Map')
      ..addImport('java.util.LinkedHashMap')
      ..addImport('java.util.Objects');
    if (shape.hasColumns || shape.members.any((m) => grammar.storeTagOf(m.target) != null)) {
      input.addImport('$_package.client.GLStore');
    }
    return [
      utils.createMethod(returnType: 'public $_map', methodName: 'toStore', statements: [
        '$_map document = new LinkedHashMap<>();',
        for (final member in shape.members) _documentMember(input, member),
        'return ${shape.hasColumns ? 'GLStore.flat(document)' : 'document'};',
      ]),
    ];
  }

  String _documentMember(GLInputDefinition input, GLDocumentMember member) {
    final name = _memberRef(member.field);
    final put = 'document.put("${member.storedName}", ${_stored(input, member.target, member.field.type, name)});';
    if (!member.field.type.nullable) return put;
    return serializer.codeGenUtils.ifStatement(condition: '$name != null', ifBlockStatements: [put]);
  }

  /// [value], of type [type], as [entityField] stores it.
  String _stored(GLInputDefinition context, GLField entityField, GLType type, String value) {
    if (grammar.storeTagOf(entityField) != null) context.addImport('$_package.client.GLStore');
    return serializer.inStoreForm(
        () => serializer.forField(entityField, () => serializer.toJsonExpr(type, value, context: context)));
  }

  String _tagger(GLInputDefinition input, GLField entityField) {
    final tag = grammar.storeTagOf(entityField);
    if (tag == null) return 'value -> value';
    input.addImport('$_package.client.GLStore');
    return 'GLStore::${tag.write}';
  }

  void _patchImports(GLInputDefinition input) {
    input
      ..addImport('java.util.Map')
      ..addImport('java.util.List')
      ..addImport('java.util.Arrays')
      ..addImport('java.util.ArrayList')
      ..addImport('java.util.LinkedHashMap')
      ..addImport('java.util.Objects')
      ..addImport('java.util.function.UnaryOperator')
      ..addImport('$_package.client.GLUpdate');
    if (grammar.popPositions.isNotEmpty && input.fields.any((f) => f.type.firstType.token == popPositionEnumName)) {
      input.addImport('$_package.enums.${grammar.enums[popPositionEnumName]!.codeName}');
    }
  }

  List<String> _patchStatements(GLInputDefinition input) {
    switch (grammar.dataInputKindOf(input)!) {
      case GLDataInputKind.edit:
        return [_writeEdit()];
      case GLDataInputKind.update:
        return [_writeUpdate(input)];
      default:
        return _writePatch(input);
    }
  }

  List<String> _writePatch(GLInputDefinition input) {
    final utils = serializer.codeGenUtils;
    return [
      utils.createMethod(returnType: 'public $_map', methodName: 'toStore', statements: [
        'GLUpdate update = new GLUpdate();',
        'writeTo(update, "");',
        'return update.toMap();',
      ]),
      utils.createMethod(
          returnType: 'public void',
          methodName: 'writeTo',
          arguments: ['GLUpdate update', 'String prefix'],
          statements: [for (final f in input.fields) _patchMember(input, f)]),
    ];
  }

  String _patchMember(GLInputDefinition input, GLField field) {
    final member = grammar.patchMemberOf(field)!;
    final name = _memberRef(field);
    final key = _prefixed(member.storedName);
    final String statement;
    switch (member.kind) {
      case GLPatchMemberKind.set:
        statement =
            'update.add("${grammar.store.dialect.setOperator}", $key, ${_stored(input, member.entityField, field.type, name)});';
        break;
      case GLPatchMemberKind.update:
        statement = '$name.writeTo(update, $key, ${_tagger(input, member.entityField)});';
        break;
      case GLPatchMemberKind.nested:
        statement = '$name.writeTo(update, ${_prefixed(grammar.nestedStoredPrefixOf(member.entityField))});';
        break;
      case GLPatchMemberKind.replace:
        statement = member.columnKeys.isEmpty
            ? 'update.add("${grammar.store.dialect.setOperator}", $key, ${_stored(input, member.entityField, field.type, name)});'
            : 'update.replace("${grammar.store.dialect.setOperator}", "${_unsetOperator()}", ${_prefixed(grammar.nestedStoredPrefixOf(member.entityField))}, $name.toStore(), ${_keys(member)});';
        break;
      case GLPatchMemberKind.unset:
        statement = member.columnKeys.isEmpty
            ? '$name.writeTo(update, $key, ${_tagger(input, member.entityField)});'
            : serializer.codeGenUtils.forEachLoop(type: 'String', variable: 'column', iterable: _keys(member), statements: [
                '$name.writeTo(update, ${_prefixed(grammar.nestedStoredPrefixOf(member.entityField), then: 'column')}, ${_tagger(input, member.entityField)});'
              ]);
        break;
    }
    return serializer.codeGenUtils.ifStatement(condition: '$name != null', ifBlockStatements: [statement]);
  }

  String _unsetOperator() => grammar.store.dialect.updateTerm(GLPatchOperator.unset).name;

  String _keys(GLPatchMember member) => 'new String[] {${member.columnKeys.map(javaLiteral).join(', ')}}';

  String _writeEdit() => serializer.codeGenUtils.createMethod(
      returnType: 'public void',
      methodName: 'writeTo',
      arguments: ['GLUpdate update', 'String key'],
      statements: ['update.edit(key, this.filter.toStore(), prefix -> this.patch.writeTo(update, prefix));']);

  String _writeUpdate(GLInputDefinition input) => serializer.codeGenUtils.createMethod(
      returnType: 'public void',
      methodName: 'writeTo',
      arguments: ['GLUpdate update', 'String key', 'UnaryOperator<Object> tag'],
      statements: [for (final f in input.fields) _updateOperator(input, f)]);

  String _updateOperator(GLInputDefinition input, GLField field) {
    final operator = grammar.patchOperatorOf(field)!;
    if (operator.isElementEdit) {
      final member = _memberRef(field);
      return serializer.codeGenUtils.ifStatement(condition: '$member != null', ifBlockStatements: [
        if (grammar.optionalListUpdates.contains(input)) 'update.requireList(key);',
        operator == GLPatchOperator.update
            ? '$member.writeTo(update, key);'
            : 'update.editAll(key, prefix -> $member.writeTo(update, prefix));'
      ]);
    }
    final dialect = grammar.store.dialect;
    final term = dialect.updateTerm(operator);
    final name = field.codeName;
    final type = field.type;
    String tagged(GLType of, String source) =>
        'tag.apply(${serializer.inStoreForm(() => serializer.toJsonExpr(of, source, context: input))})';
    var condition = '$name != null';
    final String value;
    switch (operator) {
      case GLPatchOperator.unset:
        condition = 'Boolean.TRUE.equals($name)';
        value = '""';
        break;
      case GLPatchOperator.pop:
        value = '$name.value()';
        break;
      default:
        final document = grammar.inputs.containsKey(type.firstType.token);
        String stored(GLType of, String source) => document ? 'tag.apply($source.toStore())' : tagged(of, source);
        value = type is GLListType ? 'GLQuery.list($name, element -> ${stored(type.type, 'element')})' : stored(type, name);
    }
    if (type is GLListType) input.addImport('$_package.client.GLQuery');
    final method = term.each ? 'addEach' : 'add';
    return serializer.codeGenUtils
        .ifStatement(condition: condition, ifBlockStatements: ['update.$method("${term.name}", key, $value);']);
  }

  /// The sort field enums carry their stored path, the direction enum the value of the store.
  /// The sort direction and pop position enums carry the value of the store.
  String serializeStoreEnum(GLEnumDefinition definition) {
    final utils = serializer.codeGenUtils;
    final dialect = grammar.store.dialect;
    final sortField = definition.token != sortDirectionEnumName && definition.token != popPositionEnumName;
    final type = sortField ? 'String' : 'Object';
    String literal(GLEnumValue value) {
      if (sortField) return javaLiteral(grammar.sortPathOf(value)!);
      final order = grammar.sortOrderOf(value);
      return javaLiteral(order != null ? dialect.sortDirection(order) : dialect.popValue(grammar.popPositionOf(value)!));
    }
    return serializer.serializeWithImport(
        definition,
        utils.createEnum(enumName: definition.codeName, enumValues: [
          for (final value in definition.values) '${value.codeName}(${literal(value)})'
        ], methods: [
          'private final $type value;',
          utils.createMethod(
              methodName: definition.codeName, arguments: ['$type value'], statements: ['this.value = value;']),
          utils.createMethod(returnType: 'public $type', methodName: 'value', statements: ['return value;']),
        ]));
  }

  String serializeOptions(GLOptionsType options) {
    final utils = serializer.codeGenUtils;
    final name = options.name;
    final direction = grammar.enums[sortDirectionEnumName]!.codeName;
    String setter(String method, List<String> arguments, List<String> statements) => utils.createMethod(
        returnType: 'public $name', methodName: method, arguments: arguments, statements: [...statements, 'return this;']);
    return [
      'import $_package.enums.${options.sortFields.codeName};',
      'import $_package.enums.$direction;',
      'import java.util.ArrayList;',
      'import java.util.Arrays;',
      'import java.util.LinkedHashMap;',
      'import java.util.List;',
      'import java.util.Map;',
      '',
      utils.createClass(className: name, statements: [
        'private final List<Object> sort = new ArrayList<>();',
        if (options.paging) ...['private Integer limit;', 'private Integer skip;'],
        if (options.timezone) 'private String timezone;',
        '',
        setter('sort', ['${options.sortFields.codeName} field', '$direction direction'],
            ['sort.add(Arrays.asList(field.value(), direction.value()));']),
        if (options.paging)
          for (final paging in ['limit', 'skip']) setter(paging, ['Integer $paging'], ['this.$paging = $paging;']),
        if (options.timezone) setter('timezone', ['String timezone'], ['this.timezone = timezone;']),
        utils.createMethod(returnType: 'public $_map', methodName: 'toStore', statements: [
          '$_map options = new LinkedHashMap<>();',
          'options.put("sort", ${_either('sort.isEmpty()', 'null', 'new ArrayList<>(sort)')});',
          if (options.paging) ...['options.put("limit", limit);', 'options.put("skip", skip);'],
          if (options.timezone) 'options.put("timezone", timezone);',
          'return options;',
        ]),
      ]),
    ].join('\n');
  }

  JavaDataResolverSerializer get resolving => JavaDataResolverSerializer(this);

  List<GLTypeDefinition> resolvedEntitiesOf(List<GLDataProjection> operations) =>
      grammar.handWrittenEntitiesOf(operations);

  bool _resolves(List<GLDataProjection> operations) =>
      operations.any((operation) => grammar.resolvedCallsOf(operation).isNotEmpty);

  List<String> _resolverArguments(List<GLTypeDefinition> entities) =>
      [for (final entity in entities) '${grammar.resolverInterfaceName(entity)} ${resolving.variableOf(entity)}'];

  /// The class of the client methods for the operations of one root: queries, mutations or rows.
  String serializeOperations(String className, List<GLDataProjection> operations, Iterable<String> packages) {
    final utils = serializer.codeGenUtils;
    final fields = [
      'GLDbAdapter adapter',
      if (_resolves(operations)) ...['GraphLinkDataClient client', ..._resolverArguments(resolvedEntitiesOf(operations))],
    ];
    return [
      for (final subPackage in packages) 'import $_package.$subPackage.*;',
      'import ${JavaImports.bigDecimal};',
      'import java.util.ArrayList;',
      'import java.util.Arrays;',
      'import java.util.Collections;',
      'import java.util.LinkedHashMap;',
      'import java.util.List;',
      'import java.util.Map;',
      'import java.util.Objects;',
      'import java.util.stream.Collectors;',
      '',
      utils.createClass(className: className, statements: [
        for (final field in fields) 'private final $field;',
        for (final operation in operations)
          'private static final $_map ${_constantName(operation)} = ${javaLiteral(grammar.commandOf(operation))};',
        '',
        utils.createMethod(methodName: className, arguments: fields, statements: [
          for (final field in fields) 'this.${field.split(' ').last} = ${field.split(' ').last};',
        ]),
        for (final operation in operations) ...[..._methods(operation), ...resolving.members(operation)],
      ]),
    ].join('\n');
  }

  /// [classes] maps each field of the client to the class of its operations and what they call.
  String serializeClient(Map<String, MapEntry<String, List<GLDataProjection>>> classes, Iterable<String> packages) {
    final utils = serializer.codeGenUtils;
    final entities = resolvedEntitiesOf([for (final operations in classes.values) ...operations.value]);
    final resolves = grammar.resolvers.isNotEmpty;
    final rows = entities.isNotEmpty;
    String construct(MapEntry<String, List<GLDataProjection>> operations) {
      final used = resolvedEntitiesOf(operations.value);
      final arguments = [
        'adapter',
        if (_resolves(operations.value)) ...['this', ...used.map(resolving.variableOf)],
      ];
      return 'new ${operations.key}(${arguments.join(', ')})';
    }

    final parameters = ['GLDbAdapter adapter', ..._resolverArguments(entities)];
    final names = ['adapter', ...entities.map(resolving.variableOf)];
    final assignments = [
      for (final entity in entities)
        'Objects.requireNonNull(${resolving.variableOf(entity)}, "${resolving.variableOf(entity)}");',
      if (rows) 'this.rows = new GraphLinkDataRows(adapter);',
      for (final entry in classes.entries) 'this.${entry.key} = ${construct(entry.value)};',
    ];
    return [
      if (entities.isNotEmpty) ...[
        for (final subPackage in packages) 'import $_package.$subPackage.*;',
        'import java.util.Objects;',
        '',
      ],
      utils.createClass(className: 'GraphLinkDataClient', statements: [
        for (final entry in classes.entries) 'public final ${entry.value.key} ${entry.key};',
        if (rows) ...[
          '/** Reads of stored fields only: what a resolver uses. */',
          'public final GraphLinkDataRows rows;',
        ],
        if (resolves) 'final GLResolutionPath path;',
        if (rows) ...[for (final parameter in parameters) 'private final $parameter;'],
        '',
        if (!rows)
          utils.createMethod(returnType: 'public', methodName: 'GraphLinkDataClient', arguments: parameters, statements: [
            if (resolves) 'this.path = GLResolutionPath.NONE;',
            ...assignments,
          ])
        else ...[
          utils.createMethod(returnType: 'public', methodName: 'GraphLinkDataClient', arguments: parameters, statements: [
            'this(${[...names, 'GLResolutionPath.NONE'].join(', ')});',
          ]),
          utils.createMethod(
              returnType: 'private',
              methodName: 'GraphLinkDataClient',
              arguments: [...parameters, 'GLResolutionPath path'],
              statements: [
                for (final name in names) 'this.$name = $name;',
                'this.path = path;',
                ...assignments,
              ]),
          '/** The same client, for a resolver: reading through it cannot loop back into [below]. */',
          utils.createMethod(
              returnType: 'GraphLinkDataClient',
              methodName: 'within',
              arguments: ['GLResolutionPath below'],
              statements: ['return new GraphLinkDataClient(${[...names, 'below'].join(', ')});']),
        ],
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

  String _returnType(GLDataProjection projection) {
    final field = projection.operation.field;
    switch (projection.operation.resultKind) {
      case GLOperationKind.findMany:
        return 'List<${projection.resultType!.codeName}>';
      case GLOperationKind.findOne:
      case GLOperationKind.updateOne:
      case GLOperationKind.deleteOne:
        return projection.resultType!.codeName;
      case GLOperationKind.count:
        return field.type.token == 'Int' ? 'int' : 'long';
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
        return field.type.isList ? 'List<${projection.resultType!.codeName}>' : projection.resultType!.codeName;
      case GLOperationKind.native:
        return _nativeReturnType(projection);
    }
  }

  String _nativeReturnType(GLDataProjection projection) {
    final field = projection.operation.field;
    final native = projection.operation.native!;
    if (native.returnsDocuments) {
      return field.type.isList ? 'List<${projection.resultType!.codeName}>' : projection.resultType!.codeName;
    }
    if (native.command == GLNativeCommand.count) return field.type.token == 'Int' ? 'int' : 'long';
    return serializer.serializeType(field.type);
  }

  List<String> _methods(GLDataProjection projection) {
    final utils = serializer.codeGenUtils;
    final options = grammar.optionsTypeOf(projection.operation);
    final returnType = _returnType(projection);
    final names = <String>[];
    final arguments = <String>[];
    for (final argument in grammar.parametersOf(projection)) {
      final name = _parameter(projection, argument);
      names.add(name);
      arguments.add('${serializer.serializeType(argument.type)} $name');
    }
    final native = projection.operation.native;
    final body = native != null
        ? [
            '$_map glVariables__ = new LinkedHashMap<>();',
            ..._bindNative(projection),
            if (native.command.isWrite) ...[
              '$_map glBound__ = GLDbBinder.bind(${_constantName(projection)}, glVariables__);',
              ..._guardNative(projection),
              '$_map glResult__ = this.adapter.execute(GLDoc.of("native", glBound__));',
            ] else
              '$_map glResult__ = this.adapter.execute(GLDoc.of("native", GLDbBinder.bind(${_constantName(projection)}, glVariables__)));',
            ...native.writesAs == null ? _decodeNative(projection, returnType) : _decode(projection, returnType),
          ]
        : [
      '$_map glVariables__ = new LinkedHashMap<>();',
      ..._bindFilter(projection),
      ..._bindHaving(projection),
      ..._bindPatch(projection),
      ..._bindDocument(projection),
      ..._bindOptions(projection),
      projection.operation.aggregate != null
          ? '$_map glResult__ = this.adapter.execute(GLDoc.of("native", GLDbBinder.bind(${_constantName(projection)}, glVariables__)));'
          : '$_map glResult__ = this.adapter.execute(GLDbBinder.bind(${_constantName(projection)}, glVariables__));',
      ..._decode(projection, returnType),
    ];
    String method(List<String> args, List<String> statements) => utils.createMethod(
        returnType: 'public $returnType', methodName: methodName(projection), arguments: args, statements: statements);
    if (options == null) return [method(arguments, body)];
    return [
      method(arguments, ['return ${methodName(projection)}(${[...names, 'null'].join(', ')});']),
      method([...arguments, '${options.name} options'], body),
    ];
  }

  String _throwIf(String condition, String exception, String message) => serializer.codeGenUtils
      .ifStatement(condition: condition, ifBlockStatements: ['throw ${exception.contains('.') ? '' : 'new '}$exception("$message");']);

  List<String> _bindFilter(GLDataProjection projection) {
    final operation = projection.operation;
    final filter = operation.filter;
    final passed = projection.passes(filter);
    final name = methodName(projection);
    if (!passed && !operation.rejectsEmptyFilter) return const [];
    return [
      if (passed && !filter!.type.nullable) 'Objects.requireNonNull(filter, "filter");',
      '$_map glWhere__ = ${passed ? _either('filter == null', 'null', 'filter.toStore()') : 'null'};',
      if (operation.rejectsEmptyFilter)
        _throwIf('glWhere__ == null || GLQuery.matchesAll(glWhere__)', 'GLDbException',
            '$name: the filter is empty or matches every document'),
      'glVariables__.put("filter", glWhere__);',
    ];
  }

  List<String> _bindHaving(GLDataProjection projection) {
    final having = projection.operation.having;
    if (!projection.passes(having)) return const [];
    return ['glVariables__.put("$glHavingSlot", ${_either('having == null', 'null', 'having.toStore()')});'];
  }

  /// An argument as the store holds it: tagged when its type has a tag, and `ID` as the `@glId` of the entity.
  String _nativeValue(GLDataProjection projection, GLArgumentDefinition argument, String name) {
    final entityId = grammar.idFieldOf(projection.operation.entity);
    final field = argument.type.firstType.token == 'ID'
        ? entityId
        : GLField(name: argument.tokenInfo, type: argument.type, arguments: [], directives: []);
    return serializer.inStoreForm(
        () => serializer.forField(field, () => serializer.toJsonExpr(argument.type, name, context: null),
            tag: projection.operation.native?.tagOf(argument)));
  }

  List<String> _bindNative(GLDataProjection projection) => [
        for (final argument in grammar.parametersOf(projection))
          'glVariables__.put("${argument.bareName}", '
              '${_nativeValue(projection, argument, _parameter(projection, argument))});'
      ];

  /// A native write is refused when its bound filter or update is empty, as a built write is.
  List<String> _guardNative(GLDataProjection projection) {
    final native = projection.operation.native!;
    if (!native.command.isWrite) return const [];
    final statements = native.statementKey == null ? 'null' : '"${native.statementKey}"';
    String guard(String method, String key) =>
        'GLDbBinder.$method(GLDbBinder.part(glBound__, $statements, "$key"), "${methodName(projection)}");';
    return [
      if (projection.operation.rejectsEmptyFilter) guard('requireFilter', native.filterKey),
      if (native.updateKey != null) guard('requireUpdate', native.updateKey!),
    ];
  }

  List<String> _decodeNative(GLDataProjection projection, String returnType) {
    final utils = serializer.codeGenUtils;
    final native = projection.operation.native!;
    final field = projection.operation.field;
    final resolves = grammar.resolvedCallsOf(projection).isNotEmpty;
    String resolved(String documents) => resolves ? '${resolving.resolveMethodName(projection)}($documents)' : documents;
    if (native.command == GLNativeCommand.count) {
      const value = '((Number) glResult__.get("n")).longValue()';
      return ['return ${returnType == 'int' ? 'Math.toIntExact($value)' : value};'];
    }
    if (!native.returnsDocuments) {
      final entityId = grammar.idFieldOf(projection.operation.entity);
      final context = field.type.token == 'ID' ? entityId : GLField(name: field.name, type: field.type, arguments: [], directives: []);
      const values = 'glResult__.get("values")';
      final read = serializer.inStoreForm(() => serializer.forField(context, () => serializer.fromJsonExpr(field.type, values)));
      return ['return GLStore.field("${projection.operation.valuesPath}", $values, () -> $read);'];
    }
    final type = projection.resultType!.codeName;
    if (field.type.isList) {
      return [
        '$returnType glFound__ = new ArrayList<>();',
        utils.forEachLoop(
            type: _map,
            variable: 'glDocument__',
            iterable: resolved('GLDbBinder.documents(glResult__)'),
            statements: ['glFound__.add($type.fromStore(glDocument__));']),
        'return glFound__;',
      ];
    }
    return [
      'List<$_map> glDocuments__ = GLDbBinder.documents(glResult__);',
      _throwIf('glDocuments__.size() > 1', 'GLDbException.decode', '${methodName(projection)}: more than one result'),
      'return ${_either('glDocuments__.isEmpty()', 'null', '$type.fromStore(${resolved('glDocuments__')}.get(0))')};',
    ];
  }

  List<String> _bindPatch(GLDataProjection projection) {
    final operation = projection.operation;
    if (operation.patch == null) return const [];
    final setOnInsert = grammar.store.dialect.updateTerm(GLPatchOperator.setOnInsert).name;
    return [
      'Objects.requireNonNull(patch, "patch");',
      if (operation.editsElements) ...[
        'GLUpdate glUpdate__ = new GLUpdate();',
        'patch.writeTo(glUpdate__, "");',
        if (operation.kind == GLOperationKind.upsert) 'glUpdate__.refuseInsert(${serializer.stringLiteral(methodName(projection))});',
        '$_map glChanges__ = glUpdate__.toMap();',
        'glVariables__.put("$glArrayFiltersSlot", glUpdate__.arrayFilters());',
        'glVariables__.put("filter", glUpdate__.guard(glWhere__));',
      ] else
        '$_map glChanges__ = patch.toStore();',
      if (operation.rejectsSetOnInsert)
        _throwIf('glChanges__.containsKey("$setOnInsert")', 'GLDbException',
            '${methodName(projection)}: setOnInsert only applies to an upsert'),
      if (operation.kind == GLOperationKind.upsert)
        'GLDbBinder.requireInsertable(glWhere__, glChanges__, ${javaLiteral(grammar.requiredStoredPathsOf(operation.entity))}, ${serializer.stringLiteral(methodName(projection))});',
      'glVariables__.put("patch", glChanges__);',
    ];
  }

  List<String> _bindDocument(GLDataProjection projection) {
    final document = projection.operation.document;
    if (document == null) return const [];
    final name = _parameter(projection, document);
    final required = 'Objects.requireNonNull($name, "$name");';
    if (projection.operation.kind == GLOperationKind.insertOne) {
      return [required, 'glVariables__.put("$glDocumentSlot", $name.toStore());'];
    }
    return [
      required,
      serializer.codeGenUtils.ifStatement(condition: '$name.isEmpty()', ifBlockStatements: ['return new ArrayList<>();']),
      'glVariables__.put("$glDocumentsSlot", $name.stream().map(glItem__ -> glItem__.toStore()).collect(Collectors.toList()));',
    ];
  }

  List<String> _bindOptions(GLDataProjection projection) {
    final options = grammar.optionsTypeOf(projection.operation);
    if (options == null) return const [];
    return [
      '$_map glStore__ = GLDbBinder.options(${_either('options == null', 'null', 'options.toStore()')}, ${javaLiteral(options.tieBreakers)});',
      'glVariables__.put("options", glStore__);',
      if (options.paging)
        serializer.codeGenUtils.ifStatement(
            condition: 'GLDbBinder.noRows(glStore__)', ifBlockStatements: ['return new ArrayList<>();']),
      if (projection.operation.aggregate?.grouped ?? false)
        'glVariables__.put("$glSortDocumentSlot", GLDbBinder.sortDocument(${_either('glStore__ == null', 'null', 'glStore__.get("sort")')}));',
      if (projection.operation.kind == GLOperationKind.findOne) ...[
        'boolean glSorted__ = glStore__ != null && glStore__.get("sort") != null;',
        'glVariables__.put("$glMatchLimitSlot", glSorted__ ? 1 : 2);',
      ],
    ];
  }

  /// A stored id as the `@glId` field of [projection]'s entity reads it.
  String _readId(GLDataProjection projection, String stored) {
    final id = grammar.idFieldOf(projection.operation.entity);
    return serializer.inStoreForm(() => serializer.forField(id, () => serializer.fromJsonExpr(id.type, stored)));
  }

  List<String> _decode(GLDataProjection projection, String returnType) {
    final utils = serializer.codeGenUtils;
    final resolves = grammar.resolvedCallsOf(projection).isNotEmpty;
    String resolved(String documents) => resolves ? '${resolving.resolveMethodName(projection)}($documents)' : documents;
    String one(String document) => resolves ? '${resolved('Collections.singletonList($document)')}.get(0)' : document;
    switch (projection.operation.resultKind) {
      case GLOperationKind.findMany:
        final type = projection.resultType!.codeName;
        return [
          '$returnType glFound__ = new ArrayList<>();',
          utils.forEachLoop(
              type: _map,
              variable: 'glDocument__',
              iterable: resolved('GLDbBinder.documents(glResult__)'),
              statements: ['glFound__.add($type.fromStore(glDocument__));']),
          'return glFound__;',
        ];
      case GLOperationKind.findOne:
        return [
          'List<$_map> glDocuments__ = GLDbBinder.documents(glResult__);',
          _throwIf('glDocuments__.size() > 1', 'GLDbException.decode', '${methodName(projection)}: more than one match'),
          'return ${_either('glDocuments__.isEmpty()', 'null', '$returnType.fromStore(${resolved('glDocuments__')}.get(0))')};',
        ];
      case GLOperationKind.updateOne:
      case GLOperationKind.deleteOne:
        return [
          '$_map glDocument__ = GLDbBinder.document(glResult__);',
          'return ${_either('glDocument__ == null', 'null', '$returnType.fromStore(${one('glDocument__')})')};',
        ];
      case GLOperationKind.count:
        const value = '((Number) glResult__.get("n")).longValue()';
        return ['return ${returnType == 'int' ? 'Math.toIntExact($value)' : value};'];
      case GLOperationKind.exists:
        return ['return !GLDbBinder.documents(glResult__).isEmpty();'];
      case GLOperationKind.insertOne:
        return ['return ${_readId(projection, 'glResult__.get("insertedId")')};'];
      case GLOperationKind.insertMany:
        return [
          '$returnType glIds__ = new ArrayList<>();',
          utils.forEachLoop(
              type: 'Object',
              variable: 'glId__',
              iterable: '(List<?>) glResult__.get("insertedIds")',
              statements: ['glIds__.add(${_readId(projection, 'glId__')});']),
          'return glIds__;',
        ];
      case GLOperationKind.aggregate:
        final type = projection.resultType!.codeName;
        if (projection.operation.field.type.isList) {
          return [
            '$returnType glFound__ = new ArrayList<>();',
            utils.forEachLoop(
                type: _map,
                variable: 'glDocument__',
                iterable: 'GLDbBinder.documents(glResult__)',
                statements: ['glFound__.add($type.fromStore(glDocument__));']),
            'return glFound__;',
          ];
        }
        return [
          'List<$_map> glDocuments__ = GLDbBinder.documents(glResult__);',
          'return $type.fromStore(${_either('glDocuments__.isEmpty()', javaLiteral(projection.operation.aggregate!.emptyRow), 'glDocuments__.get(0)')});',
        ];
      case GLOperationKind.native:
        return _decodeNative(projection, returnType);
      case GLOperationKind.updateMany:
      case GLOperationKind.deleteMany:
        return ['return $returnType.fromJson(glResult__);'];
      case GLOperationKind.upsert:
        final tag = grammar.storeTagOf(grammar.idFieldOf(projection.operation.entity));
        const upsertedId = 'glResult__.get("upsertedId")';
        final read = tag == null ? upsertedId : serializer.readTagged(tag, upsertedId);
        return [
          '$_map glDecoded__ = new LinkedHashMap<>(glResult__);',
          'glDecoded__.put("upsertedId", Objects.toString($read, null));',
          'return $returnType.fromJson(glDecoded__);',
        ];
    }
  }

  /// A command template as Java.
  String javaLiteral(Object? value) {
    if (value == null) return 'null';
    if (value is String) return serializer.stringLiteral(value);
    if (value is List) return 'Arrays.<Object>asList(${value.map(javaLiteral).join(', ')})';
    if (value is Map) {
      return 'GLDoc.of(${[for (final e in value.entries) ...[javaLiteral(e.key), javaLiteral(e.value)]].join(', ')})';
    }
    if (value is int && (value < -2147483648 || value > 2147483647)) return '${value}L';
    return '$value';
  }
}
