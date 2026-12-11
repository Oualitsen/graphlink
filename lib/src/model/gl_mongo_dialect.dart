import 'package:graphlink/src/model/gl_store_dialect.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_sort_extension.dart';

class GLMongoDialect extends GLStoreDialect {
  const GLMongoDialect();

  @override
  Map<String, Object> command(GLDataProjection projection) {
    final operation = projection.operation;
    if (operation.native != null) return Map<String, Object>.from(operation.native!.template);
    final collection = projection.collection;
    final filter = {if (projection.passes(operation.filter)) 'filter': glSlot(glFilterSlot)};
    final update = {
      if (operation.patch != null) 'update': glSlot(glPatchSlot),
      if (operation.editsElements) 'arrayFilters': glSlot(glArrayFiltersSlot),
    };
    final fields = {if (projection.storedPaths != null) 'projection': _fields(projection.storedPaths!)};
    final sort = {'sort': glSlot(glSortSlot)};
    switch (operation.kind) {
      case GLOperationKind.findMany:
        return {
          'find': collection,
          ...filter,
          ...fields,
          ...sort,
          'limit': glSlot(glLimitSlot),
          'skip': glSlot(glSkipSlot),
        };
      case GLOperationKind.findOne:
        return {'find': collection, ...filter, ...fields, ...sort, 'limit': glSlot(glMatchLimitSlot)};
      case GLOperationKind.count:
        return {'count': collection, ...filter};
      case GLOperationKind.exists:
        return {
          'find': collection,
          ...filter,
          'projection': {mongoIdName: 1},
          'limit': 1,
        };
      case GLOperationKind.insertOne:
        return {'insertOne': collection, 'document': glSlot(glDocumentSlot)};
      case GLOperationKind.insertMany:
        return {'insertMany': collection, 'documents': glSlot(glDocumentsSlot)};
      case GLOperationKind.updateMany:
        return {'updateMany': collection, ...filter, ...update};
      case GLOperationKind.upsert:
        return {'updateMany': collection, ...filter, ...update, 'upsert': true};
      case GLOperationKind.deleteMany:
        return {'deleteMany': collection, ...filter};
      case GLOperationKind.updateOne:
        return {'findOneAndUpdate': collection, ...filter, ...update, ...fields, ...sort};
      case GLOperationKind.deleteOne:
        return {'findOneAndDelete': collection, ...filter, ...fields, ...sort};
      case GLOperationKind.native:
        throw StateError('a native operation has its own command');
    }
  }

  @override
  Map<String, Object> relationCommand(GLRelationQuery query) => {
        'find': query.collection,
        'filter': {
          query.matchedPath: {r'$in': glSlot(glKeysSlot)}
        },
        if (query.storedPaths != null) 'projection': _fields(query.storedPaths!),
      };

  @override
  String filterOperator(GLFilterOperator operator) =>
      operator == GLFilterOperator.regexOptions ? r'$options' : '\$${operator.memberName}';

  /// MongoDB has no top level `$not`; `$nor` of one filter is its negation.
  @override
  String logicalOperator(GLFilterMemberKind kind) {
    switch (kind) {
      case GLFilterMemberKind.and:
        return r'$and';
      case GLFilterMemberKind.or:
        return r'$or';
      case GLFilterMemberKind.not:
        return r'$nor';
      default:
        throw ArgumentError('$kind is not a logical operator');
    }
  }

  @override
  String get elementMatch => r'$elemMatch';

  @override
  String get setOperator => r'$set';

  @override
  GLUpdateTerm updateTerm(GLPatchOperator operator) {
    if (operator.isElementEdit) throw ArgumentError('${operator.name} is not an update operator');
    switch (operator) {
      case GLPatchOperator.pushAll:
        return const GLUpdateTerm(r'$push', each: true);
      default:
        return GLUpdateTerm('\$${operator.memberName}');
    }
  }

  @override
  Object popValue(GLPopPosition position) => position == GLPopPosition.first ? -1 : 1;

  @override
  Object sortDirection(GLSortOrder order) => order == GLSortOrder.ascending ? 1 : -1;

  /// MongoDB returns `_id` unless told not to.
  Map<String, Object> _fields(List<String> paths) =>
      {if (!paths.contains(mongoIdName)) mongoIdName: 0, for (final path in paths) path: 1};
}
