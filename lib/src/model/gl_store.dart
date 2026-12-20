import 'package:graphlink/src/model/gl_mongo_dialect.dart';
import 'package:graphlink/src/model/mongo/gl_mongo_tree_builder.dart';
import 'package:graphlink/src/model/gl_store_dialect.dart';
import 'package:graphlink/src/model/gl_store_tree.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';

/// A database behind the data layer: what it can do, and how its commands are written.
class GLStore {
  final String name;
  final bool supportsSubscriptions;
  final GLStoreDialect dialect;

  /// Makes the tree builder of a parser's schema.
  final GLStoreTreeBuilder Function(GLParser grammar) treeBuilderFor;

  const GLStore(this.name, {required this.supportsSubscriptions, required this.dialect, required this.treeBuilderFor});
}

/// Change streams could carry subscriptions, but nothing generates them yet.
const mongoStore = GLStore('MongoDB', supportsSubscriptions: false, dialect: GLMongoDialect(), treeBuilderFor: GLMongoTreeBuilder.new);
