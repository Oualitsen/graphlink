import 'package:data_store_tests/clients/complex.dart' as complex;
import 'package:data_store_tests/clients/native.dart' as nativeq;
import 'package:data_store_tests/clients/nativew.dart' as nativew;
import 'package:data_store_tests/clients/users.dart';
import 'package:mongo_dart/mongo_dart.dart' hide State;
import 'package:test/test.dart';

import 'mongo.dart';

/// Values a caller or another program can get wrong, on the users, complex and native-writes schemas.

const annId = '65f100000000000000000002';

UserInput user(String name, [String createdAt = '2026-04-01T10:00:00Z']) =>
    UserInput(name: name, status: UserStatus.trial, tags: const [], createdAt: createdAt);

Map<String, dynamic> rawUser(String name) =>
    {'user_name': name, 'status': 'ACTIVE', 'tags': <String>[], 'createdAt': DateTime.utc(1970)};

complex.CustomerInput customer(String name, [String born = '1990-05-06']) => complex.CustomerInput.fromJson({
      'fullName': name, 'ratio': 0.5, 'balance': '1.00', 'since': '2025-01-01T00:00:00Z', 'refs': [], 'amounts': [],
      'status': 'CLOSED', 'priorities': [], 'nicknames': [], 'profile': {'first': name, 'last': 'z', 'born': born},
      'addresses': [],
    });

/// Refused by the generated code, not by the server.
Future<Object> refused(Future<Object?> Function() call) async {
  try {
    await call();
  } on MongoDartError catch (e) {
    fail('refused by the server, not by the client: $e');
  } catch (e) {
    if (e is TestFailure) rethrow;
    if (e is FormatException && ['GLDbErrorKind.database', 'GLDbErrorKind.duplicateKey'].contains('${(e as dynamic).kind}')) {
      fail('refused by the server, not by the client: $e');
    }
    return e;
  }
  fail('expected a refusal');
}

Future<void> failsNaming(String field, Future<Object?> Function() call) async {
  Object? read;
  try {
    read = await call();
  } catch (e) {
    if (e is TestFailure) rethrow;
    expect('$e', contains(field));
    return;
  }
  fail('expected an error naming $field, read $read');
}

