import { afterAll, beforeEach, describe, expect, test } from 'vitest';
import { Int32, ObjectId } from 'mongodb';
import { GLMongoAdapter } from '../lib/clients/aggregate/adapters/gl-mongo-adapter.js';
import { GraphLinkDataClient } from '../lib/clients/aggregate/client/graph-link-data-client.js';
import { Channel } from '../lib/clients/aggregate/enums/channel.js';
import { GlByCustomerSortField } from '../lib/clients/aggregate/enums/gl-by-customer-sort-field.js';
import { GlSortDirection } from '../lib/clients/aggregate/enums/gl-sort-direction.js';
import { GLByCustomerOptions } from '../lib/clients/aggregate/inputs/glby-customer-options.js';
import { GLTruncMonthOptions } from '../lib/clients/aggregate/inputs/gltrunc-month-options.js';
import { GLPartMonthOptions } from '../lib/clients/aggregate/inputs/glpart-month-options.js';
import { connect } from './mongo.js';

const { mongo, database } = connect('graphlink_ts_aggregate');
const client = new GraphLinkDataClient(new GLMongoAdapter(database));

const millis = (iso: string) => new Date(iso).getTime();
const seconds = (iso: string) => Math.floor(new Date(iso).getTime() / 1000);
const instant = (iso: string) => iso;

interface Seed {
  customer?: string | null;
  channel: string;
  amount: number;
  units: number;
  placedAt: string;
  note?: string | null;
  city: string;
  billing?: Record<string, unknown> | null;
}

function sale(seed: Seed) {
  return {
    _id: new ObjectId(),
    ...(seed.customer === undefined ? {} : { customerId: seed.customer }),
    channel: seed.channel,
    amount: seed.amount,
    units: seed.units,
    placedAt: new Date(seed.placedAt),
    day: seed.placedAt.substring(0, 10),
    stamp: millis(seed.placedAt),
    seconds: seconds(seed.placedAt),
    ...(seed.note === undefined ? {} : { note: seed.note }),
    shipping: { city: seed.city },
    ...(seed.billing === undefined ? {} : { billing: seed.billing }),
  };
}

const seed = () =>
  database.collection('sales').insertMany([
    sale({ customer: 'c1', channel: 'WEB', amount: 10, units: 1, placedAt: '2026-01-31T23:30:00Z', note: 'a', city: 'Paris', billing: { city: 'Lyon', zip: '69000' } }),
    sale({ customer: 'c1', channel: 'SHOP', amount: 20, units: 2, placedAt: '2026-02-10T12:00:00Z', note: 'a', city: 'Paris', billing: null }),
    sale({ customer: 'c1', channel: 'WEB', amount: 30, units: 3, placedAt: '2026-03-31T22:30:00Z', note: null, city: 'Lyon' }),
    sale({ customer: 'c2', channel: 'WEB', amount: 5, units: 1, placedAt: '2026-03-15T08:15:00Z', city: 'Paris', billing: { city: 'Nice' } }),
    sale({ channel: 'SHOP', amount: 100, units: 5, placedAt: '2027-01-01T00:30:00Z', note: 'b', city: 'Lyon' }),
    sale({ customer: null, channel: 'WEB', amount: 1, units: 1, placedAt: '2026-06-15T12:00:00Z', note: 'b', city: 'Paris' }),
  ]);

const counts = <T>(rows: T[], key: (row: T) => string | number | null, count: (row: T) => number) =>
  Object.fromEntries(rows.map((row) => [String(key(row)), count(row)]));

beforeEach(async () => {
  await database.dropDatabase();
});
afterAll(() => mongo.close());

