import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_argument.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_fragment.dart';
import 'package:graphlink/src/model/gl_queries.dart';
import 'package:graphlink/src/model/gl_query_element.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';

/// One root field of a client-style operation on data fields: its selection is what the store returns.
class GLDataProjection {
  final GLQueryDefinition query;
  /// Null for a rows twin, which selects nothing resolved.
  final GLQueryElement? element;
  final GLDataOperation operation;

  /// The collection or table of the entity.
  final String collection;

  /// The entity, or a projected type of it, for the operations that return documents; null for the others.
  final GLTypeDefinition? resultType;

  /// The stored paths to fetch; null for whole documents, or when no documents are returned.
  final List<String>? storedPaths;

  /// The variable that fills each argument of the data field that the operation passes.
  final Map<GLArgumentDefinition, String> variables;

  const GLDataProjection(this.query, this.element, this.operation,
      {required this.collection, this.resultType, this.storedPaths, this.variables = const {}});

  bool passes(GLArgumentDefinition? argument) => argument != null && variables.containsKey(argument);
}

const _documentKinds = {
  GLOperationKind.findMany,
  GLOperationKind.findOne,
  GLOperationKind.updateOne,
  GLOperationKind.deleteOne,
};

const _resultKinds = {GLOperationKind.updateMany, GLOperationKind.upsert, GLOperationKind.deleteMany};

const _projectedDirectives = {glId, glField, glResolved};

extension GLGrammarDataProjectionExtension on GLParser {
  List<GLDataProjection> dataProjectionsOf(GLQueryDefinition query) => dataProjections[query] ?? const [];

  /// A selected resolved field needs its keys, selected or not.
  void addResolverKeys(GLTypeDefinition type, Map<String, GLProjection> selected) {
    if (!storeSerialization || !isStoreType(type)) return;
    final keys = [
      for (final field in type.fields)
        if (selected.containsKey(field.name.token)) ...?resolverOf(field)?.keyFields
    ];
    for (final key in keys) {
      selected.putIfAbsent(key.name.token, () => plainProjection(key));
    }
  }

  /// The selection of [field] alone, as if the operation had written it.
  GLProjection plainProjection(GLField field) =>
      GLProjection(fragmentName: null, token: field.name, alias: null, block: null, directives: []);

  /// A field of a projected store type keeps what says how [source] is stored.
  void copyStoreDirectives(GLTypeDefinition type, GLField source, GLField projected) {
    if (!storeSerialization || !isStoreType(type)) return;
    source.getDirectives().where((d) => _projectedDirectives.contains(d.token)).forEach(projected.addDirectiveIfAbsent);
  }

  /// The operations a client method is generated for: those with one root field. Batches are not generated yet.
  List<GLDataProjection> get generatedDataOperations => [
        for (final batch in dataProjections.values)
          if (batch.length == 1) batch.single
      ];

  List<String> get skippedDataOperations => [
        for (final entry in dataProjections.entries)
          if (entry.value.length > 1) entry.key.tokenInfo.token
      ];

  /// The arguments of the data field that [projection] passes, in the order the operation declares its variables.
  List<GLArgumentDefinition> parametersOf(GLDataProjection projection) => [
        for (final declared in projection.query.arguments)
          for (final passed in projection.variables.entries)
            if (passed.value == declared.token) passed.key
      ];

  /// The generated results of the writes to many documents that [generatedDataOperations] return.
  Set<GLTypeDefinition> get writeResultTypes => {
        for (final projection in generatedDataOperations)
          if (_resultKinds.contains(projection.operation.resultKind)) types[projection.operation.field.type.token]!
      };

  /// The command of [projection], with its slots, in the words of the store.
  Map<String, Object> commandOf(GLDataProjection projection) => store.dialect.command(projection);

  /// Describes the operations whose root field is a data field.
  void buildDataProjections() {
    if (!storeSerialization) return;
    for (final query in queries.values) {
      if (query.type == GLQueryType.subscription) continue;
      final root = types[schema.getByQueryType(query.type)];
      if (root == null) continue;
      for (final element in query.elements) {
        final field = root.getFieldByName(element.token);
        final operation = field == null ? null : dataOperationOf(field);
        if (operation == null) continue;
        Never fail(String message) => throw ParseException('${query.tokenInfo.token}: $message', info: query.tokenInfo);
        _rejectUnsupportedRoot(element, fail);
        (dataProjections[query] ??= []).add(_projectionOf(query, element, operation, fail));
      }
    }
    registerRowTypes();
  }

  /// The reads a resolver uses: one per data query, with its arguments, returning row types and resolving nothing.
  /// Only generated when a resolver is hand-written, since only a resolver needs them.
  List<GLDataProjection> get rowsOperations {
    if (resolverInterfaces.isEmpty) return const [];
    final root = types[schema.getByQueryType(GLQueryType.query)];
    return [
      for (final field in root?.fields ?? const <GLField>[])
        if (dataOperationOf(field) != null) _rowsOperationOf(field, dataOperationOf(field)!)
    ];
  }

  GLDataProjection _rowsOperationOf(GLField field, GLDataOperation operation) {
    final native = operation.native;
    final documents = native?.returnsDocuments ?? _documentKinds.contains(operation.kind);
    final returned = types[field.type.firstType.token];
    final resultType = returned == null || !(documents || operation.kind == GLOperationKind.aggregate)
        ? null
        : (isEntity(returned) ? rowTypeOf(returned) : returned);
    return GLDataProjection(
        GLQueryDefinition(field.name, [], field.arguments, [], GLQueryType.query), null, operation,
        collection: collectionNameOf(operation.entity),
        resultType: resultType,
        storedPaths: resultType == null || native != null ? null : storedPathsOf(resultType),
        variables: {for (final argument in field.arguments) argument: argument.token});
  }

