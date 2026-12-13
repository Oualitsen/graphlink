import 'package:data_store_tests/clients/complex.dart' as complex;
import 'package:data_store_tests/clients/users.dart';
import 'package:data_store_tests/clients/users/client/graph_link_store.dart';
import 'package:mongo_dart/mongo_dart.dart' hide State;
import 'package:test/test.dart';

import 'mongo.dart';

Future<dynamic> failure(Future<Object?> Function() call) async {
  try {
    await call();
  } on FormatException catch (e) {
    expect(e.runtimeType.toString(), 'GLDbException');
    return e;
  }
  fail('expected a GLDbException');
}

void main() {
  late Db db;
  late GraphLinkDataClient users;
  late complex.GraphLinkDataClient counters;

  setUp(() async {
    db = await connect('graphlink_dart_errors');
    users = GraphLinkDataClient(GLMongoAdapter(db));
    counters = complex.GraphLinkDataClient(complex.GLMongoAdapter(db));
  });

  test('a duplicate key is DUPLICATE_KEY with the driver error as cause', () async {
    await counters.mutations.createCounter(document: const complex.CounterInput(id: 1, hits: 1));
    final error = await failure(() => counters.mutations.createCounter(document: const complex.CounterInput(id: 1, hits: 2)));
    expect(error.kind, complex.GLDbErrorKind.duplicateKey);
    expect(error.cause, isNotNull);
  });

  test('a refused argument is INVALID_ARGUMENT', () async {
    final emptied = await failure(() => users.mutations.banUsers(filter: const UserFilter(), patch: UserPatch(name: 'x')));
    expect(emptied.kind, GLDbErrorKind.invalidArgument);
    expect(() => GLStore.oid('not an id'), throwsA(isA<GLDbException>().having((e) => e.kind, 'kind', GLDbErrorKind.invalidArgument)));
  });

  test('an undecodable stored document is DECODE', () async {
    await db.collection('users').insertOne({'user_name': 'x', 'tags': <String>[], 'createdAt': DateTime.utc(2026)});
    final error = await failure(() => users.queries.findUsers());
    expect(error.kind, GLDbErrorKind.decode);
    expect(() => GLStore.readOid('not a tag'), throwsA(isA<GLDbException>().having((e) => e.kind, 'kind', GLDbErrorKind.decode)));
  });

  test('a failure of the database is DATABASE with the driver error as cause', () async {
    final closed = Db('mongodb://127.0.0.1:1/x');
    final client = GraphLinkDataClient(GLMongoAdapter(closed));
    final error = await failure(() => client.queries.findUsers());
    expect(error.kind, GLDbErrorKind.database);
    expect(error.cause, isNotNull);
  });
}
