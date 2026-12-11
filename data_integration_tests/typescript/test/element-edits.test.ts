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
  test('change every matching element', async () => {
    await update(edit({ sku: 'A1' }, { qty: 9 }));
    expect(await quantities()).toEqual([9, 5, 9]);
  });

  test('change nothing when no element matches', async () => {
    const result = await update(edit({ sku: 'ZZ' }, { qty: 9 }));
    expect([result.matched, result.modified]).toEqual([1, 0]);
  });

  test('change every element', async () => {
    await update({ lines: { updateAll: { qty: 7 } } });
    expect(await quantities()).toEqual([7, 7, 7]);
  });

  test('change the parent and increment an element in one write', async () => {
    await update({ ...edit({ sku: 'B2' }, { price: { inc: '1.50' } }), state: OrderState.Paid });
    const stored = await order();
    expect([stored.state, stored.lines[1].price.toString()]).toEqual(['PAID', '21.50']);
  });

  test('take operators and logic in the element filter', async () => {
    await update(edit({ or: [{ sku: 'B2' }, { qty: { gt: 2 } }] }, { qty: 0 }));
    expect(await quantities()).toEqual([1, 0, 0]);
  });

  test('work with findAndModify', async () => {
    const changed = await client.mutations.updateOrder({ id }, edit({ sku: 'B2' }, { qty: 6 }));
    expect(changed!.lines[1].qty).toBe(6);
  });

  test('nest, with stored names', async () => {
    const booking = await client.mutations.createBooking({ label: 'a', ward: { code: 'W1' } });
    await client.mutations.updateBookings({ id: booking }, {
      stays: [
        { room: 'r1', guests: [{ name: 'ann', age: 30 }, { name: 'bob', age: 40 }] },
        { room: 'r2', guests: [{ name: 'ann', age: 50 }] },
      ],
    });
    await client.mutations.updateBookings({ id: booking }, {
      stays: { update: { filter: { room: 'r1' }, patch: {
        guests: { update: { filter: { name: 'ann' }, patch: { name: 'amy' } } },
      } } },
    });
    const stays = (await database.collection('bookings').findOne({}))!.stays;
    expect(stays.map((s: { guests: { n: string }[] }) => s.guests.map((g) => g.n))).toEqual([['amy', 'bob'], ['ann']]);
  });

  test('are refused when they would change nothing or too much', async () => {
    const changed = { filter: { sku: 'A1' }, patch: { qty: 9 } };
    await expect(update(edit({}, { qty: 9 }))).rejects.toThrow("element filter of 'lines' is empty");
    await expect(update(edit({ sku: 'A1' }, {}))).rejects.toThrow("element patch of 'lines' changes nothing");
    await expect(update({ lines: { push: line('C3', 1, '1.00'), update: changed } })).rejects.toThrow("changes 'lines' twice");
    await expect(update(edit({ sku: 'A1' }, { qty: { setOnInsert: 1 } }))).rejects.toThrow('setOnInsert cannot change an element');
    expect(await quantities()).toEqual([1, 5, 3]);
  });
});
