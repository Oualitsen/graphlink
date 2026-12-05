import 'package:graphlink/src/model/gl_mongo_dialect.dart';
import 'package:graphlink/src/model/gl_store_dialect.dart';

/// A database behind the data layer: what it can do, and how its commands are written.
class GLStore {
  final String name;
  final bool supportsSubscriptions;
  final GLStoreDialect dialect;

  const GLStore(this.name, {required this.supportsSubscriptions, required this.dialect});
}

/// Change streams could carry subscriptions, but nothing generates them yet.
const mongoStore = GLStore('MongoDB', supportsSubscriptions: false, dialect: GLMongoDialect());
