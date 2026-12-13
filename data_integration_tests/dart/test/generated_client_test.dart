import 'package:data_store_tests/clients/users.dart';
import 'package:test/test.dart';

import 'mongo.dart';

const bob = '65f100000000000000000001';

Future<GraphLinkDataClient> usersClient(String name) async {
  final db = await connect(name);
  await insert(db, 'users', seed()['users'] as List<dynamic>);
  return GraphLinkDataClient(GLMongoAdapter(db));
}

Future<List<String?>> names(GraphLinkDataClient client, UserFilter filter) async => [
      for (final user in await client.queries
          .findUsers(filter: filter, options: GLFindUsersOptions().sort(GlUserSortField.name, GlSortDirection.asc)))
        user.name
    ];

void main() {
  late GraphLinkDataClient client;
  setUp(() async => client = await usersClient('graphlink_dart_client'));

  test('finds everything, decoded', () async {
    final users = await client.queries.findUsers();
    expect(users, hasLength(3));
    final found = users.firstWhere((user) => user.id == bob);
    expect(found.name, 'bob');
    expect(found.status, UserStatus.active);
    expect(found.address?.city, 'Paris');
    expect(found.createdAt, '2026-01-01T10:00:00Z');
  });

  test('filters by equality and id', () async {
    expect(await names(client, const UserFilter(name: 'ann')), ['ann']);
    expect(await names(client, const UserFilter(id: bob)), ['bob']);
    expect(await names(client, const UserFilter(idFilter: GlidFilter(ne: bob))), ['ann', 'joe']);
  });

  test('filters with operators', () async {
    expect(
        await names(
            client,
            const UserFilter(
                statusFilter: GlUserStatusFilter(in_: [UserStatus.active, UserStatus.trial]),
                ageFilter: GlFloatFilter(gte: 18, lt: 30))),
        ['bob']);
    expect(await names(client, const UserFilter(age: 25, ageFilter: GlFloatFilter(gt: 10))), ['bob']);
    expect(await names(client, const UserFilter(nameFilter: GlStringFilter(regex: '^an'))), ['ann']);
    expect(await names(client, const UserFilter(statusFilter: GlUserStatusFilter(in_: []))), isEmpty);
  });

  test('filters lists and embedded documents', () async {
    expect(await names(client, const UserFilter(tags: 'vip')), ['bob']);
    expect(await names(client, const UserFilter(tagsFilter: GlStringListFilter(size: 0))), ['ann']);
    expect(await names(client, const UserFilter(address: AddressFilter(city: 'Lyon'))), ['ann']);
  });

  test('combines filters', () async {
    const vip = UserFilter(tags: 'vip');
    const inLyon = UserFilter(address: AddressFilter(city: 'Lyon'));
    expect(await names(client, const UserFilter(or: [vip, inLyon])), ['ann', 'bob']);
    expect(await names(client, const UserFilter(not: UserFilter(or: [vip, inLyon]))), ['joe']);
    expect(await names(client, const UserFilter(and: [vip, inLyon])), isEmpty);
    expect(await names(client, const UserFilter(or: [])), isEmpty);
  });

  test('pages', () async {
    final page = await client.queries
        .findUsers(options: GLFindUsersOptions().sort(GlUserSortField.createdAt, GlSortDirection.desc).limit(1).skip(1));
    expect(page.map((user) => user.name), ['ann']);
  });

  test('finds one', () async {
    expect((await client.queries.findUser(filter: const UserFilter(name: 'bob')))?.name, 'bob');
    expect(await client.queries.findUser(filter: const UserFilter(name: 'nobody')), isNull);
    await expectLater(client.queries.findUser(filter: const UserFilter()),
        throwsA(isA<GLDbException>().having((e) => e.message, 'message', contains('more than one match'))));
    final youngest = GLFindUserOptions().sort(GlUserSortField.age, GlSortDirection.asc);
    expect((await client.queries.findUser(filter: const UserFilter(), options: youngest))?.name, 'joe');
  });

  test('counts and checks', () async {
    expect(await client.queries.countUsers(), 3);
    expect(await client.queries.countUsers(filter: const UserFilter(status: UserStatus.banned)), 1);
    expect(await client.queries.hasUser(filter: const UserFilter(name: 'bob')), isTrue);
  });

  test('fetches only the selection', () async {
    expect((await client.queries.userNames(filter: const UserFilter(id: bob))).single.name, 'bob');
  });
}
