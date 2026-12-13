import 'package:data_store_tests/clients/aggregate.dart';
import 'package:mongo_dart/mongo_dart.dart' hide State;
import 'package:test/test.dart';

import 'mongo.dart';

Map<String, dynamic> sale(String? customer, Object? amount, Object? units, String placedAt) {
  final at = DateTime.parse(placedAt);
  return {
    'customerId': customer,
    'channel': 'WEB',
    'amount': amount,
    'units': units,
    'placedAt': at,
    'day': placedAt.substring(0, 10),
    'stamp': at.millisecondsSinceEpoch,
    'seconds': at.millisecondsSinceEpoch ~/ 1000,
    'shipping': {'city': 'Paris'},
  };
}

/// Refused by the generated code, not by the server.
Future<void> refused(Future<Object?> Function() call) async {
  try {
    await call();
  } on MongoDartError catch (e) {
    fail('refused by the server, not by the client: $e');
  } catch (e) {
    if (e is TestFailure) rethrow;
    if (e is FormatException && ['GLDbErrorKind.database', 'GLDbErrorKind.duplicateKey'].contains('${(e as dynamic).kind}')) {
      fail('refused by the server, not by the client: $e');
    }
    if (e is Map || '$e'.contains('errmsg')) fail('refused by the server, not by the client: $e');
    return;
  }
  fail('expected a refusal');
}

void main() {
  late Db db;
  late GraphLinkDataQueries queries;
  late DbCollection sales;

  setUp(() async {
    db = await connect('graphlink_dart_aggregate_hardening');
    queries = GraphLinkDataClient(GLMongoAdapter(db)).queries;
    sales = db.collection('sales');
  });

  Future<void> threeCustomers() => sales.insertMany([
        sale('c1', 10.0, 1, '2026-01-10T10:00:00Z'),
        sale('c1', 20.0, 1, '2026-01-11T10:00:00Z'),
        sale('c2', 5.0, 1, '2026-01-12T10:00:00Z'),
        sale('c3', 100.0, 1, '2026-01-13T10:00:00Z'),
      ]);

  Future<void> fiftyCustomers() => sales.insertMany([for (var i = 0; i < 50; i++) sale('c$i', 1.0, 1, '2026-01-10T10:00:00Z')]);

  List<String?> customers(List<ByCustomer> rows) => [for (final r in rows) r.customerId];

  test('a limit of zero returns no row', () async {
    await threeCustomers();
    expect(await queries.byCustomer(options: GLByCustomerOptions().limit(0)), isEmpty);
  });

  test('a negative limit or skip is refused before the database', () async {
    await threeCustomers();
    await refused(() => queries.byCustomer(options: GLByCustomerOptions().limit(-1)));
    await refused(() => queries.byCustomer(options: GLByCustomerOptions().skip(-1)));
  });

  test('pages without a sort cover every group once', () async {
    await fiftyCustomers();
    final seen = <String?>{};
    for (var page = 0; page < 10; page++) {
      seen.addAll(customers(await queries.byCustomer(options: GLByCustomerOptions().skip(page * 5).limit(5))));
    }
    expect(seen, hasLength(50));
  });

  test('pages sorted on equal values cover every group once', () async {
    await fiftyCustomers();
    final seen = <String?>{};
    for (var page = 0; page < 10; page++) {
      seen.addAll(customers(await queries.byCustomer(
          options: GLByCustomerOptions().sort(GlByCustomerSortField.orders, GlSortDirection.desc).skip(page * 5).limit(5))));
    }
    expect(seen, hasLength(50));
  });

  test('combines having conditions', () async {
    await threeCustomers();
    GLByCustomerOptions byName() => GLByCustomerOptions().sort(GlByCustomerSortField.customerId, GlSortDirection.asc);
    const twoOrders = ByCustomerFilter(orders: 2);
    const big = ByCustomerFilter(totalFilter: GlFloatFilter(gt: 50));
    expect(customers(await queries.byCustomer(having: const ByCustomerFilter(or: [twoOrders, big]), options: byName())), ['c1', 'c3']);
    expect(customers(await queries.byCustomer(having: const ByCustomerFilter(not: twoOrders), options: byName())), ['c2', 'c3']);
    expect(customers(await queries.byCustomer(having: const ByCustomerFilter(), options: byName())), ['c1', 'c2', 'c3']);
    expect(customers(await queries.byCustomer(having: const ByCustomerFilter(ordersFilter: GlLongFilter()), options: byName())),
        ['c1', 'c2', 'c3']);
  });

  test('reads amounts stored as integers', () async {
    await sales.insertMany([sale('c1', 10, 1, '2026-01-10T10:00:00Z'), sale('c1', 20, 1, '2026-01-11T10:00:00Z')]);
    final c1 = (await queries.byCustomer()).single;
    expect([c1.total, c1.smallest, c1.largest, c1.average], [30.0, 10.0, 20.0, 15.0]);
  });

  test('sums an integer field stored with mixed number types', () async {
    await sales.insertMany([
      sale('c1', 1.0, 1, '2026-01-10T10:00:00Z'),
      sale('c1', 1.0, 2.0, '2026-01-11T10:00:00Z'),
      sale('c1', 1.0, 1 << 40, '2026-01-12T10:00:00Z'),
    ]);
    expect((await queries.byCustomer()).single.units, 3 + (1 << 40));
  });

  test('sums beyond the int range', () async {
    await sales.insertMany([sale('c1', 1.0, 2147483647, '2026-01-10T10:00:00Z'), sale('c1', 1.0, 2147483647, '2026-01-11T10:00:00Z')]);
    expect((await queries.byCustomer()).single.units, 2 * 2147483647);
  });

  test('totals over missing amounts are zero and null', () async {
    await sales.insertOne({'customerId': 'c1', 'channel': 'WEB', 'units': 1, 'placedAt': DateTime.utc(1970), 'shipping': {'city': 'Paris'}});
    final totals = await queries.totals();
    expect([totals.orders, totals.total, totals.average, totals.largest], [1, 0.0, null, null]);
  });

  test('accepts a fixed offset as the time zone', () async {
    await sales.insertOne(sale('c1', 1.0, 1, '2026-01-31T23:30:00Z'));
    expect((await queries.truncMonth(options: GLTruncMonthOptions().timezone('+05:30'))).single.start, '2026-01-31T18:30:00Z');
    expect((await queries.partHour(options: GLPartHourOptions().timezone('+05:30'))).single.value, 5);
  });

  test('keeps the start of a month across a daylight saving change', () async {
    await sales.insertMany([sale('c1', 1.0, 1, '2026-03-31T10:00:00Z'), sale('c1', 1.0, 1, '2026-11-02T10:00:00Z')]);
    final starts = [for (final r in await queries.truncMonth(options: GLTruncMonthOptions().timezone('America/New_York'))) r.start]
      ..sort();
    expect(starts, ['2026-03-01T05:00:00Z', '2026-11-01T04:00:00Z']);
  });

  test('an empty time zone is refused before the database', () async {
    await sales.insertOne(sale('c1', 1.0, 1, '2026-01-31T23:30:00Z'));
    await refused(() => queries.truncMonth(options: GLTruncMonthOptions().timezone('')));
  });
}
