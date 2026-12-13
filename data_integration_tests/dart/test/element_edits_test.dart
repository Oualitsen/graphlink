import 'package:data_store_tests/clients/complex.dart';
import 'package:mongo_dart/mongo_dart.dart';
import 'package:test/test.dart';

import 'mongo.dart';

LineInput line(String sku, int qty, String price) => LineInput(sku: sku, qty: qty, price: price);

OrderPatch edit(LineFilter filter, LinePatch patch, {OrderState? state}) => OrderPatch(
    state: state, linesUpdate: GlLineInputListRequiredUpdate(update: GlLineEdit(filter: filter, patch: patch)));

void main() {
  late Db db;
  late GraphLinkDataClient client;
  late String id;

  setUp(() async {
    db = await connect('graphlink_dart_element_edits');
    client = GraphLinkDataClient(GLMongoAdapter(db));
    id = await client.mutations.createOrder(
        document: OrderInput(
            customerId: '65f100000000000000000001',
            createdAt: '2026-01-01T10:00:00Z',
            state: OrderState.draft,
            lines: [line('A1', 1, '10.00'), line('B2', 5, '20.00'), line('A1', 3, '30.00')]));
  });

  Future<GlUpdateResult> update(OrderPatch patch) => client.mutations.updateOrders(filter: OrderFilter(id: id), patch: patch);
  Future<List<dynamic>> lines() async => (await stored(db, 'orders', {'_id': oid(id)}))['lines'] as List;
  Future<List<dynamic>> quantities() async => [for (final item in await lines()) item['qty']];

  test('changes one matching element', () async {
    expect((await update(edit(const LineFilter(sku: 'B2'), const LinePatch(qty: 9)))).modified, 1);
    expect(await quantities(), [1, 9, 3]);
  });

  test('changes every matching element', () async {
    await update(edit(const LineFilter(sku: 'A1'), const LinePatch(qty: 9)));
    expect(await quantities(), [9, 5, 9]);
  });

  test('changes nothing when no element matches', () async {
    final result = await update(edit(const LineFilter(sku: 'ZZ'), const LinePatch(qty: 9)));
    expect([result.matched, result.modified], [1, 0]);
    expect(await quantities(), [1, 5, 3]);
  });

  test('changes every element', () async {
    await update(const OrderPatch(linesUpdate: GlLineInputListRequiredUpdate(updateAll: LinePatch(qty: 7))));
    expect(await quantities(), [7, 7, 7]);
  });

  test('changes the parent and its elements in one write', () async {
    await update(edit(const LineFilter(sku: 'B2'), const LinePatch(qty: 2), state: OrderState.paid));
    expect(await quantities(), [1, 2, 3]);
    expect((await stored(db, 'orders', {'_id': oid(id)}))['state'], 'PAID');
  });

  test('increments an element', () async {
    await update(edit(const LineFilter(sku: 'B2'), const LinePatch(priceUpdate: GlBigDecimalRequiredUpdate(inc: '1.50'))));
    expect([for (final item in await lines()) num.parse('${item['price']}')], [10, 21.5, 30]);
  });

  test('the element filter takes operators and logic', () async {
    await update(edit(const LineFilter(qtyFilter: GlIntFilter(gt: 2)), const LinePatch(qty: 0)));
    expect(await quantities(), [1, 0, 0]);
    await update(edit(const LineFilter(or: [LineFilter(sku: 'B2'), LineFilter(qty: 1)]), const LinePatch(qty: 8)));
    expect(await quantities(), [8, 8, 0]);
  });

  test('findAndModify takes an element edit', () async {
    final order = await client.mutations
        .updateOrder(filter: OrderFilter(id: id), patch: edit(const LineFilter(sku: 'B2'), const LinePatch(qty: 6)));
    expect(order!.lines[1].qty, 6);
  });

  test('edits nest and use stored names', () async {
    final booking = await client.mutations.createBooking(document: const BookingInput(label: 'a', ward: WardInput(code: 'W1')));
    Future<void> change(BookingPatch patch) =>
        client.mutations.updateBookings(filter: BookingFilter(id: booking), patch: patch);
    await change(const BookingPatch(stays: [
      StayInput(room: 'r1', guests: [GuestInput(name: 'ann', age: 30), GuestInput(name: 'bob', age: 40)]),
      StayInput(room: 'r2', guests: [GuestInput(name: 'ann', age: 50)]),
    ]));
    await change(const BookingPatch(
        staysUpdate: GlStayInputListUpdate(
            update: GlStayEdit(
                filter: StayFilter(room: 'r1'),
                patch: StayPatch(
                    guestsUpdate: GlGuestInputListUpdate(
                        update: GlGuestEdit(filter: GuestFilter(name: 'ann'), patch: GuestPatch(name: 'amy', age: 31))))))));
    final stays = (await stored(db, 'bookings', {'_id': oid(booking)}))['stays'] as List;
    expect([for (final stay in stays) [for (final guest in stay['guests']) guest['n']]], [['amy', 'bob'], ['ann']]);
    expect(stays[0]['guests'][0], {'n': 'amy', 'age': 31});
    expect(stays[0]['guests'][1], {'n': 'bob', 'age': 40});
    expect(stays[1]['guests'][0], {'n': 'ann', 'age': 50});
  });

  Matcher refused(String message) => throwsA(isA<GLDbException>().having((e) => '$e', 'message', contains(message)));

  test('an empty element filter is refused', () async {
    await expectLater(update(edit(const LineFilter(), const LinePatch(qty: 9))), refused("element filter of 'lines' is empty"));
    expect(await quantities(), [1, 5, 3]);
  });

  test('an empty element patch is refused', () async {
    await expectLater(update(edit(const LineFilter(sku: 'A1'), const LinePatch())),
        refused("element patch of 'lines' changes nothing"));
    expect(await quantities(), [1, 5, 3]);
  });

  test('one operator per list', () async {
    const changed = GlLineEdit(filter: LineFilter(sku: 'A1'), patch: LinePatch(qty: 9));
    await expectLater(
        update(OrderPatch(linesUpdate: GlLineInputListRequiredUpdate(push: line('C3', 1, '1.00'), update: changed))),
        refused("changes 'lines' twice"));
    await expectLater(
        update(OrderPatch(lines: [line('C3', 1, '1.00')], linesUpdate: const GlLineInputListRequiredUpdate(update: changed))),
        refused("changes 'lines' twice"));
    expect(await quantities(), [1, 5, 3]);
  });

  test('setOnInsert cannot change an element', () async {
    await expectLater(
        update(edit(const LineFilter(sku: 'A1'), const LinePatch(qtyUpdate: GlIntRequiredUpdate(setOnInsert: 1)))),
        refused('setOnInsert cannot change an element'));
    expect(await quantities(), [1, 5, 3]);
  });

  test('an element edit on an optional list skips a document without it', () async {
    final baskets = db.collection('baskets');
    Map<String, Object?> stored(String sku, int qty) => {'sku': sku, 'qty': qty};
    await baskets.insertAll([
      {'_id': 1, 'owner': 'o', 'status': 'NEW', 'lines': [stored('A1', 1), stored('B2', 2)]},
      {'_id': 2, 'owner': 'o', 'status': 'NEW'},
      {'_id': 3, 'owner': 'o', 'status': 'NEW', 'lines': null},
      {'_id': 4, 'owner': 'o', 'status': 'NEW', 'lines': [stored('A1', 3)]},
    ]);
    Future<List<dynamic>> basketQuantities() async => [
          for (final basket in await baskets.find().toList())
            basket['lines'] == null ? null : [for (final item in basket['lines'] as List) item['qty']]
        ];

    final all = await client.mutations.updateBaskets(
        filter: const BasketFilter(owner: 'o'),
        patch: const BasketPatch(status: 'DONE', linesUpdate: GlLineInputListUpdate(updateAll: LinePatch(qty: 7))));
    expect([all.matched, all.modified], [2, 2]);
    expect(await basketQuantities(), [[7, 7], null, null, [7]]);
    expect([for (final basket in await baskets.find().toList()) basket['status']], ['DONE', 'NEW', 'NEW', 'DONE']);

    final some = await client.mutations.updateBaskets(
        filter: const BasketFilter(owner: 'o'),
        patch: const BasketPatch(
            linesUpdate: GlLineInputListUpdate(update: GlLineEdit(filter: LineFilter(sku: 'A1'), patch: LinePatch(qty: 1)))));
    expect([some.matched, some.modified], [2, 2]);
    expect(await basketQuantities(), [[1, 7], null, null, [1]]);
  });

  test('an upsert refuses an element edit', () async {
    await expectLater(
        client.mutations.saveBaskets(
            filter: const BasketFilter(owner: 'o'), patch: const BasketPatch(linesUpdate: GlLineInputListUpdate(updateAll: LinePatch(qty: 7)))),
        refused("saveBaskets: an element edit cannot be inserted; use an update for 'lines'"));
    expect(await db.collection('baskets').find().toList(), isEmpty);
  });
}
