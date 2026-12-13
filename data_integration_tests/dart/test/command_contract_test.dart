import 'dart:convert';
import 'dart:io';

import 'package:data_store_tests/clients/users/adapters/gl_mongo_adapter.dart';
import 'package:data_store_tests/clients/users/client/graph_link_data.dart';
import 'package:test/test.dart';

import 'mongo.dart';

final cases = jsonDecode(File('../cases/binder_cases.json').readAsStringSync()) as Map<String, dynamic>;
final commands = (cases['commands'] as List).cast<Map<String, dynamic>>();

/// Numbers by value: the table says 2, the driver returns 2 or 2.0.
Object? byValue(Object? value) {
  if (value is num) return value == value.truncate() ? value.truncate() : value;
  if (value is List) return value.map(byValue).toList();
  if (value is Map) {
    if (value.length == 1 && value.containsKey(r'$numberLong')) return int.parse(value[r'$numberLong'] as String);
    return value.map((key, item) => MapEntry(key, byValue(item)));
  }
  return value;
}

const _kindNames = {'DUPLICATE_KEY': 'duplicateKey', 'DATABASE': 'database', 'DECODE': 'decode', 'INVALID_ARGUMENT': 'invalidArgument'};

void main() {
  test('expected commands behave on a real database', () async {
    final db = await connect('graphlink_dart_command_contract');
    final adapter = GLMongoAdapter(db);
    for (final c in commands) {
      await db.drop();
      for (final entry in seed().entries) {
        await insert(db, entry.key, entry.value as List);
      }
      if (c.containsKey('error')) {
        await expectLater(adapter.execute(c['command'] as Map<String, dynamic>),
            throwsA(isA<GLDbException>().having((e) => e.kind.name, 'kind', _kindNames[c['error']])), reason: c['name'] as String);
        continue;
      }
      final expected = c['result'] as Map<String, dynamic>;
      final actual = await adapter.execute(c['command'] as Map<String, dynamic>);
      for (final key in ['upsertedId', 'insertedId']) {
        if (expected[key] == '*') {
          expect(actual[key], isNotNull, reason: c['name'] as String);
          actual[key] = '*';
        }
      }
      expect(byValue(actual), byValue(expected), reason: c['name'] as String);
      final collection = (c['collection'] ?? 'users') as String;
      if (c.containsKey('after')) {
        final stored = await adapter.execute({'find': collection, 'sort': [['_id', 1]]});
        expect(byValue(stored['documents']), byValue(c['after']), reason: c['name'] as String);
      }
      final types = ((c['types'] as Map<String, dynamic>?)?[collection] as Map<String, dynamic>?) ?? {};
      for (final entry in types.entries) {
        final wrong = await db.collection(collection).count({
          entry.key: {r'$exists': true, r'$not': {r'$type': entry.value}},
        });
        expect(wrong, 0, reason: '${c['name']}: $collection.${entry.key} is not of type ${entry.value}');
      }
    }
  });

  test('plan and vars bind to the command', () {
    for (final c in commands) {
      expect(byValue(GLDbBinder.bind(c['plan'] as Map<String, dynamic>, c['vars'] as Map<String, dynamic>)),
          byValue(c['command']), reason: c['name'] as String);
    }
  });
}
