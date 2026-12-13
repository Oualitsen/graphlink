import 'dart:mirrors' as mirrors;

import 'package:data_store_tests/clients/users.dart';
import 'package:mongo_dart/mongo_dart.dart' hide Type;
import 'package:test/test.dart';

import 'generated_client_test.dart' show bob;
import 'mongo.dart';

const date = '2026-04-01T10:00:00Z';

UserFilter named(String name) => UserFilter(name: name);

UserInput userInput(String name) => UserInput(name: name, status: UserStatus.trial, tags: const ['a'], createdAt: date);

Matcher failsWith(String message) => throwsA(isA<GLDbException>().having((e) => e.message, 'message', contains(message)));

void main() {
  late Db db;
  late GraphLinkDataClient client;

  setUp(() async {
    db = await connect('graphlink_dart_writes');
    await insert(db, 'users', seed()['users'] as List<dynamic>);
    client = GraphLinkDataClient(GLMongoAdapter(db));
  });

  Future<User?> find(UserFilter filter) => client.queries.findUser(filter: filter);
  Future<int> count([UserFilter? filter]) => client.queries.countUsers(filter: filter);

  test('creates one', () async {
    final id = await client.mutations.createUser(
        document: const UserInput(
            name: 'zed', status: UserStatus.active, tags: [], address: AddressInput(city: 'Nice'), createdAt: date));
    expect((await find(UserFilter(id: id)))?.name, 'zed');
    final document = await stored(db, 'users', {'user_name': 'zed'});
    expect(document['_id'], isA<ObjectId>());
    expect(document['createdAt'], isA<DateTime>());
    expect(document.containsKey('age'), isFalse);
    expect((document['address'] as Map).containsKey('zip'), isFalse);
  });

  test('creates many', () async {
    final ids = await client.mutations.createUsers(documents: [userInput('x'), userInput('y')]);
    expect((await find(UserFilter(id: ids[1])))?.name, 'y');
    expect(await client.mutations.createUsers(documents: []), isEmpty);
    expect(await count(), 5);
  });

  test('updates many', () async {
    final result = await client.mutations.banUsers(
        filter: const UserFilter(ageFilter: GlFloatFilter(gte: 18)),
        patch: const UserPatch(
          status: UserStatus.banned,
          ageUpdate: GlFloatUpdate(inc: 1),
          tagsUpdate: GlStringListRequiredUpdate(pushAll: ['x', 'y']),
          createdAtUpdate: GlDateTimeRequiredUpdate(max: '2027-01-01T00:00:00Z'),
          address: AddressPatch(zip: '1000'),
        ));
    expect([result.matched, result.modified], [2, 2]);
    final found = (await find(named('bob')))!;
    expect(found.age, 26);
    expect(found.status, UserStatus.banned);
    expect(found.tags, ['vip', 'x', 'y']);
    expect(found.address?.city, 'Paris');
    expect(found.address?.zip, '1000');
    expect(found.createdAt, '2027-01-01T00:00:00Z');
  });

  test('removes from lists and unsets', () async {
    await client.mutations.banUsers(
        filter: named('bob'),
        patch: const UserPatch(
            nameUpdate: GlStringUpdate(unset: true), tagsUpdate: GlStringListRequiredUpdate(pop: GlPopFrom.last)));
    final found = (await find(const UserFilter(id: bob)))!;
    expect(found.name, isNull);
    expect(found.tags, isEmpty);
  });

  test('upserts', () async {
    const patch = UserPatch(
        status: UserStatus.trial,
        createdAtUpdate: GlDateTimeRequiredUpdate(setOnInsert: date),
        tagsUpdate: GlStringListRequiredUpdate(setOnInsert: ['new']));
    final inserted = await client.mutations.saveUser(filter: named('zed'), patch: patch);
    expect(inserted.matched, 0);
    expect((await find(UserFilter(id: inserted.upsertedId)))?.name, 'zed');
    final matched = await client.mutations.saveUser(filter: named('zed'), patch: patch);
    expect(matched.matched, 1);
    expect(matched.upsertedId, isNull);
  });

  test('refuses unknown members instead of dropping their condition', () async {
    Set<String> members(Type type) => mirrors.reflectClass(type)
        .declarations
        .values
        .whereType<mirrors.VariableMirror>()
        .where((v) => !v.isStatic)
        .map((v) => mirrors.MirrorSystem.getName(v.simpleName))
        .toSet();
    final declared = members(User);
    final filter = members(UserFilter);
    final patch = members(UserPatch);
    for (final member in filter) {
      expect(['and', 'or', 'not'].contains(member) || declared.contains(member) || declared.contains(member.replaceAll(RegExp(r'Filter$'), '')), isTrue, reason: member);
    }
    for (final member in patch) {
      expect(declared.contains(member) || declared.contains(member.replaceAll(RegExp(r'Update$'), '')), isTrue, reason: member);
    }
    for (final typo in ['gtt', 'nmae', 'agee']) {
      expect(filter.contains(typo) || patch.contains(typo), isFalse, reason: typo);
    }
    expect(patch.contains('ageFilter'), isFalse);
    expect(await count(), 3);
  });

  test('deletes', () async {
    expect((await client.mutations.deleteUsers(filter: named('joe'))).deleted, 1);
    expect(await count(), 2);
  });

  test('updates and returns one', () async {
    expect(
        (await client.mutations.renameUser(filter: const UserFilter(id: bob), patch: const UserPatch(name: 'robert')))?.name,
        'robert');
    expect(await client.mutations.renameUser(filter: named('nobody'), patch: const UserPatch(name: 'x')), isNull);
  });

  test('pops one in sort order', () async {
    final options = GLPopUserOptions().sort(GlUserSortField.age, GlSortDirection.desc);
    final popped = await client.mutations.popUser(filter: const UserFilter(ageFilter: GlFloatFilter(gt: 0)), options: options);
    expect(popped?.name, 'ann');
    expect(await count(), 2);
  });

  test('refuses to write without a filter', () async {
    for (final filter in [
      const UserFilter(),
      const UserFilter(and: []),
      const UserFilter(and: [UserFilter()]),
      UserFilter(or: [named('bob'), const UserFilter()]),
    ]) {
      await expectLater(client.mutations.deleteUsers(filter: filter), failsWith('matches every document'), reason: '$filter');
    }
    expect(await count(), 3);
  });

  test('refuses to write with a filter that matches every document', () async {
    const excludingNone = UserFilter(nameFilter: GlStringFilter(nin: []));
    const nothing = UserFilter(nameFilter: GlStringFilter(in_: []));
    for (final filter in [
      excludingNone,
      const UserFilter(and: [excludingNone]),
      UserFilter(or: [named('bob'), excludingNone]),
      const UserFilter(not: nothing),
      const UserFilter(not: UserFilter(or: [])),
    ]) {
      await expectLater(client.mutations.deleteUsers(filter: filter), failsWith('matches every document'), reason: '$filter');
    }
    expect(await count(), 3);
    expect(await count(excludingNone), 3);
  });

  test('writes when another condition narrows the filter', () async {
    expect(
        (await client.mutations
                .deleteUsers(filter: UserFilter(not: named('bob'), nameFilter: const GlStringFilter(in_: []))))
            .deleted,
        0);
    expect((await client.mutations.deleteUsers(filter: const UserFilter(not: UserFilter()))).deleted, 0);
    expect(
        (await client.mutations.deleteUsers(filter: const UserFilter(name: 'bob', nameFilter: GlStringFilter(nin: []))))
            .deleted,
        1);
    expect(await count(), 2);
  });

  test('refuses a patch that cannot be applied', () async {
    await expectLater(client.mutations.banUsers(filter: named('bob'), patch: const UserPatch()), failsWith('changes nothing'));
    await expectLater(
        client.mutations.banUsers(filter: named('bob'), patch: const UserPatch(age: 1, ageUpdate: GlFloatUpdate(inc: 1))),
        failsWith('twice'));
    await expectLater(
        client.mutations.banUsers(filter: named('bob'), patch: const UserPatch(ageUpdate: GlFloatUpdate(setOnInsert: 1))),
        failsWith('only applies to an upsert'));
    expect((await find(named('bob')))?.age, 25);
  });
}