void main() {
  late Db db;
  late GraphLinkDataClient users;
  late complex.GraphLinkDataClient complexClient;
  late nativew.GraphLinkDataClient nativeClient;
  late nativeq.GraphLinkDataClient queryClient;

  setUp(() async {
    db = await connect('graphlink_dart_edge_cases');
    await insert(db, 'users', seed()['users'] as List<dynamic>);
    users = GraphLinkDataClient(GLMongoAdapter(db));
    complexClient = complex.GraphLinkDataClient(complex.GLMongoAdapter(db));
    nativeClient = nativew.GraphLinkDataClient(nativew.GLMongoAdapter(db));
    queryClient = nativeq.GraphLinkDataClient(nativeq.GLMongoAdapter(db));
  });

  Future<int> userCount() => db.collection('users').count();

  group('users', () {
    test('sorts by id descending across pages', () async {
      for (var i = 0; i < 20; i++) {
        await db.collection('users').insertOne(rawUser('same'));
      }
      final expected = [for (final d in await db.collection('users').find().toList()) (d['_id'] as ObjectId).oid]
        ..sort((a, b) => b.compareTo(a));
      final seen = <String>[];
      for (var page = 0; page < 5; page++) {
        final options = GLFindUsersOptions().sort(GlUserSortField.id, GlSortDirection.desc).skip(page * 5).limit(5);
        seen.addAll([for (final u in await users.queries.findUsers(options: options)) u.id]);
      }
      expect(seen, expected);
    });

    test('an empty batch creates nothing', () async {
      expect(await users.mutations.createUsers(documents: const []), isEmpty);
      expect(await userCount(), 3);
    });

    test('impossible calendar dates are refused', () async {
      for (final date in ['2026-02-30T10:00:00Z', '2026-04-31T10:00:00Z', '2026-13-01T10:00:00Z', '2026-04-01T24:00:00Z',
        '2026-04-01T10:60:00Z', '2026-04-01T10:00:00+0200']) {
        await refused(() => users.mutations.createUser(document: user('zed', date)));
      }
      expect(await userCount(), 3);
    });

    test('a bad date in a patch is refused before the database', () async {
      final before = await stored(db, 'users', {'_id': oid(annId)});
      for (final date in ['yesterday', '2026-02-30T10:00:00Z']) {
        await refused(() => users.mutations.banUsers(filter: const UserFilter(name: 'ann'), patch: UserPatch(createdAt: date)));
      }
      expect(await stored(db, 'users', {'_id': oid(annId)}), before);
    });

    test('a malformed id in a filter is refused', () async {
      await refused(() => users.queries.findUsers(filter: const UserFilter(id: 'bad')));
      await refused(() => users.queries.findUsers(filter: const UserFilter(idFilter: GlidFilter(in_: ['bad']))));
      await refused(() => users.mutations.deleteUsers(filter: const UserFilter(idFilter: GlidFilter(nin: ['bad']))));
      expect(await userCount(), 3);
    });

    test('a date stored as text names the field', () async {
      await db.collection('users').insertOne({...rawUser('texted'), 'createdAt': '2026-01-01T00:00:00Z'});
      await failsNaming('createdAt', () => users.queries.findUser(filter: const UserFilter(name: 'texted')));
    });

    test('a list stored as a value names the field', () async {
      await db.collection('users').insertOne({...rawUser('flat'), 'tags': 'vip'});
      await failsNaming('tags', () => users.queries.findUser(filter: const UserFilter(name: 'flat')));
    });

    test('an embedded document stored as a value names the field', () async {
      await db.collection('users').insertOne({...rawUser('flat'), 'address': 'Paris'});
      await failsNaming('address', () => users.queries.findUser(filter: const UserFilter(name: 'flat')));
    });

    test('an upsert counts only the equalities of its filter', () async {
      const patch = UserPatch(tags: [], createdAt: '2026-04-01T10:00:00Z');
      await users.mutations.saveUser(
          filter: const UserFilter(and: [UserFilter(name: 'new'), UserFilter(status: UserStatus.trial)]), patch: patch);
      expect((await users.queries.findUser(filter: const UserFilter(name: 'new')))?.status, UserStatus.trial);
      final error = await refused(() => users.mutations.saveUser(
          filter: const UserFilter(name: 'other', statusFilter: GlUserStatusFilter(in_: [UserStatus.trial])), patch: patch));
      expect('$error', contains('status'));
      expect(await db.collection('users').count(where.eq('user_name', 'other')), 0);
    });
  });

  group('complex: dates, references and decimals in filters and patches', () {
    test('bad values in a filter are refused', () async {
      await complexClient.mutations.createCustomer(document: customer('ann'));
      for (final filter in const [
        complex.CustomerFilter(since: 'yesterday'),
        complex.CustomerFilter(ownerRef: 'bad'),
        complex.CustomerFilter(balance: 'abc'),
        complex.CustomerFilter(sinceFilter: complex.GlDateTimeFilter(gt: '2026-02-30T00:00:00Z')),
      ]) {
        await refused(() => complexClient.queries.findCustomers(filter: filter));
      }
    });

    test('bad values in a patch are refused before the database', () async {
      final id = await complexClient.mutations.createCustomer(document: customer('ann'));
      final before = await stored(db, 'customers', {'_id': oid(id)});
      for (final patch in const [
        complex.CustomerPatch(since: 'yesterday'),
        complex.CustomerPatch(balance: 'abc'),
        complex.CustomerPatch(balance: '1.2.3'),
        complex.CustomerPatch(ownerRef: 'bad'),
        complex.CustomerPatch(profile: complex.ProfilePatch(born: '1990-02-30')),
      ]) {
        await refused(() => complexClient.mutations.updateCustomers(filter: complex.CustomerFilter(id: id), patch: patch));
      }
      expect(await stored(db, 'customers', {'_id': oid(id)}), before);
    });

    test('bad birthdays are refused', () async {
      for (final born in ['1990-02-30', '1990-13-01', '06/05/1990', '1990-05-06T00:00:00Z']) {
        await refused(() => complexClient.mutations.createCustomer(document: customer('zed', born)));
      }
      expect(await db.collection('customers').count(), 0);
    });

    test('a long beyond the double precision reads exactly', () async {
      await insert(db, 'counters', [
        {'_id': 1, 'hits': {'\$numberLong': '9007199254740993'}}
      ]);
      final counter = await complexClient.queries.findCounter(filter: const complex.CounterFilter(id: 1));
      expect(counter?.hits, 9007199254740993);
    });

    test('a Long is stored as a 64-bit integer', () async {
      await complexClient.mutations.createCounter(document: const complex.CounterInput(id: 2, hits: 9000000000));
      expect(await db.collection('counters').count({'_id': 2, 'hits': {'\$type': 'long'}}), 1);
    });

    test('a small Long is stored as a 64-bit integer', () async {
      await complexClient.mutations.createCounter(document: const complex.CounterInput(id: 3, hits: 5));
      await complexClient.mutations.saveCounter(filter: const complex.CounterFilter(id: 4), patch: const complex.CounterPatch(hits: 7));
      expect(await db.collection('counters').count({'_id': 3, 'hits': {'\$type': 'long'}}), 1);
      expect(await db.collection('counters').count({'_id': 4, 'hits': {'\$type': 'long'}}), 1);
    });

    test('a scalar with an Int JSON type is stored as a 64-bit integer', () async {
      await complexClient.mutations.createTally(document: const complex.TallyInput(id: 1, n: 5));
      expect(await db.collection('tallies').count({'_id': 1, 'n': {'\$type': 'long'}}), 1);
    });

    test('a Long written in a native command is stored as a 64-bit integer', () async {
      await complexClient.mutations.createCounter(document: const complex.CounterInput(id: 3, hits: 1));
      await complexClient.mutations.setCounterHits(id: 3);
      expect(await db.collection('counters').count({'_id': 3, 'hits': {'\$type': 'long', '\$eq': 5}}), 1);
    });

    test('a Long literal in a native command is stored as a 64-bit integer', () async {
      await complexClient.mutations.createCounter(document: const complex.CounterInput(id: 3, hits: 1));
      await complexClient.mutations.createCounter(document: const complex.CounterInput(id: 4, hits: 1));
      await insert(db, 'counters', [
        {'_id': 5}
      ]);
      await complexClient.mutations.setCounterHitsLiteral(id: 3);
      await complexClient.mutations.setCounterHitsTo(id: 4, hits: 6);
      await complexClient.mutations.incCounterHitsLiteral(id: 5);
      await complexClient.mutations.upsertCounterHitsLiteral(id: 6);
      for (final entry in {3: 5, 4: 6, 5: 2, 6: 7}.entries) {
        expect(await db.collection('counters').count({'_id': entry.key, 'hits': {'\$type': 'long', '\$eq': entry.value}}), 1,
            reason: 'counter ${entry.key}');
      }
    });

    test('a whole-number Float is stored as a double', () async {
      await complexClient.mutations.createCustomer(
          document: complex.CustomerInput.fromJson({...customer('ann').toJson(), 'ratio': 2}));
      expect(await db.collection('customers').count({'ratio': {'\$type': 'double'}}), 1);
    });

    test('an Int is stored as a 32-bit integer', () async {
      await complexClient.mutations.createCounter(document: const complex.CounterInput(id: 7, hits: 1));
      expect(await db.collection('counters').count({'_id': {'\$type': 'int'}}), 1);
    });

    test('an Int beyond 32 bits is refused', () {
      for (final value in [3000000000, -2147483649]) {
        expect(() => complex.GLStore.whole(value),
            throwsA(isA<complex.GLDbException>().having((e) => e.kind, 'kind', complex.GLDbErrorKind.invalidArgument)));
      }
    });

    test('a Long written from an Int argument is stored as a 64-bit integer', () async {
      await complexClient.mutations.createCounter(document: const complex.CounterInput(id: 3, hits: 1));
      await complexClient.mutations.addCounterHits(id: 3, n: 4);
      expect(await db.collection('counters').count({'_id': 3, 'hits': {'\$type': 'long', '\$eq': 5}}), 1);
    });

    test('an upserted Long from the filter is stored as a 64-bit integer', () async {
      await complexClient.mutations.upsertCounterByHits(id: 8);
      expect(await db.collection('counters').count({'_id': 8, 'hits': {'\$type': 'long', '\$eq': 5}}), 1);
    });

    test('an int beyond 32 bits in the store is DECODE', () async {
      await insert(db, 'Product', [
        {'_id': 'p', 'title': 't', 'price': {'\$numberDecimal': '1.00'}, 'stock': {'\$numberLong': '3000000000'}}
      ]);
      await expectLater(
          complexClient.queries.findProduct(filter: const complex.ProductFilter(sku: 'p')),
          throwsA(isA<complex.GLDbException>()
              .having((e) => e.kind, 'kind', complex.GLDbErrorKind.decode)
              .having((e) => e.message, 'message', contains('stock'))));
    });

    test('a decimal stored as a double reads as its text', () async {
      await insert(db, 'Product', [
        {'_id': 'p', 'title': 't', 'price': 1.5, 'stock': 1}
      ]);
      final product = await complexClient.queries.findProduct(filter: const complex.ProductFilter(sku: 'p'));
      expect(num.parse(product!.price), 1.5);
    });
  });

  group('native writes', () {
    test('a string argument of a pipeline update is a literal', () async {
      final job = ObjectId();
      await db.collection('jobs').insertOne({'_id': job, 'status': 'PENDING', 'rank': 1});
      for (final worker in [r'$status', r'$$ROOT', r'$$NOW']) {
        await nativeClient.mutations.assignWorker(id: job.oid, worker: worker);
        final value = (await stored(db, 'jobs', {'_id': job}))['worker'];
        expect(value, worker, reason: '"$worker" was evaluated by the pipeline and stored $value');
      }
    });
  });

  group('native queries', () {
    Future<void> orders() => insert(db, 'orders', [
          {'_id': ObjectId(), 'customerId': 'c1', 'status': 'PAID', 'amount': 7.5},
          {'_id': ObjectId(), 'customerId': 'c2', 'status': 'NEW', 'amount': 15.0},
        ]);

    test('a string argument of any aggregation stage is a literal', () async {
      await orders();
      final evaluated = <String>[];
      Future<void> check(String stage, Future<Object?> Function() read, Object expected) async {
        Object? got;
        try {
          got = await read();
        } catch (e) {
          got = 'error $e';
        }
        if ('$got' != '$expected') evaluated.add('$stage $got');
      }

      for (final s in [r'$status', r'$$ROOT']) {
        await check('\$facet $s', () async => [for (final r in await queryClient.queries.echoFacet(s: s)) for (final e in r.a) e.x], [s, s]);
        await check('\$lookup let $s', () async => [for (final r in await queryClient.queries.echoLookup(s: s)) for (final e in r.o) e.x],
            [s, s, s, s]);
        await check('\$setWindowFields $s', () async => [for (final e in await queryClient.queries.echoWindow(s: s)) e.x], [s, s]);
        await check('\$unionWith $s', () async => [for (final e in await queryClient.queries.echoUnion(s: s)) e.x], [s, s]);
        await check('\$sortByCount $s', () async => [for (final c in await queryClient.queries.countBy(s: s)) '${c.key}=${c.count}'],
            ['$s=2']);
      }
      expect(evaluated, isEmpty, reason: 'arguments read as field paths');
    });

    test('a list argument is the boundaries of a bucket stage', () async {
      await orders();
      final buckets = await queryClient.queries.amountBuckets(bounds: [0.0, 10.0, 20.0]);
      expect([for (final b in buckets) '${b.low}=${b.count}'], ['0.0=1', '10.0=1']);
    });
  });

  group('numbers', () {
    Map<String, dynamic> json(String name) => {
          'fullName': name, 'ratio': 0.5, 'balance': '1.00', 'since': '2025-01-01T00:00:00Z', 'refs': [], 'amounts': [],
          'status': 'CLOSED', 'priorities': [], 'nicknames': [], 'profile': {'first': name, 'last': 'z'}, 'addresses': [],
        };

    test('an Int with a fraction is refused before the database', () async {
      await refused(() async => complexClient.mutations.createCustomer(document: complex.CustomerInput.fromJson({...json('ann'), 'score': 1.5})));
      await refused(() async => complexClient.mutations.createCustomer(document: complex.CustomerInput.fromJson({
            ...json('ann'),
            'matrix': [
              [1, 2.5]
            ]
          })));
      expect(await db.collection('customers').count(), 0);
      final id = await complexClient.mutations.createCustomer(document: customer('ann'));
      final before = await stored(db, 'customers', {'_id': ObjectId.fromHexString(id)});
      // An int cannot hold 2.5: the compiler refuses it, and so does a dynamic call.
      await refused(() async => complexClient.mutations.updateCustomers(
          filter: complex.CustomerFilter(id: id), patch: (complex.CustomerPatch.new as dynamic)(score: 2.5) as complex.CustomerPatch));
      expect(await stored(db, 'customers', {'_id': ObjectId.fromHexString(id)}), before);
    });

    test('NaN and infinities are refused before the database', () async {
      const bad = [double.nan, double.infinity, double.negativeInfinity];
      for (final ratio in bad) {
        await refused(() async => complexClient.mutations.createCustomer(document: complex.CustomerInput.fromJson({...json('ann'), 'ratio': ratio})));
      }
      expect(await db.collection('customers').count(), 0);
      final id = await complexClient.mutations.createCustomer(document: customer('ann'));
      final before = await stored(db, 'customers', {'_id': ObjectId.fromHexString(id)});
      for (final ratio in bad) {
        await refused(() async =>
            complexClient.mutations.updateCustomers(filter: complex.CustomerFilter(id: id), patch: complex.CustomerPatch(ratio: ratio)));
      }
      expect(await stored(db, 'customers', {'_id': ObjectId.fromHexString(id)}), before);
    });
  });
}
