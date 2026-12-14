import 'package:data_store_tests/clients/nativew.dart';
import 'package:mongo_dart/mongo_dart.dart';
import 'package:test/test.dart';

import 'mongo.dart';

const at = '2026-04-01T10:00:00Z';

class Counting implements GLDbAdapter {
  final GLDbAdapter adapter;
  int sent = 0;

  Counting(this.adapter);

  @override
  Future<Map<String, dynamic>> execute(Map<String, dynamic> command) {
    sent++;
    return adapter.execute(command);
  }
}

void main() {
  late Db db;
  late Counting adapter;
  late GraphLinkDataClient client;
  late ObjectId first;

  setUp(() async {
    db = await connect('graphlink_dart_native_writes');
    first = ObjectId();
    Map<String, dynamic> order(ObjectId id, String status, String createdAt) {
      final created = DateTime.parse(createdAt);
      return {
        '_id': id,
        'status': status,
        'total': 10.5,
        'createdAt': created,
        'items': [
          {'s': 'a', 'qty': 1, 'addedAt': created},
          {'s': 'b', 'qty': 2, 'addedAt': created}
        ]
      };
    }

    await db.collection('orders').insertMany([
      order(first, 'NEW', '2026-01-01T00:00:00Z'),
      order(ObjectId(), 'NEW', '2026-02-01T00:00:00Z'),
      order(ObjectId(), 'PAID', '2026-03-01T00:00:00Z'),
    ]);
    await db.collection('jobs').insertMany([
      <String, dynamic>{'status': 'PENDING', 'rank': 2},
      <String, dynamic>{'status': 'PENDING', 'rank': 1, 'orderId': first.oid},
      <String, dynamic>{'status': 'DONE', 'rank': 0},
    ]);
    adapter = Counting(GLMongoAdapter(db));
    client = GraphLinkDataClient(adapter);
  });

  Future<Map<String, dynamic>> current() => stored(db, 'orders', {'_id': first});
  Future<int> count(String status) => db.collection('orders').count({'status': status});
  Matcher refused(String message) => throwsA(isA<GLDbException>().having((e) => e.message, 'message', contains(message)));

  test('updates one', () async {
    expect((await client.mutations.markPaid(id: first.oid, at: at)).modified, 1);
    expect((await current())['status'], 'PAID');
    expect((await current())['paidAt'], DateTime.parse(at));
    expect(await count('PAID'), 2);
  });

  test('updates every match with multi', () async {
    expect((await client.mutations.cancelAll(status: OrderStatus.new_)).matched, 2);
    expect(await count('CANCELLED'), 2);
  });

  test('edits an element of a list', () async {
    await client.mutations.setItemQty(id: first.oid, sku: 'b', qty: 9);
    expect([for (final item in (await current())['items'] as List) (item as Map)['qty']], [1, 9]);
  });

  test('pushes an input under its stored names', () async {
    await client.mutations.addItem(
        id: first.oid,
        item: const OrderItemInput(
            sku: 'c', qty: 3, addedAt: at, priority: Priority.high, note: ItemNoteInput(text: 'gift')));
    final items = (await current())['items'] as List;
    expect(items[2], {'s': 'c', 'qty': 3, 'addedAt': DateTime.parse(at), 'priority': 'HIGH', 'note': {'t': 'gift'}});
    expect((await client.queries.orderById(id: first.oid))?.items[2].note?.text, 'gift');
  });

  test('a dotted argument reads a renamed input field', () async {
    await client.mutations.setFirstItem(
        id: first.oid, item: const OrderItemInput(sku: 'z', qty: 7, addedAt: at, note: ItemNoteInput(text: 'n')));
    final items = (await current())['items'] as List;
    expect(items[0], {'s': 'z', 'qty': 7, 'addedAt': DateTime.parse(at), 'note': {'t': 'n'}});
    expect((await client.queries.orderById(id: first.oid))?.items[0].sku, 'z');
  });

  test('pushes every input of a list', () async {
    await client.mutations.addItems(id: first.oid, items: const [
      OrderItemInput(sku: 'c', qty: 3, addedAt: at),
      OrderItemInput(sku: 'd', qty: 4, addedAt: at),
    ]);
    final items = (await current())['items'] as List;
    expect(items, hasLength(4));
    expect(items[3], {'s': 'd', 'qty': 4, 'addedAt': DateTime.parse(at)});
  });

  test('runs a pipeline and upserts', () async {
    expect((await client.mutations.saveTotals(id: first.oid, total: 25.5)).upsertedId, isNull);
    expect((await current())['total'], 25.5);
    expect((await current())['paidAt'], isNotNull);
    final missing = ObjectId().oid;
    expect((await client.mutations.saveTotals(id: missing, total: 5.5)).upsertedId, missing);
    expect(await db.collection('orders').count(), 4);
  });

  test('leaves what a null argument names', () async {
    await client.mutations.rename(id: first.oid, status: OrderStatus.paid);
    expect((await current())['total'], 10.5);
    expect((await current())['status'], 'PAID');
  });

  test('refuses an update left empty', () async {
    await expectLater(client.mutations.rename(id: first.oid), refused('changes nothing'));
    await expectLater(client.mutations.recompute(id: first.oid), refused('changes nothing'));
    expect(adapter.sent, 0);
  });

  test('deletes one or every match', () async {
    expect((await client.mutations.purgeOne(status: OrderStatus.new_)).deleted, 1);
    expect(await count('NEW'), 1);
    expect((await client.mutations.purgeBefore(before: '2027-01-01T00:00:00Z')).deleted, 2);
  });

  test('refuses a filter left empty', () async {
    await expectLater(client.mutations.purgeBefore(), refused('the filter is empty'));
    await expectLater(client.mutations.cancelAll(), refused('the filter is empty'));
    expect(adapter.sent, 0);
    expect(await db.collection('orders').count(), 3);
  });

  test('deletes everything when the field allows an empty filter', () async {
    expect((await client.mutations.wipe()).deleted, 3);
  });

  test('returns the document after the change and resolves it', () async {
    final claimed = (await client.mutations.claimNext(worker: 'w1'))!;
    expect([claimed.rank, claimed.status, claimed.worker, claimed.order?.total], [1, JobStatus.running, 'w1', 10.5]);
  });

  test('returns the document before the change', () async {
    expect((await client.mutations.peekNext(worker: 'w1'))?.worker, isNull);
    expect((await client.mutations.peekNext(worker: 'w2'))?.worker, 'w1');
  });

  test('sorts by the keys in the order they are written', () async {
    expect([for (final job in await client.queries.jobsByState()) job.rank], [1, 2, 0]);
    expect((await client.mutations.reserveNext(worker: 'w1'))?.rank, 1);
  });

  test('removes and returns the document', () async {
    expect((await client.mutations.takeJob(status: JobStatus.done))?.status, JobStatus.done);
    expect(await client.mutations.takeJob(status: JobStatus.done), isNull);
    expect(await db.collection('jobs').count(), 2);
  });

  test('a literal null in a native set clears the field', () async {
    final job = await stored(db, 'jobs', {'rank': 1});
    await db.collection('jobs').updateOne({'_id': job['_id']}, {r'$set': {'worker': 'w1'}});
    await client.mutations.unassign(id: (job['_id'] as ObjectId).oid, status: JobStatus.done);
    final after = await stored(db, 'jobs', {'_id': job['_id']});
    expect(after.containsKey('worker'), isTrue);
    expect(after['worker'], isNull);
    expect(after['status'], 'DONE');
  });

  test('a number literal on a scalar stored as a number is stored in its declared type', () async {
    final timers = db.collection('timers');
    await timers.insertOne({});
    await client.mutations.resetDeadlines();
    expect(await timers.count({'deadline': {r'$type': 'long'}}), 1);
    expect((await stored(db, 'timers', {}))['deadline'].toString(), '86400000');
  });

  test('a native delete with a literal null deletes only the matching documents', () async {
    await db.collection('orders').updateOne({'_id': first}, {r'$set': {'paidAt': DateTime.parse(at)}});
    expect((await client.mutations.purgeUnpaid(status: OrderStatus.new_)).deleted, 1);
    expect((await current())['status'], 'NEW');
    expect(await db.collection('orders').count(), 2);
  });

  test('arguments named like generated code are passed as given by a write', () async {
    expect((await client.mutations.docUpdate(document: 'nobody')).matched, 0);
    expect((await client.mutations.docDelete(document: 'nobody')).deleted, 0);
    expect(await client.mutations.docModify(document: 'nobody'), isNull);
    expect((await client.mutations.docUpsert(document: 'nobody', decoded: 'someone')).upsertedId, isNotNull);
  });
}
