import 'package:graphlink/src/model/gl_store_dialect.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';

class GLMongoDialect extends GLStoreDialect {
  const GLMongoDialect();

  @override
  Map<String, Object> command(GLDataProjection projection) {
    final operation = projection.operation;
    final collection = projection.collection;
    final filter = {if (projection.passes(operation.filter)) 'filter': glSlot(glFilterSlot)};
    final update = {if (operation.patch != null) 'update': glSlot(glPatchSlot)};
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
    }
  }

  /// MongoDB returns `_id` unless told not to.
  Map<String, Object> _fields(List<String> paths) =>
      {if (!paths.contains(mongoIdName)) mongoIdName: 0, for (final path in paths) path: 1};
}
