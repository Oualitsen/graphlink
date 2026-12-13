import { afterAll, beforeEach, describe, expect, test } from 'vitest';
import { GLMongoAdapter } from '../lib/clients/complex/adapters/gl-mongo-adapter.js';
import { GraphLinkDataClient } from '../lib/clients/complex/client/graph-link-data-client.js';
import { OrderState } from '../lib/clients/complex/enums/order-state.js';
import type { LineFilter } from '../lib/clients/complex/inputs/line-filter.js';
import type { LinePatch } from '../lib/clients/complex/inputs/line-patch.js';
import type { OrderPatch } from '../lib/clients/complex/inputs/order-patch.js';
import { connect } from './mongo.js';

const { mongo, database } = connect('graphlink_ts_element_edits');
const client = new GraphLinkDataClient(new GLMongoAdapter(database));
afterAll(() => mongo.close());

let id = '';
const line = (sku: string, qty: number, price: string) => ({ sku, qty, price });
beforeEach(async () => {
  await database.dropDatabase();
  id = await client.mutations.createOrder({
    customerId: '65f100000000000000000001', createdAt: '2026-01-01T10:00:00Z', state: OrderState.Draft,
    lines: [line('A1', 1, '10.00'), line('B2', 5, '20.00'), line('A1', 3, '30.00')],
  });
});

const edit = (filter: LineFilter, patch: LinePatch): OrderPatch => ({ lines: { update: { filter, patch } } });
const update = (patch: OrderPatch) => client.mutations.updateOrders({ id }, patch);
const order = async () => (await database.collection('orders').findOne({}))!;
const quantities = async () => (await order()).lines.map((l: { qty: number }) => l.qty);

