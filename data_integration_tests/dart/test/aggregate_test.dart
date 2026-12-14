import 'package:data_store_tests/clients/aggregate.dart';
import 'package:mongo_dart/mongo_dart.dart';
import 'package:test/test.dart';

import 'mongo.dart';

DateTime utc(String iso) => DateTime.parse(iso);

int millis(String iso) => utc(iso).millisecondsSinceEpoch;

int seconds(String iso) => utc(iso).millisecondsSinceEpoch ~/ 1000;

void main() {
  late GraphLinkDataClient client;
  late Db db;

  Map<String, dynamic> sale(String? customer, String channel, double amount, int units, String placedAt,
          {String? day, String? note, bool hasNote = true, required String city, Map<String, dynamic>? billing, bool hasBilling = true, bool hasCustomer = true}) =>
      {
        '_id': ObjectId(),
        if (hasCustomer) 'customerId': customer,
        'channel': channel,
        'amount': amount,
        'units': units,
        'placedAt': utc(placedAt),
        'day': day ?? placedAt.substring(0, 10),
        'stamp': millis(placedAt),
        'seconds': seconds(placedAt),
        if (hasNote) 'note': note,
        'shipping': {'city': city},
        if (hasBilling) 'billing': billing,
      };

  setUp(() async {
    db = await connect('graphlink_dart_aggregate');
    client = GraphLinkDataClient(GLMongoAdapter(db));
  });

  Future<void> seed() => db.collection('sales').insertMany([
        sale('c1', 'WEB', 10, 1, '2026-01-31T23:30:00Z', note: 'a', city: 'Paris', billing: {'city': 'Lyon', 'zip': '69000'}),
        sale('c1', 'SHOP', 20, 2, '2026-02-10T12:00:00Z', note: 'a', city: 'Paris'),
        sale('c1', 'WEB', 30, 3, '2026-03-31T22:30:00Z', note: null, city: 'Lyon', hasBilling: false),
        sale('c2', 'WEB', 5, 1, '2026-03-15T08:15:00Z', hasNote: false, city: 'Paris', billing: {'city': 'Nice'}),
        sale(null, 'SHOP', 100, 5, '2027-01-01T00:30:00Z', note: 'b', city: 'Lyon', hasCustomer: false),
        sale(null, 'WEB', 1, 1, '2026-06-15T12:00:00Z', note: 'b', city: 'Paris'),
      ]);

  group('grouping', () {
    setUp(seed);

    test('computes every function per customer, with a null group for missing and null keys', () async {
      final rows = {for (final row in await client.queries.byCustomer()) row.customerId: row};
      expect(rows.keys.toSet(), {'c1', 'c2', null});
      final c1 = rows['c1']!;
      expect([c1.orders, c1.total, c1.average, c1.smallest, c1.largest, c1.units, c1.channels], [3, 60, 20, 10, 30, 6, 2]);
      expect(c1.spreadPop, closeTo(8.1649658, 1e-6));
      expect(c1.spreadSamp, closeTo(10, 1e-9));
      expect(c1.last, '2026-03-31T22:30:00Z');
      final c2 = rows['c2']!;
      expect([c2.orders, c2.total, c2.spreadPop, c2.spreadSamp], [1, 5, 0, null]);
      final none = rows[null]!;
      expect([none.orders, none.total, none.average, none.units, none.channels], [2, 101, 50.5, 6, 2]);
    });

    test('filters before and after the grouping, sorts, skips and limits', () async {
      final web = await client.queries.byCustomer(filter: const SaleFilter(channel: Channel.web));
      expect({for (final row in web) row.customerId: row.orders}, {'c1': 2, 'c2': 1, null: 1});

      final big = await client.queries.byCustomer(having: const ByCustomerFilter(totalFilter: GlFloatFilter(gt: 50)));
      expect(big.map((row) => row.customerId).toSet(), {'c1', null});
      expect(await client.queries.byCustomer(having: const ByCustomerFilter(orders: 3)), hasLength(1));

      final sorted = await client.queries.byCustomer(options: GLByCustomerOptions().sort(GlByCustomerSortField.total, GlSortDirection.desc));
      expect(sorted.map((row) => row.total), [101, 60, 5]);
      final page = await client.queries
          .byCustomer(options: GLByCustomerOptions().sort(GlByCustomerSortField.total, GlSortDirection.desc).skip(1).limit(1));
      expect(page.single.total, 60);
    });

    test('groups by a path into an embedded object, and by several keys', () async {
      final cities = {for (final row in await client.queries.byCity()) '${row.city}/${row.billingZip}': row.orders};
      expect(cities, {'Paris/69000': 1, 'Paris/null': 3, 'Lyon/null': 2});
      final pairs = {
        for (final row in await client.queries.byChannelAndCustomer()) '${row.channel.name}/${row.customerId}': row.orders
      };
      expect(pairs, {'web/c1': 2, 'shop/c1': 1, 'web/c2': 1, 'shop/null': 1, 'web/null': 1});
    });

    test('counts and collects what has a value, whether missing or null', () async {
      final stats = await client.queries.noteStats();
      expect([stats.withNote, stats.notes], [4, 2]);
      expect(stats.all..sort(), ['a', 'a', 'b', 'b']);
      expect(stats.distinct..sort(), ['a', 'b']);
    });

    test('keeps missing and null values in one group', () async {
      final rows = {for (final row in await client.queries.byNote()) row.note: row.orders};
      expect(rows, {'a': 2, 'b': 2, null: 2});
    });

    test('totals of every document are one row', () async {
      final totals = await client.queries.totals();
      expect([totals.orders, totals.total, totals.average, totals.largest], [6, 166, 166 / 6, 100]);
      expect(totals.customers..sort(), ['c1', 'c2']);
    });
  });

  group('nothing matches', () {
    test('a single row is zeros, empty lists and nulls', () async {
      final totals = await client.queries.totals();
      expect([totals.orders, totals.total, totals.average, totals.largest, totals.customers], [0, 0, null, null, <String>[]]);
      final stats = await client.queries.noteStats();
      expect([stats.withNote, stats.notes, stats.all, stats.distinct], [0, 0, <String>[], <String>[]]);
    });

    test('grouped results are empty lists', () async {
      expect(await client.queries.byCustomer(), isEmpty);
      await seed();
      expect(await client.queries.byCustomer(filter: const SaleFilter(customerId: 'nobody')), isEmpty);
    });
  });

  group('dates', () {
    setUp(seed);

    Future<Map<String, int>> cut<T>(Future<List<T>> rows, String Function(T row) key, int Function(T row) count) async =>
        {for (final row in await rows) key(row): count(row)};

    test('truncates to every unit, in UTC', () async {
      expect(await cut(client.queries.truncYear(), (r) => r.start, (r) => r.orders),
          {'2026-01-01T00:00:00Z': 5, '2027-01-01T00:00:00Z': 1});
      expect(await cut(client.queries.truncQuarter(), (r) => r.start, (r) => r.orders),
          {'2026-01-01T00:00:00Z': 4, '2026-04-01T00:00:00Z': 1, '2027-01-01T00:00:00Z': 1});
      expect(await cut(client.queries.truncMonth(), (r) => r.start, (r) => r.orders), {
        '2026-01-01T00:00:00Z': 1,
        '2026-02-01T00:00:00Z': 1,
        '2026-03-01T00:00:00Z': 2,
        '2026-06-01T00:00:00Z': 1,
        '2027-01-01T00:00:00Z': 1,
      });
      expect(await cut(client.queries.truncWeek(), (r) => r.start, (r) => r.orders), {
        '2026-01-26T00:00:00Z': 1,
        '2026-02-09T00:00:00Z': 1,
        '2026-03-30T00:00:00Z': 1,
        '2026-03-09T00:00:00Z': 1,
        '2026-06-15T00:00:00Z': 1,
        '2026-12-28T00:00:00Z': 1,
      });
      expect((await client.queries.truncDay()).length, 6);
      expect((await client.queries.truncHour()).length, 6);
      expect((await client.queries.truncMinute()).length, 6);
    });

    test('cuts the parts of a date', () async {
      Future<Map<int, int>> part<T>(Future<List<T>> rows, int Function(T row) value, int Function(T row) count) async =>
          {for (final row in await rows) value(row): count(row)};

      expect(await part(client.queries.partYear(), (r) => r.value, (r) => r.orders), {2026: 5, 2027: 1});
      expect(await part(client.queries.partIsoWeekYear(), (r) => r.value, (r) => r.orders), {2026: 6});
      expect(await part(client.queries.partIsoWeek(), (r) => r.value, (r) => r.orders), {5: 1, 7: 1, 14: 1, 11: 1, 25: 1, 53: 1});
      expect(await part(client.queries.partQuarter(), (r) => r.value, (r) => r.orders), {1: 5, 2: 1});
      expect(await part(client.queries.partMonth(), (r) => r.value, (r) => r.orders), {1: 2, 2: 1, 3: 2, 6: 1});
      expect(await part(client.queries.partDayOfMonth(), (r) => r.value, (r) => r.orders), {31: 2, 10: 1, 15: 2, 1: 1});
      expect(await part(client.queries.partDayOfWeek(), (r) => r.value, (r) => r.orders).then((m) => m.keys.every((k) => k >= 1 && k <= 7)), true);
      expect((await client.queries.partDayOfYear()).length, 6);
      expect(await part(client.queries.partHour(), (r) => r.value, (r) => r.orders), {23: 1, 12: 2, 22: 1, 8: 1, 0: 1});
    });

    test('cuts a Date, and a long that holds milliseconds or seconds, written back as stored', () async {
      expect({for (final row in await client.queries.byDay()) row.start: row.orders},
          {'2026-01-01': 1, '2026-02-01': 1, '2026-03-01': 2, '2026-06-01': 1, '2027-01-01': 1});
      expect({for (final row in await client.queries.byStamp()) row.start: row.orders}.keys.map((k) => k % 86400000).toSet(), {0});
      final bySeconds = await client.queries.bySeconds();
      expect(bySeconds.map((row) => row.start % 86400).toSet(), {0});
      expect(bySeconds.map((row) => row.month).toSet(), {1, 2, 3, 6});
    });

    test('cuts in the time zone of the options', () async {
      final months = await client.queries.truncMonth(options: GLTruncMonthOptions().timezone('Europe/Paris'));
      expect({for (final row in months) row.start: row.orders}, {
        '2026-01-31T23:00:00Z': 2,
        '2026-02-28T23:00:00Z': 1,
        '2026-03-31T22:00:00Z': 1,
        '2026-05-31T22:00:00Z': 1,
        '2026-12-31T23:00:00Z': 1,
      });
      final parts = await client.queries.partMonth(options: GLPartMonthOptions().timezone('Europe/Paris'));
      expect({for (final row in parts) row.value: row.orders}, {2: 2, 3: 1, 4: 1, 6: 1, 1: 1});
      await expectLater(client.queries.truncMonth(options: GLTruncMonthOptions().timezone('Not/AZone')), throwsA(anything));
    });
  });

  group('numbers', () {
    test('a number scalar is stored in its declared type', () async {
      await db.collection('sales').insertOne(sale('c1', 'WEB', 10, 1, '2026-01-31T23:30:00Z', city: 'Paris'));
      await client.mutations.retimeSales(filter: const SaleFilter(customerId: 'c1'), patch: const SaleTimesPatch(stamp: 86400000, seconds: 86400));
      expect(await db.collection('sales').count({'stamp': {r'$type': 'long'}, 'seconds': {r'$type': 'long'}}), 1);
    });

    test('cuts a day from an epoch stored as int32', () async {
      // mongo_dart writes an int that fits 32 bits as int32.
      await db.collection('sales').insertOne({...sale('c1', 'WEB', 10, 1, '1970-01-02T10:00:00Z', city: 'Paris'), 'stamp': 122400000, 'seconds': 122400});
      expect(await db.collection('sales').count({'stamp': {r'$type': 'int'}, 'seconds': {r'$type': 'int'}}), 1);
      expect((await client.queries.byStamp()).map((row) => row.start), [86400000]);
      expect((await client.queries.bySeconds()).map((row) => [row.start, row.month]), [
        [86400, 1]
      ]);
    });
  });
}