  void _rejectUnsupportedRoot(GLQueryElement element, Never Function(String) fail) {
    if (element.alias != null) fail('aliases are not supported in data operations (${element.alias!.token})');
    if (element.hasDirective(includeDirective) || element.hasDirective(skipDirective)) {
      fail('@include and @skip are not supported in data operations');
    }
  }

  GLDataProjection _projectionOf(
      GLQueryDefinition query, GLQueryElement element, GLDataOperation operation, Never Function(String) fail) {
    final variables = _variablesOf(element, operation, fail);
    for (final needed in [operation.patch, operation.document]) {
      if (needed != null && !variables.containsKey(needed)) {
        fail("'${element.token}' needs its argument '${needed.token.replaceFirst(r'$', '')}'");
      }
    }
    final collection = collectionNameOf(operation.entity);
    if (element.block != null) _rejectUnsupportedSelections(element.block!.projections, fail);
    if (_resultKinds.contains(operation.resultKind)) {
      final returned = operation.field.type.token;
      if (element.projectedType?.token != returned) fail('$returned is returned whole: select all of its fields');
      return GLDataProjection(query, element, operation, variables: variables, collection: collection);
    }
    if (operation.kind == GLOperationKind.aggregate) {
      final returned = operation.field.type.firstType.token;
      if (element.projectedType?.token != returned) fail('$returned is returned whole: select all of its fields');
      return GLDataProjection(query, element, operation,
          resultType: types[returned], variables: variables, collection: collection);
    }
    final nativeDocuments = operation.native?.returnsDocuments ?? false;
    if (nativeDocuments) {
      final result = element.projectedType!;
      _addProjectedStoreTypes(result, {});
      return GLDataProjection(query, element, operation, resultType: result, variables: variables, collection: collection);
    }
    if (!_documentKinds.contains(operation.kind)) return GLDataProjection(query, element, operation, variables: variables, collection: collection);
    final result = element.projectedType!;
    _addProjectedStoreTypes(result, {});
    final whole = result.token == operation.entity.token;
    return GLDataProjection(query, element, operation,
        resultType: result, storedPaths: whole ? null : storedPathsOf(result), variables: variables, collection: collection);
  }

  Map<GLArgumentDefinition, String> _variablesOf(
      GLQueryElement element, GLDataOperation operation, Never Function(String) fail) {
    final variables = <GLArgumentDefinition, String>{};
    for (final definition in operation.field.arguments) {
      final name = definition.token.replaceFirst(r'$', '');
      final passed = element.arguments.where((a) => a.token.replaceFirst(r'$', '') == name);
      if (passed.isEmpty) {
        if (!definition.type.nullable) fail("'${element.token}' needs its argument '$name'");
        continue;
      }
      if (!passed.first.isVariableReference) fail("pass a variable for '$name', not a value");
      variables[definition] = passed.first.value as String;
    }
    return variables;
  }

  void _rejectUnsupportedSelections(Map<String, GLProjection> projections, Never Function(String) fail) {
    for (final projection in projections.values) {
      if (projection.hasInculeOrSkipDiretives) fail('@include and @skip are not supported in data operations');
      if (projection.isFragmentReference) {
        _rejectUnsupportedSelections(getFragmentByName(projection.fragmentName!)!.block.projections, fail);
      } else if (projection is GLInlineFragmentsProjection) {
        for (final inline in projection.inlineFragments) {
          if (inline.getDirectiveByName(includeDirective) != null || inline.getDirectiveByName(skipDirective) != null) {
            fail('@include and @skip are not supported in data operations');
          }
          _rejectUnsupportedSelections(inline.block.projections, fail);
        }
      } else {
        if (projection.alias != null) fail('aliases are not supported in data operations (${projection.alias!.token})');
        if (projection.block != null) _rejectUnsupportedSelections(projection.block!.projections, fail);
      }
    }
  }

  /// The projected types under [type] that stand for part of a stored type.
  void _addProjectedStoreTypes(GLTypeDefinition type, Set<GLTypeDefinition> visited) {
    if (!visited.add(type)) return;
    final origin = type.derivedFromType;
    if (origin != null && origin.token != type.token && isStoreType(origin)) projectedStoreTypes.add(type);
    for (final field in type.fields) {
      final child = projectedTypes[field.type.firstType.token];
      if (child != null) _addProjectedStoreTypes(child, visited);
    }
  }

  List<String> storedPathsOf(GLTypeDefinition type, [String prefix = '']) {
    final origin = type.derivedFromType ?? type;
    final paths = <String>[];
    for (final field in storedFieldsOf(type)) {
      final declaredField = origin.getFieldByName(field.name.token)!;
      final path = '$prefix${storedNameOf(field)}';
      final declared = declaredField.type.firstType.token;
      final selected = field.type.firstType.token;
      final inner = '$prefix${nestedStoredPrefixOf(declaredField)}';
      if (types.containsKey(declared) && selected != declared) {
        paths.addAll(storedPathsOf(projectedTypes[selected]!, inner));
      } else if (isColumns(declaredField)) {
        paths.addAll(storedKeysOf(types[declared]!).keys.map((key) => '$inner$key'));
      } else {
        paths.add(path);
      }
    }
    return paths;
  }
}
