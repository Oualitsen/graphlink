import { afterAll, beforeEach, describe, expect, test } from 'vitest';
import { ObjectId } from 'mongodb';
import { GLMongoAdapter } from '../lib/clients/complex/adapters/gl-mongo-adapter.js';
import { GraphLinkDataClient } from '../lib/clients/complex/client/graph-link-data-client.js';
import { GlBookingSortField } from '../lib/clients/complex/enums/gl-booking-sort-field.js';
import { GlPopFrom } from '../lib/clients/complex/enums/gl-pop-from.js';
import { GlSortDirection } from '../lib/clients/complex/enums/gl-sort-direction.js';
import type { BookingInput } from '../lib/clients/complex/inputs/booking-input.js';
import { GLFindBookingsOptions } from '../lib/clients/complex/inputs/glfind-bookings-options.js';
import type { NurseInput } from '../lib/clients/complex/inputs/nurse-input.js';
import type { StayInput } from '../lib/clients/complex/inputs/stay-input.js';
import { connect } from './mongo.js';

const { mongo, database } = connect('graphlink_ts_columns');
const client = new GraphLinkDataClient(new GLMongoAdapter(database));
beforeEach(() => database.dropDatabase().then(() => undefined));
afterAll(() => mongo.close());

const booking = (label: string, code: string, floor: number | null, bed: number | null, nurse: NurseInput | null): BookingInput =>
  ({ label, ward: { code, floor, bed: bed == null ? null : { number: bed } }, nurse });
const stored = async (id: string) => (await database.collection('bookings').findOne({ _id: new ObjectId(id) }))!;
const found = async (id: string) => (await client.queries.findBookings({ id }))[0];
const rooms = async (id: string) => (await found(id)).stays!.map((stay) => stay.room);

describe('fields stored as columns, against MongoDB', () => {
  test('insert writes the columns of the parent', async () => {
    const document = await stored(await client.mutations.createBooking(booking('a', 'W1', 2, 7, { name: 'Ann', shift: 'night' })));
    expect(document).toMatchObject({ ward_c: 'W1', ward_floor: 2, ward_bed_number: 7, rn_name: 'Ann', rn_shift: 'night' });
    expect('ward' in document).toBe(false);
    expect('nurse' in document).toBe(false);
  });

  test('an absent optional object writes nothing', async () => {
    const id = await client.mutations.createBooking(booking('a', 'W1', null, null, null));
    const document = await stored(id);
    expect(Object.keys(document).some((key) => key.startsWith('rn_'))).toBe(false);
    expect('ward_bed_number' in document).toBe(false);
    const read = await found(id);
    expect(read.nurse).toBeNull();
    expect(read.ward.bed).toBeNull();
    expect(read.ward.code).toBe('W1');
  });

  test('reads the columns back', async () => {
    const read = await found(await client.mutations.createBooking(booking('a', 'W1', 2, 7, { name: 'Ann' })));
    expect(read.ward.floor).toBe(2);
    expect(read.ward.bed?.number).toBe(7);
    expect(read.nurse?.name).toBe('Ann');
    expect(read.nurse?.shift).toBeNull();
  });

  test('filters on the columns', async () => {
    await client.mutations.createBooking(booking('a', 'W1', 2, 7, { name: 'Ann' }));
    await client.mutations.createBooking(booking('b', 'W2', 3, 8, null));
    expect(await client.queries.findBookings({ ward: { code: 'W2' } })).toHaveLength(1);
    expect((await client.queries.findBookings({ nurse: { name: 'Ann' } }))[0].label).toBe('a');
    expect((await client.queries.findBookings({ ward: { bed: { number: 8 } } }))[0].label).toBe('b');
  });

  test('patches the columns', async () => {
    const id = await client.mutations.createBooking(booking('a', 'W1', 2, 7, null));
    await client.mutations.updateBookings({ id }, { ward: { floor: 5, bed: { number: 9 } }, nurse: { name: 'Joy', shift: 'day' } });
    expect(await stored(id)).toMatchObject({ ward_floor: 5, ward_bed_number: 9, rn_shift: 'day', ward_c: 'W1' });
  });

  test('replaces the columns', async () => {
    const id = await client.mutations.createBooking(booking('a', 'W1', 2, 7, { name: 'Ann', shift: 'night' }));
    await client.mutations.replaceBookings({ id }, { ward: { code: 'W9' }, nurse: { name: 'Joy' } });
    const document = await stored(id);
    expect(document).toMatchObject({ ward_c: 'W9', rn_name: 'Joy' });
    for (const key of ['ward_floor', 'ward_bed_number', 'rn_shift']) expect(key in document).toBe(false);
    const read = await found(id);
    expect(read.ward.bed).toBeNull();
    expect(read.nurse?.name).toBe('Joy');
  });

  test('unsets the columns', async () => {
    const id = await client.mutations.createBooking(booking('a', 'W1', 2, 7, { name: 'Ann', shift: 'night' }));
    await client.mutations.updateBookings({ id }, { nurseUpdate: { unset: true } });
    const document = await stored(id);
    expect('rn_name' in document).toBe(false);
    expect('rn_shift' in document).toBe(false);
    expect(document.ward_c).toBe('W1');
    expect((await found(id)).nurse).toBeNull();
  });

  test('sets, empties and unsets a list of embedded documents', async () => {
    const id = await client.mutations.createBooking(booking('a', 'W1', 2, 7, null));
    await client.mutations.replaceBookings({ id }, { stays: [{ room: '1', nights: 2 }, { room: '2' }] });
    expect((await found(id)).stays).toHaveLength(2);
    await client.mutations.replaceBookings({ id }, { stays: [] });
    expect((await found(id)).stays).toEqual([]);
    expect('stays' in (await stored(id))).toBe(true);
    await client.mutations.updateBookings({ id }, { staysUpdate: { unset: true } });
    expect('stays' in (await stored(id))).toBe(false);
    expect((await found(id)).stays).toBeNull();
  });

  test('changes a list of embedded documents element by element', async () => {
    const id = await client.mutations.createBooking(booking('a', 'W1', 2, 7, null));
    const two: StayInput = { room: '2' };
    await client.mutations.updateBookings({ id }, { staysUpdate: { push: { room: '1', nights: 2 } } });
    await client.mutations.updateBookings({ id }, { staysUpdate: { pushAll: [two, { room: '3', nights: 1 }] } });
    expect(await rooms(id)).toEqual(['1', '2', '3']);
    await client.mutations.updateBookings({ id }, { staysUpdate: { pop: GlPopFrom.First } });
    expect(await rooms(id)).toEqual(['2', '3']);
    await client.mutations.updateBookings({ id }, { staysUpdate: { pull: { nights: 1 } } });
    expect(await rooms(id)).toEqual(['2']);
    await client.mutations.updateBookings({ id }, { staysUpdate: { pullAll: [two] } });
    expect(await rooms(id)).toEqual([]);
  });

  test('sorts on the columns', async () => {
    await client.mutations.createBooking(booking('a', 'W2', 1, null, null));
    await client.mutations.createBooking(booking('b', 'W1', 1, null, null));
    const sorted = await client.queries.findBookings(null, new GLFindBookingsOptions().sort(GlBookingSortField.WardCode, GlSortDirection.Asc));
    expect(sorted.map((b) => b.label)).toEqual(['b', 'a']);
  });
});
