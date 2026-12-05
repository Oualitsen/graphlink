import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_sort_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/serializers/java/java_serializer.dart';

const _map = 'Map<String, Object>';

/// The Java of the database client: filters, sort enums, options and the query methods. What each member and command
/// means is decided on the IR; the store dialect names the operators.
class JavaDataSerializer {
  final JavaSerializer serializer;

  JavaDataSerializer(this.serializer);

  GLParser get grammar => serializer.grammar;

  String get _package => serializer.importPrefix;

  String serializeFilter(GLInputDefinition input) {
    final comparison = grammar.generatedComparisonTypes.contains(input);
    input
      ..addImport('java.util.Map')
      ..addImport('java.util.List')
      ..addImport('java.util.Arrays')
      ..addImport('$_package.client.GLQuery');
    final body = comparison ? _comparisonStatements(input) : _filterStatements(input);
    return serializer.serializeWithImport(
        input, serializer.codeGenUtils.createClass(className: input.codeName, statements: body));
  }

  List<String> _filterStatements(GLInputDefinition input) {
    final utils = serializer.codeGenUtils;
    final fields = input.fields.toList();
    final required = fields.where((f) => !f.type.nullable).toList();
    return [
      ...fields.map(_declaration),
      '',
      if (required.isNotEmpty)
        utils.createMethod(
            returnType: 'public',
            methodName: input.codeName,
            arguments: [for (final f in required) '${serializer.serializeType(f.type)} ${f.codeName}'],
            statements: [
              for (final f in required)
                'this.${f.codeName} = java.util.Objects.requireNonNull(${f.codeName}, "${input.token}.${f.name.token}");'
            ]),
      for (final f in fields) ..._setters(input, f),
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

  String _declaration(GLField field) => 'private ${serializer.serializeType(field.type)} ${field.codeName};';

  List<String> _setters(GLInputDefinition owner, GLField field) {
    final utils = serializer.codeGenUtils;
    final type = field.type;
    String setter(String argument, String value) => utils.createMethod(
        returnType: 'public ${owner.codeName}',
        methodName: field.codeName,
        arguments: [argument],
        statements: ['this.${field.codeName} = $value;', 'return this;']);
    return [
      setter('${serializer.serializeType(type)} ${field.codeName}', field.codeName),
      if (type is GLListType)
        setter('${serializer.serializeType(type.type)}... ${field.codeName}', 'Arrays.asList(${field.codeName})'),
    ];
  }

  String _write(GLInputDefinition input, GLField field) {
    final utils = serializer.codeGenUtils;
    final member = grammar.filterMemberOf(field)!;
    final dialect = grammar.store.dialect;
    final name = field.codeName;
    final key = 'prefix + "${member.storedName}"';
    switch (member.kind) {
      case GLFilterMemberKind.equality:
        final operators = input.fields
            .where((f) =>
                grammar.filterMemberOf(f)!.kind == GLFilterMemberKind.operators &&
                grammar.filterMemberOf(f)!.entityField == member.entityField)
            .toList();
        final entityField = member.entityField!;
        final value = serializer
            .inStoreForm(() => serializer.forField(entityField, () => serializer.toJsonExpr(field.type, name, context: input)));
        if (operators.isEmpty) return 'query.field($key, $value, null);';
        final other = operators.single.codeName;
        final tag = grammar.storeTagOf(entityField);
        if (tag != null) input.addImport('$_package.client.GLStore');
        final tagger = tag == null ? 'value -> value' : 'GLStore::${tag.write}';
        return 'query.field($key, $value, $other == null ? null : $other.toStore($tagger));';
      case GLFilterMemberKind.nested:
        final nested = member.elementMatch
            ? 'query.elementMatch($key, "${dialect.elementMatch}", $name.toStore());'
            : '$name.writeTo(query, prefix + "${member.storedName}.");';
        return utils.ifStatement(condition: '$name != null', ifBlockStatements: [nested]);
      case GLFilterMemberKind.and:
      case GLFilterMemberKind.or:
        final method = member.kind == GLFilterMemberKind.and ? 'and' : 'or';
        return utils.ifStatement(condition: '$name != null', ifBlockStatements: [
          'java.util.List<$_map> filters = new java.util.ArrayList<>();',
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
      ...fields.map(_declaration),
      '',
      for (final f in fields) ..._setters(input, f),
      utils.createMethod(
          returnType: 'public $_map',
          methodName: 'toStore',
          arguments: ['java.util.function.UnaryOperator<Object> tag'],
          statements: [
            '$_map operators = new java.util.LinkedHashMap<>();',
            for (final f in fields) _operator(input, f),
            'return operators.isEmpty() ? null : operators;',
          ]),
    ];
  }

  String _operator(GLInputDefinition input, GLField field) {
    final operator = grammar.filterOperatorOf(field)!;
    final name = field.codeName;
    final type = field.type;
    final String value;
    switch (operator) {
      case GLFilterOperator.exists:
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
        ifBlockStatements: ['operators.put("${grammar.store.dialect.filterOperator(operator)}", $value);']);
  }

  /// The sort field enums carry their stored path, the direction enum the value of the store.
  String serializeSortEnum(GLEnumDefinition definition) {
    final utils = serializer.codeGenUtils;
    final direction = definition.token == sortDirectionEnumName;
    final type = direction ? 'Object' : 'String';
    String literal(GLEnumValue value) => direction
        ? javaLiteral(grammar.store.dialect.sortDirection(grammar.sortOrderOf(value)!))
        : javaLiteral(grammar.sortPathOf(value)!);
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
        '',
        setter('sort', ['${options.sortFields.codeName} field', '$direction direction'],
            ['sort.add(Arrays.asList(field.value(), direction.value()));']),
        if (options.paging)
          for (final paging in ['limit', 'skip']) setter(paging, ['Integer $paging'], ['this.$paging = $paging;']),
        utils.createMethod(returnType: 'public $_map', methodName: 'toStore', statements: [
          '$_map options = new LinkedHashMap<>();',
          'options.put("sort", sort.isEmpty() ? null : new ArrayList<>(sort));',
          if (options.paging) ...['options.put("limit", limit);', 'options.put("skip", skip);'],
          'return options;',
        ]),
      ]),
    ].join('\n');
  }

  String serializeQueries(Iterable<String> packages) {
    final utils = serializer.codeGenUtils;
    final operations = grammar.generatedDataOperations;
    return [
      for (final subPackage in packages) 'import $_package.$subPackage.*;',
      'import java.util.ArrayList;',
      'import java.util.LinkedHashMap;',
      'import java.util.List;',
      'import java.util.Map;',
      '',
      utils.createClass(className: 'GraphLinkDataQueries', statements: [
        'private final GLDbAdapter adapter;',
        for (final operation in operations)
          'private static final $_map ${_constantName(operation)} = ${javaLiteral(grammar.commandOf(operation))};',
        '',
        utils.createMethod(
            methodName: 'GraphLinkDataQueries',
            arguments: ['GLDbAdapter adapter'],
            statements: ['this.adapter = adapter;']),
        for (final operation in operations) ..._methods(operation),
      ]),
    ].join('\n');
  }

  String _methodName(GLDataProjection projection) => projection.query.tokenInfo.token;

  String _constantName(GLDataProjection projection) => 'GL_${_methodName(projection)}';

  List<String> _methods(GLDataProjection projection) {
    final utils = serializer.codeGenUtils;
    final operation = projection.operation;
    final filter = projection.passes(operation.filter) ? operation.filter : null;
    final options = grammar.optionsTypeOf(operation);
    final filterType = filter == null ? null : grammar.inputs[filter.type.token]!.codeName;
    final kind = operation.kind;
    final String returnType;
    switch (kind) {
      case GLOperationKind.findMany:
        returnType = 'List<${projection.resultType!.codeName}>';
        break;
      case GLOperationKind.findOne:
        returnType = projection.resultType!.codeName;
        break;
      case GLOperationKind.count:
        returnType = operation.field.type.token == 'Int' ? 'int' : 'long';
        break;
      default:
        returnType = 'boolean';
    }
    final arguments = [if (filterType != null) '$filterType filter'];
    final passed = [if (filterType != null) 'filter'];
    final body = [
      if (filter != null && !filter.type.nullable) 'java.util.Objects.requireNonNull(filter, "filter");',
      '$_map variables = new LinkedHashMap<>();',
      if (filter != null) 'variables.put("filter", filter == null ? null : filter.toStore());',
      if (options != null) ...[
        '$_map store = options == null ? null : options.toStore();',
        'variables.put("options", store);',
      ],
      if (kind == GLOperationKind.findOne) ...[
        'boolean sorted = store != null && store.get("sort") != null;',
        'variables.put("matchLimit", sorted ? 1 : 2);',
      ],
      '$_map result = adapter.execute(GLDbBinder.bind(${_constantName(projection)}, variables));',
      ..._decode(projection, returnType),
    ];
    String method(List<String> args, List<String> statements) => utils.createMethod(
        returnType: 'public $returnType', methodName: _methodName(projection), arguments: args, statements: statements);
    if (options == null) return [method(arguments, body)];
    return [
      method(arguments, ['return ${_methodName(projection)}(${[...passed, 'null'].join(', ')});']),
      method([...arguments, '${options.name} options'], body),
    ];
  }

  List<String> _decode(GLDataProjection projection, String returnType) {
    final utils = serializer.codeGenUtils;
    switch (projection.operation.kind) {
      case GLOperationKind.findMany:
        final type = projection.resultType!.codeName;
        return [
          '$returnType found = new ArrayList<>();',
          utils.forEachLoop(
              type: _map,
              variable: 'document',
              iterable: 'GLDbBinder.documents(result)',
              statements: ['found.add($type.fromStore(document));']),
          'return found;',
        ];
      case GLOperationKind.findOne:
        return [
          'List<$_map> documents = GLDbBinder.documents(result);',
          utils.ifStatement(
              condition: 'documents.size() > 1',
              ifBlockStatements: ['throw new IllegalStateException("${_methodName(projection)}: more than one match");']),
          'return documents.isEmpty() ? null : $returnType.fromStore(documents.get(0));',
        ];
      case GLOperationKind.count:
        const value = '((Number) result.get("n")).longValue()';
        return ['return ${returnType == 'int' ? 'Math.toIntExact($value)' : value};'];
      default:
        return ['return !GLDbBinder.documents(result).isEmpty();'];
    }
  }

  /// A command template as Java.
  String javaLiteral(Object value) {
    if (value is String) return serializer.stringLiteral(value);
    if (value is Map) {
      return 'GLDoc.of(${[for (final e in value.entries) ...[javaLiteral(e.key as Object), javaLiteral(e.value as Object)]].join(', ')})';
    }
    return '$value';
  }
}
