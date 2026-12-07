import { afterAll, beforeEach, describe, expect, test } from 'vitest';
import { ObjectId } from 'mongodb';
import { GLMongoAdapter } from '../lib/clients/users/adapters/gl-mongo-adapter.js';
import { GraphLinkDataClient } from '../lib/clients/users/client/graph-link-data-client.js';
import { GlPopFrom } from '../lib/clients/users/enums/gl-pop-from.js';
import { GlSortDirection } from '../lib/clients/users/enums/gl-sort-direction.js';
import { GlUserSortField } from '../lib/clients/users/enums/gl-user-sort-field.js';
import { UserStatus } from '../lib/clients/users/enums/user-status.js';
import { GLPopUserOptions } from '../lib/clients/users/inputs/glpop-user-options.js';
import type { UserFilter } from '../lib/clients/users/inputs/user-filter.js';
import type { UserInput } from '../lib/clients/users/inputs/user-input.js';
import type { UserPatch } from '../lib/clients/users/inputs/user-patch.js';
import { connect, seed } from './mongo.js';

const BOB = '65f100000000000000000001';
const DATE = '2026-04-01T10:00:00Z';
const { mongo, database } = connect('graphlink_ts_writes');
const client = new GraphLinkDataClient(new GLMongoAdapter(database));
const users = database.collection('users');

beforeEach(async () => {
  await database.dropDatabase();
  await users.insertMany(seed().users);
});
afterAll(() => mongo.close());

const named = (name: string | null): UserFilter => ({ name });
const input = (name: string): UserInput => ({ name, status: UserStatus.Trial, tags: ['a'], createdAt: DATE });
const stored = async (name: string) => (await users.findOne({ user_name: name }))!;

describe('the writes of the generated TypeScript client against MongoDB', () => {
  test('creates one', async () => {
    const id = await client.mutations.createUser({ name: 'zed', status: UserStatus.Active, tags: [], address: { city: 'Nice' }, createdAt: DATE });
    const found = (await client.queries.findUser({ id }))!;
    expect(found.name).toBe('zed');
    expect(found.address?.city).toBe('Nice');
    const document = await stored('zed');
    expect(document._id).toBeInstanceOf(ObjectId);
    expect(document.createdAt).toBeInstanceOf(Date);
    expect('age' in document).toBe(false);
    expect('zip' in document.address).toBe(false);
  });

  test('creates many', async () => {
    const ids = await client.mutations.createUsers([input('x'), input('y')]);
    expect((await client.queries.findUser({ id: ids[1] }))?.name).toBe('y');
    expect(await client.mutations.createUsers([])).toEqual([]);
    expect(await client.queries.countUsers()).toBe(5);
  });

  test('updates many', async () => {
    const result = await client.mutations.banUsers({ ageFilter: { gte: 18 } }, {
      status: UserStatus.Banned,
      ageUpdate: { inc: 1 },
      tagsUpdate: { pushAll: ['x', 'y'] },
      createdAtUpdate: { max: '2027-01-01T00:00:00Z' },
      address: { zip: '1000' },
    });
    expect(result.matched).toBe(2);
    expect(result.modified).toBe(2);
    const bob = (await client.queries.findUser(named('bob')))!;
    expect(bob.age).toBe(26);
    expect(bob.status).toBe(UserStatus.Banned);
    expect(bob.tags).toEqual(['vip', 'x', 'y']);
    expect(bob.address?.city).toBe('Paris');
    expect(bob.address?.zip).toBe('1000');
    expect(bob.createdAt).toBe('2027-01-01T00:00:00Z');
  });

  test('removes from lists and unsets', async () => {
    await client.mutations.banUsers(named('bob'), { nameUpdate: { unset: true }, tagsUpdate: { pop: GlPopFrom.Last } });
    const bob = (await client.queries.findUser({ id: BOB }))!;
    expect(bob.name).toBeNull();
    expect(bob.tags).toEqual([]);
  });

  test('upserts', async () => {
    const patch: UserPatch = { status: UserStatus.Trial, createdAtUpdate: { setOnInsert: DATE }, tagsUpdate: { setOnInsert: ['new'] } };
    const inserted = await client.mutations.saveUser(named('zed'), patch);
    expect(inserted.matched).toBe(0);
    expect((await client.queries.findUser({ id: inserted.upsertedId }))?.name).toBe('zed');
    const matched = await client.mutations.saveUser(named('zed'), patch);
    expect(matched.matched).toBe(1);
    expect(matched.upsertedId).toBeNull();
  });

  test('deletes', async () => {
    expect((await client.mutations.deleteUsers(named('joe'))).deleted).toBe(1);
    expect(await client.queries.countUsers()).toBe(2);
  });

  test('updates and returns one', async () => {
    expect((await client.mutations.renameUser({ id: BOB }, { name: 'robert' }))?.name).toBe('robert');
    expect(await client.mutations.renameUser(named('nobody'), { name: 'x' })).toBeNull();
  });

  test('pops one in sort order', async () => {
    const popped = await client.mutations.popUser({ ageFilter: { gt: 0 } },
      new GLPopUserOptions().sort(GlUserSortField.Age, GlSortDirection.Desc));
    expect(popped?.name).toBe('ann');
    expect(await client.queries.countUsers()).toBe(2);
  });

  test('refuses to write without a filter', async () => {
    for (const filter of [{}, { name: null }, { and: [] }, { and: [{}] }, { or: [named('bob'), named(null)] }] as UserFilter[]) {
      await expect(client.mutations.deleteUsers(filter)).rejects.toThrow('matches every document');
    }
    expect(await client.queries.countUsers()).toBe(3);
  });

  test('refuses to write with a filter that matches every document', async () => {
    const excludingNone: UserFilter = { nameFilter: { nin: [] } };
    const nothing: UserFilter = { nameFilter: { in: [] } };
    for (const filter of [excludingNone, { and: [excludingNone] }, { or: [named('bob'), excludingNone] }, { not: nothing },
      { not: { or: [] } }] as UserFilter[]) {
      await expect(client.mutations.deleteUsers(filter)).rejects.toThrow('matches every document');
    }
    expect(await client.queries.countUsers()).toBe(3);
    expect(await client.queries.countUsers(excludingNone)).toBe(3);
  });

  test('writes when another condition narrows the filter', async () => {
    expect((await client.mutations.deleteUsers({ not: named('bob'), nameFilter: { in: [] } })).deleted).toBe(0);
    expect((await client.mutations.deleteUsers({ not: {} })).deleted).toBe(0);
    expect((await client.mutations.deleteUsers({ name: 'bob', nameFilter: { nin: [] } })).deleted).toBe(1);
    expect(await client.queries.countUsers()).toBe(2);
  });

  test('refuses a patch that cannot be applied', async () => {
    await expect(client.mutations.banUsers(named('bob'), {})).rejects.toThrow('changes nothing');
    await expect(client.mutations.banUsers(named('bob'), { age: 1, ageUpdate: { inc: 1 } })).rejects.toThrow('twice');
    await expect(client.mutations.banUsers(named('bob'), { ageUpdate: { setOnInsert: 1 } })).rejects.toThrow('only applies to an upsert');
    expect((await client.queries.findUser(named('bob')))?.age).toBe(25);
  });
});
