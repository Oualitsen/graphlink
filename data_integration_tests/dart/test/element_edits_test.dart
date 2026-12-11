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

  test('changes every matching element', () async {
    await update(edit(const LineFilter(sku: 'A1'), const LinePatch(qty: 9)));
    expect(await quantities(), [9, 5, 9]);
  });

  test('changes nothing when no element matches', () async {
    final result = await update(edit(const LineFilter(sku: 'ZZ'), const LinePatch(qty: 9)));
    expect([result.matched, result.modified], [1, 0]);
  });

  test('changes every element', () async {
    await update(const OrderPatch(linesUpdate: GlLineInputListRequiredUpdate(updateAll: LinePatch(qty: 7))));
    expect(await quantities(), [7, 7, 7]);
  });

  test('changes the parent and increments an element in one write', () async {
    await update(edit(const LineFilter(sku: 'B2'), const LinePatch(priceUpdate: GlBigDecimalRequiredUpdate(inc: '1.50')),
        state: OrderState.paid));
    final order = await stored(db, 'orders', {'_id': oid(id)});
    expect([order['state'], num.parse('${order['lines'][1]['price']}')], ['PAID', 21.5]);
  });

  test('the element filter takes operators and logic', () async {
    await update(edit(const LineFilter(or: [LineFilter(sku: 'B2'), LineFilter(qtyFilter: GlIntFilter(gt: 2))]),
        const LinePatch(qty: 0)));
    expect(await quantities(), [1, 0, 0]);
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
                        update: GlGuestEdit(filter: GuestFilter(name: 'ann'), patch: GuestPatch(name: 'amy'))))))));
    final stays = (await stored(db, 'bookings', {'_id': oid(booking)}))['stays'] as List;
    expect([for (final stay in stays) [for (final guest in stay['guests']) guest['n']]], [['amy', 'bob'], ['ann']]);
  });

  test('refused', () async {
    Matcher refused(String message) => throwsA(isA<GLDbException>().having((e) => '$e', 'message', contains(message)));
    const changed = GlLineEdit(filter: LineFilter(sku: 'A1'), patch: LinePatch(qty: 9));
    await expectLater(update(edit(const LineFilter(), const LinePatch(qty: 9))), refused("element filter of 'lines' is empty"));
    await expectLater(update(edit(const LineFilter(sku: 'A1'), const LinePatch())),
        refused("element patch of 'lines' changes nothing"));
    await expectLater(
        update(OrderPatch(linesUpdate: GlLineInputListRequiredUpdate(push: line('C3', 1, '1.00'), update: changed))),
        refused("changes 'lines' twice"));
    await expectLater(
        update(edit(const LineFilter(sku: 'A1'), const LinePatch(qtyUpdate: GlIntRequiredUpdate(setOnInsert: 1)))),
        refused('setOnInsert cannot change an element'));
    expect(await quantities(), [1, 5, 3]);
  });
}