describe('grouping', () => {
  beforeEach(seed);

  test('computes every function per customer, with a null group for missing and null keys', async () => {
    const rows = new Map((await client.queries.byCustomer()).map((row) => [row.customerId, row]));
    expect([...rows.keys()].sort()).toEqual(['c1', 'c2', null]);
    const c1 = rows.get('c1')!;
    expect([c1.orders, c1.total, c1.average, c1.smallest, c1.largest, c1.units, c1.channels]).toEqual([3, 60, 20, 10, 30, 6, 2]);
    expect(c1.spreadPop).toBeCloseTo(8.1649658, 6);
    expect(c1.spreadSamp).toBeCloseTo(10, 9);
    expect(c1.last).toBe(instant('2026-03-31T22:30:00Z'));
    const c2 = rows.get('c2')!;
    expect([c2.orders, c2.total, c2.spreadPop, c2.spreadSamp]).toEqual([1, 5, 0, null]);
    const none = rows.get(null)!;
    expect([none.orders, none.total, none.average, none.units, none.channels]).toEqual([2, 101, 50.5, 6, 2]);
  });

  test('filters before and after the grouping, sorts, skips and limits', async () => {
    const web = await client.queries.byCustomer({ channel: Channel.Web });
    expect(counts(web, (r) => r.customerId, (r) => r.orders)).toEqual({ c1: 2, c2: 1, null: 1 });

    const big = await client.queries.byCustomer(null, { total: { gt: 50 } });
    expect(big.map((row) => String(row.customerId)).sort()).toEqual(['c1', 'null']);
    expect(await client.queries.byCustomer(null, { orders: 3 })).toHaveLength(1);

    const sorted = await client.queries.byCustomer(null, null, new GLByCustomerOptions().sort(GlByCustomerSortField.Total, GlSortDirection.Desc));
    expect(sorted.map((row) => row.total)).toEqual([101, 60, 5]);
    const page = await client.queries.byCustomer(null, null,
      new GLByCustomerOptions().sort(GlByCustomerSortField.Total, GlSortDirection.Desc).skip(1).limit(1));
    expect(page.map((row) => row.total)).toEqual([60]);
  });

  test('groups by a path into an embedded object, and by several keys', async () => {
    expect(counts(await client.queries.byCity(), (r) => `${r.city}/${r.billingZip}`, (r) => r.orders)).toEqual({
      'Paris/69000': 1, 'Paris/null': 3, 'Lyon/null': 2,
    });
    expect(counts(await client.queries.byChannelAndCustomer(), (r) => `${r.channel}/${r.customerId}`, (r) => r.orders)).toEqual({
      'WEB/c1': 2, 'SHOP/c1': 1, 'WEB/c2': 1, 'SHOP/null': 1, 'WEB/null': 1,
    });
  });

  test('counts and collects what has a value, whether missing or null', async () => {
    const stats = await client.queries.noteStats();
    expect([stats.withNote, stats.notes]).toEqual([4, 2]);
    expect([...stats.all].sort()).toEqual(['a', 'a', 'b', 'b']);
    expect([...stats.distinct].sort()).toEqual(['a', 'b']);
  });

  test('keeps missing and null values in one group', async () => {
    expect(counts(await client.queries.byNote(), (r) => r.note, (r) => r.orders)).toEqual({ a: 2, b: 2, null: 2 });
  });

  test('totals of every document are one row', async () => {
    const totals = await client.queries.totals();
    expect([totals.orders, totals.total, totals.average, totals.largest]).toEqual([6, 166, 166 / 6, 100]);
    expect([...totals.customers].sort()).toEqual(['c1', 'c2']);
  });
});

describe('nothing matches', () => {
  test('a single row is zeros, empty lists and nulls', async () => {
    const totals = await client.queries.totals();
    expect([totals.orders, totals.total, totals.average, totals.largest, totals.customers]).toEqual([0, 0, null, null, []]);
    const stats = await client.queries.noteStats();
    expect([stats.withNote, stats.notes, stats.all, stats.distinct]).toEqual([0, 0, [], []]);
  });

  test('grouped results are empty lists', async () => {
    expect(await client.queries.byCustomer()).toEqual([]);
    await seed();
    expect(await client.queries.byCustomer({ customerId: 'nobody' })).toEqual([]);
  });
});

