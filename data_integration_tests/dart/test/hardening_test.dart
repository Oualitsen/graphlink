import 'package:data_store_tests/clients/complex.dart' as complex;
import 'package:data_store_tests/clients/users.dart';
import 'package:mongo_dart/mongo_dart.dart' hide State;
import 'package:test/test.dart';

import 'mongo.dart';

const bobId = '65f100000000000000000001';

Map<String, dynamic> raw(Object? name) =>
    {'user_name': name, 'status': 'ACTIVE', 'tags': <String>[], 'createdAt': DateTime.utc(1970)};

UserInput user(String createdAt) => UserInput(name: 'zed', status: UserStatus.trial, tags: const [], createdAt: createdAt);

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

void main() {
  late Db db;
  late GraphLinkDataClient client;
  late DbCollection users;

  setUp(() async {
    db = await connect('graphlink_dart_hardening');
    await insert(db, 'users', seed()['users'] as List<dynamic>);
    client = GraphLinkDataClient(GLMongoAdapter(db));
    users = db.collection('users');
  });

  GLFindUsersOptions byName() => GLFindUsersOptions().sort(GlUserSortField.name, GlSortDirection.asc);
  Future<List<String?>> names([UserFilter? filter]) async =>
      [for (final u in await client.queries.findUsers(filter: filter, options: byName())) u.name];
  Future<int> count() => client.queries.countUsers();

  test('a limit of zero returns no row', () async {
    expect(await client.queries.findUsers(options: GLFindUsersOptions().limit(0)), isEmpty);
  });

  test('a negative limit or skip is refused before the database', () async {
    await refused(() => client.queries.findUsers(options: GLFindUsersOptions().limit(-1)));
    await refused(() => client.queries.findUsers(options: GLFindUsersOptions().skip(-1)));
  });

  test('pages sorted on equal values cover every document once', () async {
    await users.drop();
    for (var i = 0; i < 50; i++) {
      await users.insertOne(raw('u$i'));
    }
    final seen = <String>{};
    for (var page = 0; page < 10; page++) {
      final rows = await client.queries.findUsers(
          options: GLFindUsersOptions().sort(GlUserSortField.status, GlSortDirection.asc).skip(page * 5).limit(5));
      seen.addAll(rows.map((u) => u.name!));
    }
    expect(seen, hasLength(50));
  });

  test('sorts by several fields in call order', () async {
    await users.insertOne({...raw('bob'), 'age': 99.0});
    final found = await client.queries.findUsers(
        filter: const UserFilter(name: 'bob'),
        options: GLFindUsersOptions().sort(GlUserSortField.name, GlSortDirection.asc).sort(GlUserSortField.age, GlSortDirection.desc));
    expect(found.map((u) => u.age), [99.0, 25.0]);
  });

  test('an empty embedded filter is no condition', () async {
    expect(await names(const UserFilter(address: AddressFilter())), ['ann', 'bob', 'joe']);
    await refused(() => client.mutations.deleteUsers(filter: const UserFilter(address: AddressFilter())));
  });

  test('an empty operator filter is no condition', () async {
    expect(await names(const UserFilter(nameFilter: GlStringFilter())), ['ann', 'bob', 'joe']);
    await refused(() => client.mutations.deleteUsers(filter: const UserFilter(nameFilter: GlStringFilter())));
  });

  test('an empty string is a value, not a missing condition', () async {
    await users.insertOne(raw(''));
    expect(await names(const UserFilter(name: '')), ['']);
    expect((await client.mutations.deleteUsers(filter: const UserFilter(name: ''))).deleted, 1);
    expect(await count(), 3);
  });

  test('values that look like operators are compared', () async {
    await users.insertOne(raw(r'$gt'));
    await users.insertOne(raw('a.b'));
    expect(await names(const UserFilter(name: r'$gt')), [r'$gt']);
    expect(await names(const UserFilter(nameFilter: GlStringFilter(in_: ['a.b']))), ['a.b']);
    await client.mutations.banUsers(filter: const UserFilter(name: r'$gt'), patch: const UserPatch(name: r'$set'));
    expect(await names(const UserFilter(name: r'$set')), [r'$set']);
  });

  test('regex options without a regex are refused before the database', () async {
    await refused(() => names(const UserFilter(nameFilter: GlStringFilter(regexOptions: 'i'))));
  });

  test('reads an explicit null like a missing field', () async {
    await users.insertOne({...raw('nil'), 'age': null, 'address': null});
    final nil = (await client.queries.findUser(filter: const UserFilter(name: 'nil')))!;
    expect(nil.age, isNull);
    expect(nil.address, isNull);
  });

  test('isNull also finds an explicit null', () async {
    await users.insertOne({...raw('nil'), 'age': null});
    expect(await names(const UserFilter(ageFilter: GlFloatFilter(isNull: true))), contains('nil'));
  });

  test('ignores fields the schema does not declare', () async {
    await users.insertOne({...raw('old'), 'legacy': {'x': 1}, 'address': {'city': 'Nice', 'street': 'x'}});
    expect((await client.queries.findUser(filter: const UserFilter(name: 'old')))?.address?.city, 'Nice');
  });

  test('reads a float stored as an integer', () async {
    await users.insertOne({...raw('int'), 'age': 30});
    await users.insertOne({...raw('long'), 'age': 1 << 40});
    expect((await client.queries.findUser(filter: const UserFilter(name: 'int')))?.age, 30.0);
    expect((await client.queries.findUser(filter: const UserFilter(name: 'long')))?.age, (1 << 40).toDouble());
  });

  test('a value of the wrong type names the field', () async {
    await users.insertOne(raw(42));
    expect(() => client.queries.findUsers(), throwsA(predicate((e) => e.toString().contains('name'), 'an error naming the field')));
  });

  test('a missing required field names the field', () async {
    await users.insertOne({'user_name': 'broken', 'tags': <String>[], 'createdAt': DateTime.utc(1970)});
    expect('${await refused(() => client.queries.findUser(filter: const UserFilter(name: 'broken')))}', contains('status'));
  });

  test('an unknown enum value names the value', () async {
    await users.insertOne({...raw('enum'), 'status': 'DELETED'});
    expect('${await refused(() => client.queries.findUser(filter: const UserFilter(name: 'enum')))}', contains('DELETED'));
  });

  test('writes a date with an offset as the same instant', () async {
    final id = await client.mutations.createUser(document: user('2026-04-01T12:00:00+02:00'));
    expect((await client.queries.findUser(filter: UserFilter(id: id)))?.createdAt, '2026-04-01T10:00:00Z');
  });

  test('keeps the milliseconds of a date', () async {
    final id = await client.mutations.createUser(document: user('2026-04-01T10:00:00.123Z'));
    expect((await client.queries.findUser(filter: UserFilter(id: id)))?.createdAt, '2026-04-01T10:00:00.123Z');
  });

  test('a date below the millisecond is refused, not truncated', () async {
    await refused(() => client.mutations.createUser(document: user('2026-04-01T10:00:00.123456Z')));
  });

  test('a date without an offset is refused', () async {
    await refused(() => client.mutations.createUser(document: user('2026-04-01T10:00:00')));
    expect(await count(), 3);
  });

  test('a text that is no date is refused', () async {
    await refused(() => client.mutations.createUser(document: user('yesterday')));
    expect(await count(), 3);
  });

  test('reads a date before 1970', () async {
    await users.insertOne({...raw('old'), 'createdAt': DateTime.utc(1969, 7, 20, 20, 17)});
    expect((await client.queries.findUser(filter: const UserFilter(name: 'old')))?.createdAt, '1969-07-20T20:17:00Z');
  });

  test('a malformed id is refused', () async {
    await refused(() => client.queries.findUser(filter: const UserFilter(id: 'not-an-id')));
  });

  test('upserts with the id of the filter', () async {
    final id = ObjectId().oid;
    final result = await client.mutations.saveUser(
        filter: UserFilter(id: id),
        patch: const UserPatch(
            name: 'zed',
            status: UserStatus.trial,
            createdAtUpdate: GlDateTimeRequiredUpdate(setOnInsert: '2026-04-01T10:00:00Z'),
            tagsUpdate: GlStringListRequiredUpdate(setOnInsert: ['new'])));
    expect(result.upsertedId, id);
    expect((await client.queries.findUser(filter: UserFilter(id: id)))?.name, 'zed');
  });

  test('an upsert that inserts a document it cannot read back is refused', () async {
    await refused(() => client.mutations.saveUser(filter: const UserFilter(name: 'zed'), patch: const UserPatch(name: 'zed')));
    expect(await count(), 3);
  });

  test('a failed batch reports the ids it wrote', () async {
    final other = complex.GraphLinkDataClient(complex.GLMongoAdapter(db));
    const cup = complex.ProductInput(sku: 'cup', title: 'Cup', price: '1.00', stock: 1);
    const pen = complex.ProductInput(sku: 'pen', title: 'Pen', price: '1.00', stock: 1);
    try {
      await other.mutations.createProducts(documents: [pen, cup, cup]);
      fail('expected the duplicate to fail');
    } on complex.GLDbException catch (e) {
      expect(e.written, ['pen', 'cup']);
    }
    expect((await other.queries.findProducts()).map((p) => p.sku), unorderedEquals(['pen', 'cup']));
  });

  test('pop returns null when nothing matches', () async {
    expect(await client.mutations.popUser(filter: const UserFilter(name: 'nobody')), isNull);
    expect(await count(), 3);
  });

  test('renaming to the same value still returns the document', () async {
    final renamed = await client.mutations.renameUser(filter: const UserFilter(id: bobId), patch: const UserPatch(name: 'bob'));
    expect(renamed?.name, 'bob');
  });

  Future<void> seedNames() async {
    await users.drop();
    await users.insertMany([raw('bob'), raw('ann'), raw(null), {...raw('x')}..remove('user_name')]);
  }

  test('isNull combines with ne', () async {
    await seedNames();
    expect(await names(const UserFilter(nameFilter: GlStringFilter(ne: 'bob', isNull: false))), ['ann']);
  });

  test('isNull combines with eq', () async {
    await seedNames();
    expect(await names(const UserFilter(nameFilter: GlStringFilter(eq: 'bob', isNull: true))), isEmpty);
  });

  test('an update with isNull and ne leaves the excluded document', () async {
    await seedNames();
    await client.mutations.banUsers(
        filter: const UserFilter(nameFilter: GlStringFilter(ne: 'bob', isNull: false)), patch: const UserPatch(status: UserStatus.banned));
    expect(await names(const UserFilter(status: UserStatus.banned)), ['ann']);
  });
}
