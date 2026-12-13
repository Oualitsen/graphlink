import { afterAll, beforeEach, describe, expect, test } from 'vitest';
import { Double, Int32, Long, MongoError } from 'mongodb';
import { GLMongoAdapter } from '../lib/clients/aggregate/adapters/gl-mongo-adapter.js';
import { GraphLinkDataClient } from '../lib/clients/aggregate/client/graph-link-data-client.js';
import { GlByCustomerSortField } from '../lib/clients/aggregate/enums/gl-by-customer-sort-field.js';
import { GlSortDirection } from '../lib/clients/aggregate/enums/gl-sort-direction.js';
import { GLByCustomerOptions } from '../lib/clients/aggregate/inputs/glby-customer-options.js';
import { GLPartHourOptions } from '../lib/clients/aggregate/inputs/glpart-hour-options.js';
import { GLTruncMonthOptions } from '../lib/clients/aggregate/inputs/gltrunc-month-options.js';
import type { ByCustomer } from '../lib/clients/aggregate/types/by-customer.js';
import { connect } from './mongo.js';

const { mongo, database } = connect('graphlink_ts_aggregate_hardening');
const queries = new GraphLinkDataClient(new GLMongoAdapter(database)).queries;
const sales = database.collection('sales');

beforeEach(() => database.dropDatabase());
afterAll(() => mongo.close());

function sale(customer: string | null, amount: unknown, units: unknown, placedAt: string) {
  const at = new Date(placedAt);
  return {
    customerId: customer, channel: 'WEB', amount, units, placedAt: at, day: placedAt.substring(0, 10),
    stamp: Long.fromNumber(at.getTime()), seconds: Long.fromNumber(Math.floor(at.getTime() / 1000)), shipping: { city: 'Paris' },
  };
}

const threeCustomers = () => sales.insertMany([
  sale('c1', new Double(10), 1, '2026-01-10T10:00:00Z'), sale('c1', new Double(20), 1, '2026-01-11T10:00:00Z'),
  sale('c2', new Double(5), 1, '2026-01-12T10:00:00Z'), sale('c3', new Double(100), 1, '2026-01-13T10:00:00Z')]);

const fiftyCustomers = () => sales.insertMany(Array.from({ length: 50 }, (_, i) => sale(`c${i}`, new Double(1), 1, '2026-01-10T10:00:00Z')));

const customers = (rows: ByCustomer[]) => rows.map((r) => r.customerId ?? null);

async function refused(promise: Promise<unknown>): Promise<void> {
  const error = await promise.then(() => null, (e: unknown) => e);
  expect(error, 'expected a refusal').toBeInstanceOf(Error);
  expect(error, String(error)).not.toBeInstanceOf(MongoError);
}

describe('edge cases of declared aggregations', () => {
  test('a limit of zero returns no row', async () => {
    await threeCustomers();
    expect(await queries.byCustomer(null, null, new GLByCustomerOptions().limit(0))).toHaveLength(0);
  });

  test('a negative limit or skip is refused before the database', async () => {
    await threeCustomers();
    await refused(queries.byCustomer(null, null, new GLByCustomerOptions().limit(-1)));
    await refused(queries.byCustomer(null, null, new GLByCustomerOptions().skip(-1)));
  });

  test('pages without a sort cover every group once', async () => {
    await fiftyCustomers();
    const seen = new Set<string | null>();
    for (let page = 0; page < 10; page++) {
      customers(await queries.byCustomer(null, null, new GLByCustomerOptions().skip(page * 5).limit(5))).forEach((c) => seen.add(c));
    }
    expect(seen.size).toBe(50);
  });

  test('pages sorted on equal values cover every group once', async () => {
    await fiftyCustomers();
    const seen = new Set<string | null>();
    for (let page = 0; page < 10; page++) {
      customers(await queries.byCustomer(null, null, new GLByCustomerOptions()
        .sort(GlByCustomerSortField.Orders, GlSortDirection.Desc).skip(page * 5).limit(5))).forEach((c) => seen.add(c));
    }
    expect(seen.size).toBe(50);
  });

  test('combines having conditions', async () => {
    await threeCustomers();
    const byName = () => new GLByCustomerOptions().sort(GlByCustomerSortField.CustomerId, GlSortDirection.Asc);
    expect(customers(await queries.byCustomer(null, { or: [{ orders: 2 }, { total: { gt: 50 } }] }, byName()))).toEqual(['c1', 'c3']);
    expect(customers(await queries.byCustomer(null, { not: { orders: 2 } }, byName()))).toEqual(['c2', 'c3']);
    expect(customers(await queries.byCustomer(null, {}, byName()))).toEqual(['c1', 'c2', 'c3']);
    expect(customers(await queries.byCustomer(null, { orders: {} }, byName()))).toEqual(['c1', 'c2', 'c3']);
  });

  test('reads amounts stored as integers', async () => {
    await sales.insertMany([sale('c1', new Int32(10), 1, '2026-01-10T10:00:00Z'), sale('c1', Long.fromNumber(20), 1, '2026-01-11T10:00:00Z')]);
    const [c1] = await queries.byCustomer();
    expect([c1.total, c1.smallest, c1.largest, c1.average]).toEqual([30, 10, 20, 15]);
  });

  test('sums an integer field stored with mixed number types', async () => {
    await sales.insertMany([sale('c1', new Double(1), new Int32(1), '2026-01-10T10:00:00Z'),
      sale('c1', new Double(1), new Double(2), '2026-01-11T10:00:00Z'), sale('c1', new Double(1), Long.fromNumber(3), '2026-01-12T10:00:00Z')]);
    expect((await queries.byCustomer())[0].units).toBe(6);
  });

  test('sums beyond the int range', async () => {
    await sales.insertMany([sale('c1', new Double(1), new Int32(2147483647), '2026-01-10T10:00:00Z'),
      sale('c1', new Double(1), new Int32(2147483647), '2026-01-11T10:00:00Z')]);
    expect((await queries.byCustomer())[0].units).toBe(2 * 2147483647);
  });

  test('totals over missing amounts are zero and null', async () => {
    await sales.insertOne({ customerId: 'c1', channel: 'WEB', units: 1, placedAt: new Date(0), shipping: { city: 'Paris' } });
    const totals = await queries.totals();
    expect([totals.orders, totals.total, totals.average ?? null, totals.largest ?? null]).toEqual([1, 0, null, null]);
  });

  test('accepts a fixed offset as the time zone', async () => {
    await sales.insertOne(sale('c1', new Double(1), 1, '2026-01-31T23:30:00Z'));
    expect((await queries.truncMonth(null, new GLTruncMonthOptions().timezone('+05:30')))[0].start).toBe('2026-01-31T18:30:00Z');
    expect((await queries.partHour(null, new GLPartHourOptions().timezone('+05:30')))[0].value).toBe(5);
  });

  test('keeps the start of a month across a daylight saving change', async () => {
    await sales.insertMany([sale('c1', new Double(1), 1, '2026-03-31T10:00:00Z'), sale('c1', new Double(1), 1, '2026-11-02T10:00:00Z')]);
    const starts = (await queries.truncMonth(null, new GLTruncMonthOptions().timezone('America/New_York'))).map((r) => r.start).sort();
    expect(starts).toEqual(['2026-03-01T05:00:00Z', '2026-11-01T04:00:00Z']);
  });

  test('an empty time zone is refused before the database', async () => {
    await sales.insertOne(sale('c1', new Double(1), 1, '2026-01-31T23:30:00Z'));
    await refused(queries.truncMonth(null, new GLTruncMonthOptions().timezone('')));
  });
});
