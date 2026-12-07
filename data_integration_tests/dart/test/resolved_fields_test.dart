import 'package:data_store_tests/clients/resolved.dart';
import 'package:mongo_dart/mongo_dart.dart';
import 'package:test/test.dart';

import 'mongo.dart';

/// Reads the orders through the client the context carries, and records every call.
class Resolvers implements UserResolvers, OrderResolvers {
  final calls = <String>[];
  late String ann;
  bool withoutStats = false;

  @override
  Future<Map<String, List<Order_TotalUserUserId>?>> orders_TotalUserUserId(GLDbContext context, List<String> keys) async {
    calls.add('orders ${keys.length} ${context.selection.storePaths()}');
    final found = <String, List<Order_TotalUserUserId>?>{};
    for (final key in keys) {
      final orders = await context.client.queries.plainOrders(filter: OrderFilter(userId: key));
      if (orders.isEmpty) continue;
      found[key] = [
        for (final order in orders)
          Order_TotalUserUserId(userId: key, total: order.total, user: User_Name(name: 'owner of ${order.total}'))
      ];
    }
    return found;
  }

  @override
  Future<Stats_Visits?> stats_Visits(GLDbContext context, UserStatsKey key) async {
    calls.add('stats ${key.region.toJson()} ${context.selection.paths()}');
    if (withoutStats) return null;
    return Stats_Visits(visits: key.id == ann ? 3 : 0);
  }

  @override
  Future<Map<String, String?>> password(GLDbContext context, List<String> keys) async {
    calls.add('password ${keys.length}');
    return {ann: 'secret'};
  }

  @override
  Future<Map<String, Mood?>> mood(GLDbContext context, List<String> keys) async {
    calls.add('mood $keys');
    return {'a': Mood.good};
  }

  @override
  Future<Map<Region, int?>> rank(GLDbContext context, List<Region> keys) async {
    calls.add('rank ${keys.map((r) => r.toJson()).toList()}');
    return {for (final region in keys) region: region == Region.north ? 1 : 2};
  }

  @override
  Future<Map<String, List<Order>?>> orders(GLDbContext context, List<String> keys) async {
    calls.add('all orders');
    return {};
  }

  @override
  Future<Stats?> stats(GLDbContext context, UserStatsKey key) async {
    calls.add('all stats');
    return const Stats(visits: 1);
  }

  @override
  Future<Map<String, User?>> user(GLDbContext context, List<String> keys) async {
    calls.add('user ${keys.length}');
    return {};
  }
}

void main() {
  late Db db;
  late GraphLinkDataClient client;
  late Resolvers resolvers;
  late String ann, bob, joe;

  setUp(() async {
    db = await connect('graphlink_dart_resolved');
    resolvers = Resolvers();
    client = GraphLinkDataClient(GLMongoAdapter(db), userResolvers: resolvers, orderResolvers: resolvers);
    Future<String> create(String name, Region region, String? nickname) =>
        client.mutations.createUser(document: UserInput(name: name, region: region, nickname: nickname));
    ann = await create('ann', Region.north, 'a');
    bob = await create('bob', Region.north, null);
    joe = await create('joe', Region.south, 'a');
    resolvers.ann = ann;
    for (final order in [
      [ann, 10],
      [ann, 20],
      [joe, 5]
    ]) {
      await db.collection('orders').insertOne({'userId': order[0], 'amount': order[1], 'createdAt': DateTime.now().toUtc()});
    }
    resolvers.calls.clear();
  });

  test('resolves only what is selected, in one call', () async {
    final found = await client.queries.userOrders();
    expect(resolvers.calls, ['orders 3 [userId, amount]']);
    final byId = {for (final user in found) user.id: user};
    expect(byId[ann]!.orders, hasLength(2));
    expect(byId[ann]!.orders!.first.user?.name, 'owner of 10');
    expect(byId[bob]!.orders, isEmpty);
  });

  test('resolves nothing when nothing resolved is selected', () async {
    expect(await client.queries.userNames(), hasLength(3));
    expect(resolvers.calls, isEmpty);
  });

  test('resolves once per key without batching', () async {
    final found = await client.queries.userStats();
    expect(found.firstWhere((user) => user.name == 'ann').stats.visits, 3);
    expect(resolvers.calls, ['stats NORTH [visits]', 'stats NORTH [visits]', 'stats SOUTH [visits]']);
  });

  test('fails when a non-null field has no value', () async {
    resolvers.withoutStats = true;
    await expectLater(client.queries.userStats(), throwsA(isA<GLResolveException>()));
  });

  test('shares keys and skips null ones', () async {
    final found = await client.queries.userMoods();
    expect(resolvers.calls, ['password 3', 'mood [a]', 'rank [NORTH, SOUTH]']);
    for (final user in found) {
      expect(user.password, user.id == ann ? 'secret' : isNull);
      expect(user.mood, user.id == bob ? isNull : Mood.good);
      expect(user.rank, user.id == joe ? 2 : 1);
    }
  });

  test('does not ask for no documents', () async {
    expect(await client.queries.userOrders(filter: const UserFilter(name: 'nobody')), isEmpty);
    expect(await client.queries.findUser(filter: const UserFilter(name: 'nobody')), isNull);
    expect(resolvers.calls, isEmpty);
  });

  test('resolves a whole entity and the document of a write', () async {
    final user = (await client.queries.findUser(filter: const UserFilter(name: 'ann')))!;
    expect(user.password, 'secret');
    expect(user.orders, isEmpty);
    resolvers.calls.clear();
    final renamed = await client.mutations.renameUser(filter: UserFilter(id: ann), patch: const UserPatch(name: 'anna'));
    expect(renamed?.name, 'anna');
    expect(resolvers.calls, isNotEmpty);
  });

  test('never stores a resolved field', () async {
    final user = (await client.queries.findUser(filter: UserFilter(id: ann)))!;
    expect(user.toStore().keys, isNot(anyOf(contains('password'), contains('orders'))));
    final document = await stored(db, 'users', {'_id': oid(ann)});
    expect(document['user_name'], 'ann');
    expect(document.containsKey('password'), isFalse);
  });
}
