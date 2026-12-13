import 'package:data_store_tests/clients/complex.dart';
import 'package:mongo_dart/mongo_dart.dart';
import 'package:test/test.dart';

import 'mongo.dart';

BookingInput booking(String label, String code, {int? floor, int? bed, NurseInput? nurse}) => BookingInput(
    label: label, ward: WardInput(code: code, floor: floor, bed: bed == null ? null : BedInput(number: bed)), nurse: nurse);

void main() {
  late Db db;
  late GraphLinkDataClient client;

  setUp(() async {
    db = await connect('graphlink_dart_columns');
    client = GraphLinkDataClient(GLMongoAdapter(db));
  });

  Future<String> create(BookingInput input) => client.mutations.createBooking(document: input);
  Future<Map<String, dynamic>> document(String id) => stored(db, 'bookings', {'_id': oid(id)});
  Future<Booking> found(String id) async => (await client.queries.findBookings(filter: BookingFilter(id: id))).single;
  Future<void> update(String id, BookingPatch patch) => client.mutations.updateBookings(filter: BookingFilter(id: id), patch: patch);
  Future<void> replace(String id, BookingReplace patch) =>
      client.mutations.replaceBookings(filter: BookingFilter(id: id), patch: patch);
  Future<List<String>> rooms(String id) async => [for (final stay in (await found(id)).stays ?? <Stay>[]) stay.room];

  test('insert writes the columns of the parent', () async {
    final stored = await document(await create(booking('a', 'W1', floor: 2, bed: 7, nurse: const NurseInput(name: 'Ann', shift: 'night'))));
    expect(stored, containsPair('ward_c', 'W1'));
    expect(stored, containsPair('ward_floor', 2));
    expect(stored, containsPair('ward_bed_number', 7));
    expect(stored, containsPair('rn_name', 'Ann'));
    expect(stored, containsPair('rn_shift', 'night'));
    expect(stored.keys, isNot(anyOf(contains('ward'), contains('nurse'))));
  });

  test('an absent optional object writes nothing', () async {
    final id = await create(booking('a', 'W1'));
    expect((await document(id)).keys.where((key) => key.startsWith('rn_') || key == 'ward_bed_number'), isEmpty);
    final read = await found(id);
    expect(read.nurse, isNull);
    expect(read.ward.bed, isNull);
    expect(read.ward.code, 'W1');
  });

  test('reads the columns back', () async {
    final read = await found(await create(booking('a', 'W1', floor: 2, bed: 7, nurse: const NurseInput(name: 'Ann'))));
    expect(read.ward.floor, 2);
    expect(read.ward.bed?.number, 7);
    expect(read.nurse?.name, 'Ann');
    expect(read.nurse?.shift, isNull);
  });

  test('filters on the columns', () async {
    await create(booking('a', 'W1', floor: 2, bed: 7, nurse: const NurseInput(name: 'Ann')));
    await create(booking('b', 'W2', floor: 3, bed: 8));
    Future<List<String>> labels(BookingFilter filter) async =>
        [for (final b in await client.queries.findBookings(filter: filter)) b.label];
    expect(await labels(const BookingFilter(ward: WardFilter(code: 'W2'))), ['b']);
    expect(await labels(const BookingFilter(nurse: NurseFilter(name: 'Ann'))), ['a']);
    expect(await labels(const BookingFilter(ward: WardFilter(bed: BedFilter(number: 8)))), ['b']);
  });

  test('patches the columns', () async {
    final id = await create(booking('a', 'W1', floor: 2, bed: 7));
    await update(id, const BookingPatch(ward: WardPatch(floor: 5, bed: BedPatch(number: 9)), nurse: NursePatch(name: 'Joy', shift: 'day')));
    final stored = await document(id);
    expect([stored['ward_floor'], stored['ward_bed_number'], stored['rn_shift'], stored['ward_c']], [5, 9, 'day', 'W1']);
  });

  test('replaces the columns', () async {
    final id = await create(booking('a', 'W1', floor: 2, bed: 7, nurse: const NurseInput(name: 'Ann', shift: 'night')));
    await replace(id, const BookingReplace(ward: WardInput(code: 'W9'), nurse: NurseInput(name: 'Joy')));
    final stored = await document(id);
    expect([stored['ward_c'], stored['rn_name']], ['W9', 'Joy']);
    expect(stored.keys, isNot(anyOf(contains('ward_floor'), contains('ward_bed_number'), contains('rn_shift'))));
    final read = await found(id);
    expect(read.ward.bed, isNull);
    expect(read.nurse?.name, 'Joy');
  });

  test('unsets the columns', () async {
    final id = await create(booking('a', 'W1', floor: 2, bed: 7, nurse: const NurseInput(name: 'Ann', shift: 'night')));
    await update(id, const BookingPatch(nurseUpdate: GlNurseUpdate(unset: true)));
    final stored = await document(id);
    expect(stored.keys, isNot(anyOf(contains('rn_name'), contains('rn_shift'))));
    expect(stored['ward_c'], 'W1');
    expect((await found(id)).nurse, isNull);
  });

  test('sets, empties and unsets a list of embedded documents', () async {
    final id = await create(booking('a', 'W1', floor: 2, bed: 7));
    await replace(id, const BookingReplace(stays: [StayInput(room: '1', nights: 2), StayInput(room: '2')]));
    expect((await found(id)).stays, hasLength(2));
    await replace(id, const BookingReplace(stays: []));
    expect((await found(id)).stays, isNotNull);
    expect((await found(id)).stays, isEmpty);
    expect((await document(id)).containsKey('stays'), isTrue);
    await update(id, const BookingPatch(staysUpdate: GlStayInputListUpdate(unset: true)));
    expect((await document(id)).containsKey('stays'), isFalse);
    expect((await found(id)).stays, isNull);
  });

  test('changes a list of embedded documents element by element', () async {
    final id = await create(booking('a', 'W1', floor: 2, bed: 7));
    const two = StayInput(room: '2');
    await update(id, const BookingPatch(staysUpdate: GlStayInputListUpdate(push: StayInput(room: '1', nights: 2))));
    await update(id, const BookingPatch(staysUpdate: GlStayInputListUpdate(pushAll: [two, StayInput(room: '3', nights: 1)])));
    expect(await rooms(id), ['1', '2', '3']);
    await update(id, const BookingPatch(staysUpdate: GlStayInputListUpdate(pop: GlPopFrom.first)));
    expect(await rooms(id), ['2', '3']);
    await update(id, const BookingPatch(staysUpdate: GlStayInputListUpdate(pull: StayFilter(nights: 1))));
    expect(await rooms(id), ['2']);
    await update(id, const BookingPatch(staysUpdate: GlStayInputListUpdate(pullAll: [two])));
    expect(await rooms(id), isEmpty);
  });

  test('sorts on the columns', () async {
    await create(booking('a', 'W2', floor: 1));
    await create(booking('b', 'W1', floor: 1));
    final sorted = await client.queries
        .findBookings(options: GLFindBookingsOptions().sort(GlBookingSortField.wardCode, GlSortDirection.asc));
    expect(sorted.map((b) => b.label), ['b', 'a']);
  });
}
