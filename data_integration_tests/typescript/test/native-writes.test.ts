import { afterAll, beforeEach, describe, expect, test } from 'vitest';
import { ObjectId } from 'mongodb';
import { GLMongoAdapter } from '../lib/clients/nativew/adapters/gl-mongo-adapter.js';
import { GraphLinkDataClient } from '../lib/clients/nativew/client/graph-link-data-client.js';
import { JobStatus } from '../lib/clients/nativew/enums/job-status.js';
import { OrderStatus } from '../lib/clients/nativew/enums/order-status.js';
import { Priority } from '../lib/clients/nativew/enums/priority.js';
import type { OrderItemInput } from '../lib/clients/nativew/inputs/order-item-input.js';
import { connect } from './mongo.js';

const AT = '2026-04-01T10:00:00Z';
const { mongo, database } = connect('graphlink_ts_native_writes');
const adapter = new GLMongoAdapter(database);
let sent = 0;
const client = new GraphLinkDataClient({ execute: (command) => (sent++, adapter.execute(command)) });
let first: ObjectId;

const order = (_id: ObjectId, status: string, createdAt: string) => ({
  _id, status, total: 10.5, createdAt: new Date(createdAt),
  items: [{ s: 'a', qty: 1, addedAt: new Date(createdAt) }, { s: 'b', qty: 2, addedAt: new Date(createdAt) }],
});
const orders = () => database.collection('orders');
const stored = async () => (await orders().findOne({ _id: first }))!;
const count = (status: string) => orders().countDocuments({ status });
const item = (sku: string, qty: number): OrderItemInput => ({ sku, qty, addedAt: AT });

beforeEach(async () => {
  await database.dropDatabase();
  first = new ObjectId();
  await orders().insertMany([
    order(first, 'NEW', '2026-01-01T00:00:00Z'),
    order(new ObjectId(), 'NEW', '2026-02-01T00:00:00Z'),
    order(new ObjectId(), 'PAID', '2026-03-01T00:00:00Z'),
  ]);
  await database.collection('jobs').insertMany([
    { status: 'PENDING', rank: 2 },
    { status: 'PENDING', rank: 1, orderId: first.toHexString() },
    { status: 'DONE', rank: 0 },
  ]);
  sent = 0;
});
afterAll(() => mongo.close());

