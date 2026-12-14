import 'package:data_store_tests/clients/complex.dart' as complex;
import 'package:data_store_tests/clients/native.dart' as nativeq;
import 'package:data_store_tests/clients/nativew.dart' as nativew;
import 'package:data_store_tests/clients/users.dart';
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
  late nativew.GraphLinkDataClient natives;

  setUp(() async {
    db = await connect('graphlink_dart_errors');
    users = GraphLinkDataClient(GLMongoAdapter(db));
    counters = complex.GraphLinkDataClient(complex.GLMongoAdapter(db));
    natives = nativew.GraphLinkDataClient(nativew.GLMongoAdapter(db));
  });

  test('a duplicate key is DUPLICATE_KEY with the driver error as cause', () async {
    await counters.mutations.createCounter(document: const complex.CounterInput(id: 1, hits: 1));
    final error = await failure(() => counters.mutations.createCounter(document: const complex.CounterInput(id: 1, hits: 2)));
    expect(error.kind, complex.GLDbErrorKind.duplicateKey);
    expect(error.cause, isNotNull);
  });

  test('a refused argument is INVALID_ARGUMENT', () async {
    final emptied = await failure(() => users.mutations.banUsers(filter: const UserFilter(), patch: const UserPatch(name: 'x')));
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

  test('every refusal is a GLDbException', () async {
    final emptyFilter = await failure(() => natives.mutations.purgeBefore());
    expect(emptyFilter.kind, nativew.GLDbErrorKind.invalidArgument);

    final id = await counters.mutations.createOrder(
        document: complex.OrderInput(
            customerId: '65f100000000000000000001',
            createdAt: '2026-01-01T10:00:00Z',
            state: complex.OrderState.draft,
            lines: const [complex.LineInput(sku: 'A1', qty: 1, price: '10.00')]));
    final emptyPatch = await failure(() => counters.mutations.updateOrders(
        filter: complex.OrderFilter(id: id),
        patch: const complex.OrderPatch(
            linesUpdate: complex.GlLineInputListRequiredUpdate(
                update: complex.GlLineEdit(filter: complex.LineFilter(sku: 'A1'), patch: complex.LinePatch())))));
    expect(emptyPatch.kind, complex.GLDbErrorKind.invalidArgument);

    await db.collection('users').insertMany([<String, dynamic>{}, <String, dynamic>{}]);
    final twoResults = await failure(() => users.queries.findUser(filter: const UserFilter()));
    expect(twoResults.kind, GLDbErrorKind.decode);
  });

  test('a Long beyond 64 bits is refused', () {
    for (final value in ['9223372036854775808', '-9223372036854775809']) {
      expect(() => GLStore.wide(value), throwsA(isA<GLDbException>().having((e) => e.kind, 'kind', GLDbErrorKind.invalidArgument)));
    }
  });

  test('a failed native write is DATABASE', () async {
    await db.collection('counters').insertOne({'_id': 1, 'hits': 'many'});
    final error = await failure(() => counters.mutations.incCounterHitsLiteral(id: 1));
    expect(error.kind, complex.GLDbErrorKind.database);
    expect(error.cause, isNotNull);
  });

  test('a decimal beyond 34 digits is refused', () {
    for (final value in ['1.0000000000000000000000000000000000001', '12345678901234567890123456789012345', '1e7000', '1e-7000']) {
      expect(() => GLStore.decimal(value), throwsA(isA<GLDbException>().having((e) => e.kind, 'kind', GLDbErrorKind.invalidArgument)));
    }
    expect(GLStore.decimal('1.000000000000000000000000000000000'), isNotNull);
  });

  test('a date with a lowercase t or z is refused', () {
    for (final value in ['2026-01-01t10:00:00Z', '2026-01-01T10:00:00z']) {
      expect(
          () => GLStore.date(value),
          throwsA(isA<GLDbException>()
              .having((e) => e.kind, 'kind', GLDbErrorKind.invalidArgument)
              .having((e) => e.message, 'message', contains('T and Z'))));
    }
  });

  test('a malformed tag sent to the adapter is an invalid argument', () async {
    final error = await failure(() => GLMongoAdapter(db).execute({'find': 'x', 'filter': {'at': {r'$glDate': {'x': 1}}}}));
    expect(error.kind, GLDbErrorKind.invalidArgument);
  });

  Future<void> seedTaken() async {
    final collection = db.collection('users');
    await collection.createIndex(keys: {'user_name': 1}, unique: true);
    final base = {'status': 'ACTIVE', 'tags': <String>[], 'createdAt': DateTime.utc(1970)};
    await collection.insertMany([
      {...base, 'user_name': 'ann'},
      {...base, 'user_name': 'bob', 'age': 'old'}
    ]);
  }

  test('a duplicate key on an update is DUPLICATE_KEY', () async {
    await seedTaken();
    final error = await failure(() => users.mutations.banUsers(filter: const UserFilter(name: 'ann'), patch: const UserPatch(name: 'bob')));
    expect(error.kind, GLDbErrorKind.duplicateKey);
  });

  test('a duplicate key on findOneAndUpdate is DUPLICATE_KEY', () async {
    await seedTaken();
    final error = await failure(() => users.mutations.renameUser(filter: const UserFilter(name: 'ann'), patch: const UserPatch(name: 'bob')));
    expect(error.kind, GLDbErrorKind.duplicateKey);
  });

  test('a refused findOneAndUpdate throws', () async {
    await seedTaken();
    final error = await failure(() => users.mutations
        .renameUser(filter: const UserFilter(name: 'bob'), patch: const UserPatch(ageUpdate: GlFloatUpdate(inc: 1))));
    expect(error.kind, GLDbErrorKind.database);
  });

  test('a refused count is DATABASE', () async {
    final error = await failure(() => users.queries.countUsers(filter: const UserFilter(nameFilter: GlStringFilter(regex: '('))));
    expect(error.kind, GLDbErrorKind.database);
  });

  test('a refused native distinct is DATABASE', () async {
    final client = nativeq.GraphLinkDataClient(nativeq.GLMongoAdapter(db));
    final error = await failure(() => client.queries.customersLike(re: '('));
    expect(error.kind, nativeq.GLDbErrorKind.database);
  });

  test('a refused find is DATABASE', () async {
    final error = await failure(() => users.queries.findUsers(filter: const UserFilter(nameFilter: GlStringFilter(regex: '('))));
    expect(error.kind, GLDbErrorKind.database);
  });
}
