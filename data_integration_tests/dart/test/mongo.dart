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

const _glTags = {
  r'$oid': r'$glOid',
  r'$date': r'$glDate',
  r'$numberDecimal': r'$glDecimal',
  r'$numberLong': r'$glLong',
  r'$numberInt': r'$glInt',
  r'$numberDouble': r'$glDouble',
};

Object? _inGraphLinkTags(Object? value) {
  if (value is List) return value.map(_inGraphLinkTags).toList();
  if (value is Map) return <String, dynamic>{for (final e in value.entries) _glTags[e.key] ?? e.key as String: _inGraphLinkTags(e.value)};
  return value;
}

/// The documents the command contract seeds, by collection, as the generated adapter takes them.
Map<String, dynamic> seed() => _inGraphLinkTags(
        (jsonDecode(File('../cases/binder_cases.json').readAsStringSync()) as Map<String, dynamic>)['seed']) as Map<String, dynamic>;

/// Inserts documents in GraphLink's tags, converted to BSON by the generated adapter.
Future<void> insert(Db db, String collection, List<dynamic> documents) =>
    GLMongoAdapter(db).execute({'insertMany': collection, 'documents': documents});

Future<Map<String, dynamic>> stored(Db db, String collection, Map<String, dynamic> filter) async =>
    (await db.collection(collection).findOne(filter))!;

ObjectId oid(String hex) => ObjectId.fromHexString(hex);
