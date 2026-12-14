import { afterAll, beforeEach, describe, expect, test } from 'vitest';
import { ObjectId } from 'mongodb';
import { GLMongoAdapter } from '../lib/clients/native/adapters/gl-mongo-adapter.js';
import { GLDbErrorKind, GLDbException } from '../lib/clients/native/client/graph-link-data.js';
import { GraphLinkDataClient } from '../lib/clients/native/client/graph-link-data-client.js';
import { OrderStatus } from '../lib/clients/native/enums/order-status.js';
import { connect } from './mongo.js';

const { mongo, database } = connect('graphlink_ts_native');
const client = new GraphLinkDataClient(new GLMongoAdapter(database));
let first: ObjectId;

const order = (_id: ObjectId, customerId: string, status: string, amount: number, paidAt: string | null) =>
  ({ _id, customerId, status, amount, paidAt: paidAt == null ? null : new Date(paidAt) });

beforeEach(async () => {
  await database.dropDatabase();
  first = new ObjectId();
  await database.collection('orders').insertMany([
    order(first, 'c1', 'PAID', 10.5, '2026-01-10T00:00:00Z'),
    order(new ObjectId(), 'c1', 'PAID', 30.5, '2026-03-10T00:00:00Z'),
    order(new ObjectId(), 'c1', 'NEW', 5.5, null),
    order(new ObjectId(), 'c2', 'SHIPPED', 7.5, '2026-02-10T00:00:00Z'),
  ]);
});
afterAll(() => mongo.close());

describe('native operations against MongoDB', () => {
  test('finds with arguments and drops an empty slot', async () => {
    expect((await client.queries.paidSince('c1', '2026-01-01T00:00:00Z')).map((o) => o.total)).toEqual([30.5, 10.5]);
    expect((await client.queries.paidSince('c1', '2026-02-01T00:00:00Z')).map((o) => o.total)).toEqual([30.5]);
    expect(await client.queries.paidSince('c1', null)).toHaveLength(3);
  });

  test('decodes a projected object type', async () => {
    expect((await client.queries.orderSummaries('c2')).map((o) => o.total)).toEqual([7.5]);
  });

  test('aggregates from a file', async () => {
    const revenue = await client.queries.revenueByCustomer('2026-01-01T00:00:00Z');
    expect(revenue).toHaveLength(2);
    expect(revenue[0]).toEqual({ customerId: 'c1', total: 41, orders: 2 });
    expect(await client.queries.revenueByCustomer('2026-03-01T00:00:00Z')).toHaveLength(1);
  });

  test('distinct returns enums', async () => {
    expect(new Set(await client.queries.usedStatuses())).toEqual(new Set([OrderStatus.New, OrderStatus.Paid, OrderStatus.Shipped]));
  });

  test('counts', async () => {
    expect(await client.queries.paidCount('2026-01-01T00:00:00Z')).toBe(3);
    expect(await client.queries.paidCount('2026-03-01T00:00:00Z')).toBe(1);
  });

  test('an ID argument is an ObjectId', async () => {
    expect((await client.queries.orderById(first.toHexString()))?.total).toBe(10.5);
    expect(await client.queries.orderById(new ObjectId().toHexString())).toBeNull();
  });

  test('a single result throws when there are many', async () => {
    await expect(client.queries.anyOrderOf('c1')).rejects.toThrow('more than one result');
    expect(await client.queries.anyOrderOf('c2')).not.toBeNull();
  });

  test('enum arguments and null filters', async () => {
    expect(await client.queries.ordersWithStatus(OrderStatus.Paid)).toHaveLength(2);
    expect(await client.queries.ordersWithStatus(null)).toHaveLength(4);
  });

  test('an empty pipeline stage is dropped', async () => {
    expect(await client.queries.paidOrNew([OrderStatus.Paid, OrderStatus.New])).toHaveLength(3);
    expect(await client.queries.paidOrNew(null)).toHaveLength(4);
  });

  test('a literal null in a native filter is kept', async () => {
    expect((await client.queries.unpaidOf('c1')).map((o) => o.total)).toEqual([5.5]);
    expect((await client.queries.unpaid()).map((o) => o.total)).toEqual([5.5]);
  });

  test('a native date literal in milliseconds runs', async () => {
    expect((await client.queries.paidFromFebruary()).map((o) => o.total).sort((a, b) => b - a)).toEqual([30.5, 7.5]);
  });

  test('a distinct value of the wrong type is DECODE', async () => {
    const cases = [['usedCustomers', 'customerId', 5], ['usedCustomers', 'customerId', null], ['usedStatuses', 'status', 5]] as const;
    for (const [query, field, bad] of cases) {
      const _id = new ObjectId();
      await database.collection('orders').insertOne({ ...order(_id, 'c9', 'PAID', 1, null), [field]: bad });
      const failure = await client.queries[query]().then(() => undefined, (error) => error);
      expect(failure).toBeInstanceOf(GLDbException);
      expect((failure as GLDbException).kind).toBe(GLDbErrorKind.DECODE);
      expect((failure as GLDbException).message).toContain(query);
      await database.collection('orders').deleteOne({ _id });
    }
  });

  test('a native command holds an integer literal beyond 32 bits', async () => {
    expect(await client.queries.smallOrderCount()).toBe(4);
  });

  test('arguments named like generated code are passed as given', async () => {
    expect((await client.queries.ordersOfCustomer('c1')).length).toBe(3);
    expect(await client.queries.countOfCustomer('c1')).toBe(3);
    expect(await client.queries.ordersMatching('c1', 'c2', 'zz')).toBe(4);
    expect((await client.queries.docList('c1')).length).toBe(3);
    expect((await client.queries.docFound('c1')).length).toBe(3);
    expect(await client.queries.docOne('c1')).not.toBeNull();
    expect(await client.queries.docCount('c1')).toBe(3);
    expect(await client.queries.docDistinct('c1')).toEqual(['c1']);
    expect((await client.queries.docAggregate('c1')).length).toBe(2);
  });
});