describe('dates', () => {
  beforeEach(seed);

  test('truncates to every unit, in UTC', async () => {
    const at = (iso: string) => instant(iso);
    expect(counts(await client.queries.truncYear(), (r) => r.start, (r) => r.orders)).toEqual({
      [at('2026-01-01T00:00:00Z')]: 5, [at('2027-01-01T00:00:00Z')]: 1,
    });
    expect(counts(await client.queries.truncQuarter(), (r) => r.start, (r) => r.orders)).toEqual({
      [at('2026-01-01T00:00:00Z')]: 4, [at('2026-04-01T00:00:00Z')]: 1, [at('2027-01-01T00:00:00Z')]: 1,
    });
    expect(counts(await client.queries.truncMonth(), (r) => r.start, (r) => r.orders)).toEqual({
      [at('2026-01-01T00:00:00Z')]: 1, [at('2026-02-01T00:00:00Z')]: 1, [at('2026-03-01T00:00:00Z')]: 2,
      [at('2026-06-01T00:00:00Z')]: 1, [at('2027-01-01T00:00:00Z')]: 1,
    });
    expect(counts(await client.queries.truncWeek(), (r) => r.start, (r) => r.orders)).toEqual({
      [at('2026-01-26T00:00:00Z')]: 1, [at('2026-02-09T00:00:00Z')]: 1, [at('2026-03-30T00:00:00Z')]: 1,
      [at('2026-03-09T00:00:00Z')]: 1, [at('2026-06-15T00:00:00Z')]: 1, [at('2026-12-28T00:00:00Z')]: 1,
    });
    expect(await client.queries.truncDay()).toHaveLength(6);
    expect(await client.queries.truncHour()).toHaveLength(6);
    expect(await client.queries.truncMinute()).toHaveLength(6);
  });

  test('cuts the parts of a date', async () => {
    const part = async (rows: Promise<{ value: number; orders: number }[]>) => counts(await rows, (r) => r.value, (r) => r.orders);
    expect(await part(client.queries.partYear())).toEqual({ 2026: 5, 2027: 1 });
    expect(await part(client.queries.partIsoWeekYear())).toEqual({ 2026: 6 });
    expect(await part(client.queries.partIsoWeek())).toEqual({ 5: 1, 7: 1, 14: 1, 11: 1, 25: 1, 53: 1 });
    expect(await part(client.queries.partQuarter())).toEqual({ 1: 5, 2: 1 });
    expect(await part(client.queries.partMonth())).toEqual({ 1: 2, 2: 1, 3: 2, 6: 1 });
    expect(await part(client.queries.partDayOfMonth())).toEqual({ 31: 2, 10: 1, 15: 2, 1: 1 });
    expect((await client.queries.partDayOfWeek()).every((r) => r.value >= 1 && r.value <= 7)).toBe(true);
    expect(await client.queries.partDayOfYear()).toHaveLength(6);
    expect(await part(client.queries.partHour())).toEqual({ 23: 1, 12: 2, 22: 1, 8: 1, 0: 1 });
  });

  test('cuts a Date, and a long that holds milliseconds or seconds, written back as stored', async () => {
    expect(counts(await client.queries.byDay(), (r) => r.start, (r) => r.orders)).toEqual({
      '2026-01-01': 1, '2026-02-01': 1, '2026-03-01': 2, '2026-06-01': 1, '2027-01-01': 1,
    });
    expect((await client.queries.byStamp()).every((r) => r.start % 86400000 === 0)).toBe(true);
    const bySeconds = await client.queries.bySeconds();
    expect(bySeconds.every((r) => r.start % 86400 === 0)).toBe(true);
    expect(new Set(bySeconds.map((r) => r.month))).toEqual(new Set([1, 2, 3, 6]));
  });

  test('cuts in the time zone of the options', async () => {
    const at = (iso: string) => instant(iso);
    const months = await client.queries.truncMonth(null, new GLTruncMonthOptions().timezone('Europe/Paris'));
    expect(counts(months, (r) => r.start, (r) => r.orders)).toEqual({
      [at('2026-01-31T23:00:00Z')]: 2, [at('2026-02-28T23:00:00Z')]: 1, [at('2026-03-31T22:00:00Z')]: 1,
      [at('2026-05-31T22:00:00Z')]: 1, [at('2026-12-31T23:00:00Z')]: 1,
    });
    const parts = await client.queries.partMonth(null, new GLPartMonthOptions().timezone('Europe/Paris'));
    expect(counts(parts, (r) => r.value, (r) => r.orders)).toEqual({ 2: 2, 3: 1, 4: 1, 6: 1, 1: 1 });
    await expect(client.queries.truncMonth(null, new GLTruncMonthOptions().timezone('Not/AZone'))).rejects.toThrow();
  });
});

describe('numbers', () => {
  test('a number scalar is stored in its declared type', async () => {
    await database.collection('sales').insertOne(sale({ customer: 'c1', channel: 'WEB', amount: 10, units: 1, placedAt: '2026-01-31T23:30:00Z', city: 'Paris' }));
    await client.mutations.retimeSales({ customerId: 'c1' }, { stamp: 86400000, seconds: 86400 });
    const types = await database.collection('sales').findOne({}, { projection: { stamp: { $type: '$stamp' }, seconds: { $type: '$seconds' } } });
    expect([types!.stamp, types!.seconds]).toEqual(['long', 'long']);
  });

  test('cuts a day from an epoch stored as int32', async () => {
    const document = sale({ customer: 'c1', channel: 'WEB', amount: 10, units: 1, placedAt: '1970-01-02T10:00:00Z', city: 'Paris' });
    await database.collection('sales').insertOne({ ...document, stamp: new Int32(122400000), seconds: new Int32(122400) });
    expect((await client.queries.byStamp()).map((r) => r.start)).toEqual([86400000]);
    expect((await client.queries.bySeconds()).map((r) => [r.start, r.month])).toEqual([[86400, 1]]);
  });
});
