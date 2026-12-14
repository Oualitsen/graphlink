import 'package:data_store_tests/clients/native.dart';
import 'package:mongo_dart/mongo_dart.dart';
import 'package:test/test.dart';

import 'mongo.dart';

void main() {
  late GraphLinkDataClient client;
  late ObjectId first;
  late DbCollection ordersCollection;

  setUp(() async {
    final db = await connect('graphlink_dart_native');
    first = ObjectId();
    Map<String, dynamic> order(ObjectId id, String customer, String status, double amount, String? paidAt) =>
        {'_id': id, 'customerId': customer, 'status': status, 'amount': amount, 'paidAt': paidAt == null ? null : DateTime.parse(paidAt)};
    await db.collection('orders').insertMany([
      order(first, 'c1', 'PAID', 10.5, '2026-01-10T00:00:00Z'),
      order(ObjectId(), 'c1', 'PAID', 30.5, '2026-03-10T00:00:00Z'),
      order(ObjectId(), 'c1', 'NEW', 5.5, null),
      order(ObjectId(), 'c2', 'SHIPPED', 7.5, '2026-02-10T00:00:00Z'),
    ]);
    ordersCollection = db.collection('orders');
    client = GraphLinkDataClient(GLMongoAdapter(db));
  });

  test('finds with arguments and drops an empty slot', () async {
    totals(List<Order> orders) => orders.map((order) => order.total).toList();
    expect(totals(await client.queries.paidSince(customerId: 'c1', since: '2026-01-01T00:00:00Z')), [30.5, 10.5]);
    expect(totals(await client.queries.paidSince(customerId: 'c1', since: '2026-02-01T00:00:00Z')), [30.5]);
    expect(await client.queries.paidSince(customerId: 'c1'), hasLength(3));
  });

  test('decodes a projected object type', () async {
    expect((await client.queries.orderSummaries(customerId: 'c2')).single.total, 7.5);
  });

  test('aggregates from a file', () async {
    final revenue = await client.queries.revenueByCustomer(since: '2026-01-01T00:00:00Z');
    expect(revenue, hasLength(2));
    expect([revenue.first.customerId, revenue.first.total, revenue.first.orders], ['c1', 41, 2]);
    expect(await client.queries.revenueByCustomer(since: '2026-03-01T00:00:00Z'), hasLength(1));
  });

  test('distinct returns enums', () async {
    expect((await client.queries.usedStatuses()).toSet(), {OrderStatus.paid, OrderStatus.new_, OrderStatus.shipped});
  });

  test('counts', () async {
    expect(await client.queries.paidCount(since: '2026-01-01T00:00:00Z'), 3);
    expect(await client.queries.paidCount(since: '2026-03-01T00:00:00Z'), 1);
  });

  test('an id argument is an ObjectId', () async {
    expect((await client.queries.orderById(id: first.oid))?.total, 10.5);
    expect(await client.queries.orderById(id: ObjectId().oid), isNull);
  });

  test('a single result throws when there are many', () async {
    await expectLater(client.queries.anyOrderOf(customerId: 'c1'),
        throwsA(isA<GLDbException>().having((e) => e.message, 'message', contains('more than one result'))));
    expect(await client.queries.anyOrderOf(customerId: 'c2'), isNotNull);
  });

  test('enum arguments and null filters', () async {
    expect(await client.queries.ordersWithStatus(status: OrderStatus.paid), hasLength(2));
    expect(await client.queries.ordersWithStatus(), hasLength(4));
  });

  test('an empty pipeline stage is dropped', () async {
    expect(await client.queries.paidOrNew(statuses: [OrderStatus.paid, OrderStatus.new_]), hasLength(3));
    expect(await client.queries.paidOrNew(), hasLength(4));
  });

  test('a literal null in a native filter is kept', () async {
    expect((await client.queries.unpaidOf(customerId: 'c1')).map((o) => o.total), [5.5]);
    expect((await client.queries.unpaid()).map((o) => o.total), [5.5]);
  });

  test('a native date literal in milliseconds runs', () async {
    final totals = (await client.queries.paidFromFebruary()).map((o) => o.total).toList()..sort();
    expect(totals, [7.5, 30.5]);
  });

  test('a distinct value of the wrong type is DECODE', () async {
    final orders = ordersCollection;
    for (final bad in <List<Object?>>[
      ['usedCustomers', 'customerId', 5],
      ['usedCustomers', 'customerId', null],
      ['usedStatuses', 'status', 5],
    ]) {
      final id = ObjectId();
      await orders.insertOne({'_id': id, 'customerId': 'c9', 'status': 'PAID', 'amount': 1.0, 'paidAt': null, bad[1] as String: bad[2]});
      final read = bad[0] == 'usedCustomers' ? client.queries.usedCustomers() : client.queries.usedStatuses();
      await expectLater(
          read,
          throwsA(isA<GLDbException>()
              .having((e) => e.kind, 'kind', GLDbErrorKind.decode)
              .having((e) => e.message, 'message', contains(bad[0]))));
      await orders.deleteOne({'_id': id});
    }
  });

  test('a native command holds an integer literal beyond 32 bits', () async {
    expect(await client.queries.smallOrderCount(), 4);
  });

  test('arguments named like generated code are passed as given', () async {
    expect((await client.queries.ordersOfCustomer(variables: 'c1')).length, 3);
    expect(await client.queries.countOfCustomer(result: 'c1'), 3);
    expect(await client.queries.ordersMatching(this_: 'c1', self: 'c2', adapter: 'zz'), 4);
    expect((await client.queries.docList(document: 'c1')).length, 3);
    expect((await client.queries.docFound(found: 'c1')).length, 3);
    expect((await client.queries.docOne(document: 'c1')), isNotNull);
    expect(await client.queries.docCount(document: 'c1'), 3);
    expect(await client.queries.docDistinct(document: 'c1'), ['c1']);
    expect((await client.queries.docAggregate(document: 'c1')).length, 2);
  });
}