describe('element edits, against MongoDB', () => {
  test('changes one matching element', async () => {
    expect((await update(edit({ sku: 'B2' }, { qty: 9 }))).modified).toBe(1);
    expect(await quantities()).toEqual([1, 9, 3]);
  });

  test('changes every matching element', async () => {
    await update(edit({ sku: 'A1' }, { qty: 9 }));
    expect(await quantities()).toEqual([9, 5, 9]);
  });

  test('changes nothing when no element matches', async () => {
    const result = await update(edit({ sku: 'ZZ' }, { qty: 9 }));
    expect([result.matched, result.modified]).toEqual([1, 0]);
    expect(await quantities()).toEqual([1, 5, 3]);
  });

  test('changes every element', async () => {
    await update({ lines: { updateAll: { qty: 7 } } });
    expect(await quantities()).toEqual([7, 7, 7]);
  });

  test('changes the parent and its elements in one write', async () => {
    await update({ ...edit({ sku: 'B2' }, { qty: 2 }), state: OrderState.Paid });
    expect(await quantities()).toEqual([1, 2, 3]);
    expect((await order()).state).toBe('PAID');
  });

  test('increments an element', async () => {
    await update(edit({ sku: 'B2' }, { price: { inc: '1.50' } }));
    expect((await order()).lines.map((l: { price: { toString(): string } }) => l.price.toString())).toEqual(['10.00', '21.50', '30.00']);
  });

  test('the element filter takes operators and logic', async () => {
    await update(edit({ qty: { gt: 2 } }, { qty: 0 }));
    expect(await quantities()).toEqual([1, 0, 0]);
    await update(edit({ or: [{ sku: 'B2' }, { qty: 1 }] }, { qty: 8 }));
    expect(await quantities()).toEqual([8, 8, 0]);
  });

  test('findAndModify takes an element edit', async () => {
    const changed = await client.mutations.updateOrder({ id }, edit({ sku: 'B2' }, { qty: 6 }));
    expect(changed!.lines[1].qty).toBe(6);
  });

  test('edits nest and use stored names', async () => {
    const booking = await client.mutations.createBooking({ label: 'a', ward: { code: 'W1' } });
    await client.mutations.updateBookings({ id: booking }, {
      stays: [
        { room: 'r1', guests: [{ name: 'ann', age: 30 }, { name: 'bob', age: 40 }] },
        { room: 'r2', guests: [{ name: 'ann', age: 50 }] },
      ],
    });
    await client.mutations.updateBookings({ id: booking }, {
      stays: { update: { filter: { room: 'r1' }, patch: {
        guests: { update: { filter: { name: 'ann' }, patch: { name: 'amy', age: 31 } } },
      } } },
    });
    const stays = (await database.collection('bookings').findOne({}))!.stays;
    expect(stays.map((s: { guests: { n: string }[] }) => s.guests.map((g) => g.n))).toEqual([['amy', 'bob'], ['ann']]);
    expect(stays[0].guests[0]).toEqual({ n: 'amy', age: 31 });
    expect(stays[0].guests[1]).toEqual({ n: 'bob', age: 40 });
    expect(stays[1].guests[0]).toEqual({ n: 'ann', age: 50 });
  });

  test('an empty element filter is refused', async () => {
    await expect(update(edit({}, { qty: 9 }))).rejects.toThrow("element filter of 'lines' is empty");
    expect(await quantities()).toEqual([1, 5, 3]);
  });

  test('an empty element patch is refused', async () => {
    await expect(update(edit({ sku: 'A1' }, {}))).rejects.toThrow("element patch of 'lines' changes nothing");
    expect(await quantities()).toEqual([1, 5, 3]);
  });

  test('one operator per list', async () => {
    const changed = { filter: { sku: 'A1' }, patch: { qty: 9 } };
    await expect(update({ lines: { push: line('C3', 1, '1.00'), update: changed } })).rejects.toThrow("changes 'lines' twice");
    const both = { lines: [line('C3', 1, '1.00')], linesUpdate: { update: changed } } as unknown as OrderPatch;
    await expect(update(both)).rejects.toThrow("unknown member 'linesUpdate'");
    expect(await quantities()).toEqual([1, 5, 3]);
  });

  test('setOnInsert cannot change an element', async () => {
    await expect(update(edit({ sku: 'A1' }, { qty: { setOnInsert: 1 } }))).rejects.toThrow('setOnInsert cannot change an element');
    expect(await quantities()).toEqual([1, 5, 3]);
  });

  test('an element edit on an optional list skips a document without it', async () => {
    const baskets = database.collection('baskets');
    const stored = (sku: string, qty: number) => ({ sku, qty });
    await baskets.insertMany([
      { owner: 'o', status: 'NEW', lines: [stored('A1', 1), stored('B2', 2)] },
      { owner: 'o', status: 'NEW' },
      { owner: 'o', status: 'NEW', lines: null },
      { owner: 'o', status: 'NEW', lines: [stored('A1', 3)] },
    ] as never[]);
    const quantitiesOf = async () => (await baskets.find({}).toArray()).map((b) => b.lines?.map((l: { qty: number }) => l.qty) ?? null);

    const all = await client.mutations.updateBaskets({ owner: 'o' }, { status: 'DONE', lines: { updateAll: { qty: 7 } } });
    expect([all.matched, all.modified]).toEqual([2, 2]);
    expect(await quantitiesOf()).toEqual([[7, 7], null, null, [7]]);
    expect((await baskets.find({}).toArray()).map((b) => b.status)).toEqual(['DONE', 'NEW', 'NEW', 'DONE']);

    const some = await client.mutations.updateBaskets({ owner: 'o' }, { lines: { update: { filter: { sku: 'A1' }, patch: { qty: 1 } } } });
    expect([some.matched, some.modified]).toEqual([2, 2]);
    expect(await quantitiesOf()).toEqual([[1, 7], null, null, [1]]);
  });

  test('an upsert refuses an element edit', async () => {
    await expect(client.mutations.saveBaskets({ owner: 'o' }, { lines: { updateAll: { qty: 7 } } })).rejects.toThrow("saveBaskets: an element edit cannot be inserted; use an update for 'lines'");
    await expect(client.mutations.saveBaskets({ owner: 'o' }, { lines: { update: { filter: { sku: 'A1' }, patch: { qty: 1 } } } })).rejects.toThrow("saveBaskets: an element edit cannot be inserted; use an update for 'lines'");
    expect(await database.collection('baskets').countDocuments()).toBe(0);
  });
});
