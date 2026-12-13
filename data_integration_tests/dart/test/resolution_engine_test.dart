import 'package:data_store_tests/clients/engine.dart';
import 'package:mongo_dart/mongo_dart.dart';
import 'package:test/test.dart';

import 'mongo.dart';

class Recording implements GLDbAdapter {
  final GLDbAdapter adapter;
  final commands = <Object?>[];

  Recording(this.adapter);

  @override
  Future<Map<String, dynamic>> execute(Map<String, dynamic> command) {
    commands.add(command['find'] ?? command['findOneAndUpdate']);
    return adapter.execute(command);
  }
}

class Resolvers implements OrderResolvers, ItemResolvers, EmployeeResolvers {
  final calls = <String>[];
  bool throughClient = false;

  @override
  Future<Map<String, List<ItemRow>>> items(GLDbContext context, List<String> keys) async {
    calls.add('items ${keys.length}');
    final filter = ItemFilter(orderIdFilter: GlidFilter(in_: keys));
    if (throughClient) await context.client.queries.findItems(filter: filter);
    final found = <String, List<ItemRow>>{};
    for (final row in await context.rows.findItems(filter: filter)) {
      found.putIfAbsent(row.orderId, () => []).add(row);
    }
    return found;
  }

  @override
  Future<Map<String, OrderRow?>> order(GLDbContext context, List<String> keys) async {
    final filter = OrderFilter(idFilter: GlidFilter(in_: keys));
    if (throughClient) await context.client.queries.findOrders(filter: filter);
    return {for (final row in await context.rows.findOrders(filter: filter)) row.id: row};
  }

  /// Reads through the client on purpose: the recursion ends with the hierarchy.
  @override
  Future<Map<String, List<EmployeeRow>>> reports(GLDbContext context, List<String> keys) async {
    final found = <String, List<EmployeeRow>>{};
    for (final e in await context.client.queries.findEmployees(filter: EmployeeFilter(managerIdFilter: GlidFilter(in_: keys)))) {
      found.putIfAbsent(e.managerId!, () => []).add(EmployeeRow(id: e.id, name: e.name, managerId: e.managerId));
    }
    return found;
  }
}

void main() {
  late Db db;
  late Recording recording;
  late Resolvers resolvers;
  late GraphLinkDataClient client;
  late String ann;

  Future<String> insert(String collection, Map<String, dynamic> document) async {
    final id = ObjectId();
    await db.collection(collection).insertOne({'_id': id, ...document});
    return id.oid;
  }

  setUp(() async {
    db = await connect('graphlink_dart_engine');
    recording = Recording(GLMongoAdapter(db));
    resolvers = Resolvers();
    client = GraphLinkDataClient(recording, orderResolvers: resolvers, itemResolvers: resolvers, employeeResolvers: resolvers);
    ann = await insert('users', {'user_name': 'ann'});
    await insert('users', {'user_name': 'bob'});
    for (final entry in {10: 'apple', 20: 'pear'}.entries) {
      final order = await insert('orders', {'user_id': ann, 'total': entry.key});
      await insert('items', {'orderId': order, 'sku': entry.value});
    }
    await insert('profiles', {'userId': ann, 'bio': 'hi'});
  });

  test('runs one read per field and level', () async {
    final users = await client.queries.userOrders();
    expect(recording.commands, ['users', 'orders', 'items']);
    expect(resolvers.calls, ['items 2']);
    expect(users[0].orders![0].items![0].sku, 'apple');
    expect(users[1].orders, isEmpty);
  });

  test('goes as deep as the operation selects', () async {
    final first = (await client.queries.userDeep()).first;
    expect(recording.commands, ['users', 'orders', 'users', 'orders']);
    expect(first.orders![0].user!.orders, hasLength(2));
  });

  test('does not resolve what is not selected', () async {
    expect(await client.queries.orderTotals(), hasLength(2));
    expect(recording.commands, ['orders']);
  });

  test('sends no read for no documents', () async {
    expect(await client.queries.findUsers(filter: const UserFilter(name: 'nobody')), isEmpty);
    expect(recording.commands, ['users']);
  });

  test('fails on a second value for a single field', () async {
    final users = await client.queries.userProfiles();
    expect(users[0].profile?.bio, 'hi');
    expect(users[1].profile, isNull);
    await insert('profiles', {'userId': ann, 'bio': 'again'});
    await expectLater(
        client.queries.userProfiles(),
        throwsA(isA<GLResolveException>()
            .having((e) => e.message, 'message', contains('User.profile has more than one value for $ann'))));
  });

  test('resolves the document of a write', () async {
    final renamed = await client.mutations.renameUser(filter: UserFilter(id: ann), patch: const UserPatch(name: 'anna'));
    expect(renamed!.orders, hasLength(2));
  });

  test('reads rows without resolving', () async {
    expect(await client.rows.findOrders(), hasLength(2));
    expect(recording.commands, ['orders']);
    expect(resolvers.calls, isEmpty);
  });

  test('fails on a resolver that loops through the client', () async {
    expect((await client.queries.findOrders()).first.user?.name, 'ann');
    resolvers.throughClient = true;
    await expectLater(
        client.queries.findItems(),
        throwsA(isA<GLResolveException>().having((e) => e.message, 'message',
            allOf(contains('resolves back into itself'), contains('Read with context.rows')))));
  });

  test('lets a recursion that ends go through', () async {
    final boss = await insert('employees', {'name': 'boss'});
    final lead = await insert('employees', {'name': 'lead', 'managerId': boss});
    await insert('employees', {'name': 'dev', 'managerId': lead});
    final found = await client.queries.findEmployees(filter: const EmployeeFilter(name: 'boss'));
    expect(found.first.reports!.first.name, 'lead');
  });

  test('a stored key of the wrong type is DECODE', () async {
    for (final stored in <Object>[ObjectId.fromHexString(ann), 5, {'a': 1}, [1]]) {
      await db.collection('orders').deleteMany({});
      await db.collection('orders').insertOne({'user_id': stored, 'total': 1});
      await expectLater(
          client.queries.orderUsers(),
          throwsA(isA<GLDbException>()
              .having((e) => e.kind, 'kind', GLDbErrorKind.decode)
              .having((e) => e.message, 'message', contains('userId'))));
    }
  });
}
