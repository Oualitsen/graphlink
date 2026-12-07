import 'dart:convert';
import 'dart:io';

import 'package:data_store_tests/clients/users/adapters/gl_mongo_adapter.dart';
import 'package:mongo_dart/mongo_dart.dart';
import 'package:test/test.dart';

/// Opens an emptied database for the test and closes it when the test ends.
Future<Db> connect(String name) async {
  final uri = Platform.environment['MONGO_URI'] ?? 'mongodb://127.0.0.1:27917';
  final db = Db('$uri/$name');
  await db.open();
  await db.drop();
  addTearDown(db.close);
  return db;
}

/// The documents the command contract seeds, by collection, in Extended JSON.
Map<String, dynamic> seed() =>
    (jsonDecode(File('../cases/binder_cases.json').readAsStringSync()) as Map<String, dynamic>)['seed'] as Map<String, dynamic>;

/// Inserts Extended JSON documents, converted to BSON by the generated adapter.
Future<void> insert(Db db, String collection, List<dynamic> documents) =>
    GLMongoAdapter(db).execute({'insertMany': collection, 'documents': documents});

Future<Map<String, dynamic>> stored(Db db, String collection, Map<String, dynamic> filter) async =>
    (await db.collection(collection).findOne(filter))!;

ObjectId oid(String hex) => ObjectId.fromHexString(hex);