describe('native writes against MongoDB', () => {
  test('updates one', async () => {
    expect((await client.mutations.markPaid(first.toHexString(), AT)).modified).toBe(1);
    expect((await stored())['status']).toBe('PAID');
    expect((await stored())['paidAt']).toEqual(new Date(AT));
    expect(await count('PAID')).toBe(2);
  });

  test('updates every match with multi', async () => {
    expect((await client.mutations.cancelAll(OrderStatus.New)).matched).toBe(2);
    expect(await count('CANCELLED')).toBe(2);
  });

  test('edits an element of a list', async () => {
    await client.mutations.setItemQty(first.toHexString(), 'b', 9);
    expect((await stored())['items'].map((i: { qty: number }) => i.qty)).toEqual([1, 9]);
  });

  test('pushes an input under its stored names', async () => {
    await client.mutations.addItem(first.toHexString(), {
      sku: 'c', qty: 3, addedAt: AT, priority: Priority.High, note: { text: 'gift' },
    });
    expect((await stored())['items'][2]).toEqual({ s: 'c', qty: 3, addedAt: new Date(AT), priority: 'HIGH', note: { t: 'gift' } });
    expect((await client.queries.orderById(first.toHexString()))?.items?.[2]?.note?.text).toBe('gift');
  });

  test('a dotted argument reads a renamed input field', async () => {
    await client.mutations.setFirstItem(first.toHexString(), { sku: 'z', qty: 7, addedAt: AT, note: { text: 'n' } });
    expect((await stored())['items'][0]).toEqual({ s: 'z', qty: 7, addedAt: new Date(AT), note: { t: 'n' } });
    expect((await client.queries.orderById(first.toHexString()))?.items?.[0]?.sku).toBe('z');
  });

  test('pushes every input of a list', async () => {
    await client.mutations.addItems(first.toHexString(), [item('c', 3), item('d', 4)]);
    const items = (await stored())['items'];
    expect(items).toHaveLength(4);
    expect(items[3]).toEqual({ s: 'd', qty: 4, addedAt: new Date(AT) });
  });

  test('runs a pipeline and upserts', async () => {
    expect((await client.mutations.saveTotals(first.toHexString(), 25.5)).upsertedId).toBeFalsy();
    expect((await stored())['total']).toBe(25.5);
    expect((await stored())['paidAt']).toBeTruthy();
    const missing = new ObjectId().toHexString();
    expect((await client.mutations.saveTotals(missing, 5.5)).upsertedId).toBe(missing);
    expect(await orders().countDocuments()).toBe(4);
  });

  test('leaves what a null argument names', async () => {
    await client.mutations.rename(first.toHexString(), null, OrderStatus.Paid);
    expect((await stored())['total']).toBe(10.5);
    expect((await stored())['status']).toBe('PAID');
  });

  test('refuses an update left empty', async () => {
    await expect(client.mutations.rename(first.toHexString(), null, null)).rejects.toThrow('changes nothing');
    await expect(client.mutations.recompute(first.toHexString(), null)).rejects.toThrow('changes nothing');
    expect(sent).toBe(0);
  });

  test('deletes one or every match', async () => {
    expect((await client.mutations.purgeOne(OrderStatus.New)).deleted).toBe(1);
    expect(await count('NEW')).toBe(1);
    expect((await client.mutations.purgeBefore('2027-01-01T00:00:00Z')).deleted).toBe(2);
  });

  test('refuses a filter left empty', async () => {
    await expect(client.mutations.purgeBefore(null)).rejects.toThrow('the filter is empty');
    await expect(client.mutations.cancelAll(null)).rejects.toThrow('the filter is empty');
    expect(sent).toBe(0);
    expect(await orders().countDocuments()).toBe(3);
  });

  test('deletes everything when the field allows an empty filter', async () => {
    expect((await client.mutations.wipe(null)).deleted).toBe(3);
  });

  test('returns the document after the change and resolves it', async () => {
    const claimed = (await client.mutations.claimNext('w1'))!;
    expect([claimed.rank, claimed.status, claimed.worker, claimed.order?.total]).toEqual([1, JobStatus.Running, 'w1', 10.5]);
  });

  test('returns the document before the change', async () => {
    expect((await client.mutations.peekNext('w1'))?.worker).toBeFalsy();
    expect((await client.mutations.peekNext('w2'))?.worker).toBe('w1');
  });

  test('sorts by the keys in the order they are written', async () => {
    expect((await client.queries.jobsByState()).map((job) => job.rank)).toEqual([1, 2, 0]);
    expect((await client.mutations.reserveNext('w1'))?.rank).toBe(1);
  });

  test('removes and returns the document', async () => {
    expect((await client.mutations.takeJob(JobStatus.Done))?.status).toBe(JobStatus.Done);
    expect(await client.mutations.takeJob(JobStatus.Done)).toBeNull();
    expect(await database.collection('jobs').countDocuments()).toBe(2);
  });

  test('a literal null in a native set clears the field', async () => {
    const job = (await database.collection('jobs').findOne({ rank: 1 }))!;
    await database.collection('jobs').updateOne({ _id: job['_id'] }, { $set: { worker: 'w1' } });
    await client.mutations.unassign(job['_id'].toHexString(), JobStatus.Done);
    const after = (await database.collection('jobs').findOne({ _id: job['_id'] }))!;
    expect(after['worker']).toBeNull();
    expect(after['status']).toBe('DONE');
  });

  test('a number literal on a scalar stored as a number is stored in its declared type', async () => {
    const timers = database.collection('timers');
    await timers.insertOne({});
    await client.mutations.resetDeadlines();
    expect(await timers.countDocuments({ deadline: { $type: 'long' } })).toBe(1);
    expect(Number((await timers.findOne({}))!['deadline'])).toBe(86400000);
  });

  test('a native delete with a literal null deletes only the matching documents', async () => {
    await orders().updateOne({ _id: first }, { $set: { paidAt: new Date(AT) } });
    expect((await client.mutations.purgeUnpaid(OrderStatus.New)).deleted).toBe(1);
    expect((await orders().findOne({ status: 'NEW' }))!['_id']).toEqual(first);
    expect(await orders().countDocuments()).toBe(2);
  });

  test('arguments named like generated code are passed as given by a write', async () => {
    expect((await client.mutations.docUpdate('nobody')).matched).toBe(0);
    expect((await client.mutations.docDelete('nobody')).deleted).toBe(0);
    expect(await client.mutations.docModify('nobody')).toBeNull();
    expect((await client.mutations.docUpsert('nobody', 'someone')).upsertedId).not.toBeNull();
  });
});
