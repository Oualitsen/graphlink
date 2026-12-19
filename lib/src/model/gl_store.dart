import 'package:graphlink/src/model/gl_mongo_dialect.dart';
import 'package:graphlink/src/model/gl_mongo_writes.dart';
import 'package:graphlink/src/model/gl_store_dialect.dart';
import 'package:graphlink/src/model/gl_store_writes.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';

/// A database behind the data layer: what it can do, and how its commands are written.
class GLStore {
  final String name;
  final bool supportsSubscriptions;
  final GLStoreDialect dialect;

  /// Makes what the members of filters and patches write, for the schema of a parser.
  final GLStoreWrites Function(GLParser grammar) writesFor;

  const GLStore(this.name, {required this.supportsSubscriptions, required this.dialect, required this.writesFor});
}

/// Change streams could carry subscriptions, but nothing generates them yet.
const mongoStore = GLStore('MongoDB', supportsSubscriptions: false, dialect: GLMongoDialect(), writesFor: GLMongoWrites.new);
