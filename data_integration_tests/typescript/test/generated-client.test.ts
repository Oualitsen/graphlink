import { afterAll, beforeAll, describe, expect, test } from 'vitest';
import { GLMongoAdapter } from '../lib/clients/users/adapters/gl-mongo-adapter.js';
import { GraphLinkDataClient } from '../lib/clients/users/client/graph-link-data-client.js';
import { GlSortDirection } from '../lib/clients/users/enums/gl-sort-direction.js';
import { GlUserSortField } from '../lib/clients/users/enums/gl-user-sort-field.js';
import { UserStatus } from '../lib/clients/users/enums/user-status.js';
import { GLFindUserOptions } from '../lib/clients/users/inputs/glfind-user-options.js';
import { GLFindUsersOptions } from '../lib/clients/users/inputs/glfind-users-options.js';
import type { UserFilter } from '../lib/clients/users/inputs/user-filter.js';
import { connect, seed } from './mongo.js';

const BOB = '65f100000000000000000001';
const { mongo, database } = connect('graphlink_ts_client');
const client = new GraphLinkDataClient(new GLMongoAdapter(database));

beforeAll(async () => {
  await database.dropDatabase();
  await database.collection('users').insertMany(seed().users);
});
afterAll(() => mongo.close());

async function names(filter: UserFilter | null): Promise<(string | null)[]> {
  const sorted = new GLFindUsersOptions().sort(GlUserSortField.Name, GlSortDirection.Asc);
  return (await client.queries.findUsers(filter, sorted)).map((user) => user.name);
}

describe('the generated TypeScript client against MongoDB', () => {
  test('finds everything decoded', async () => {
    const users = await client.queries.findUsers();
    expect(users).toHaveLength(3);
    const bob = users.find((user) => user.id === BOB)!;
    expect(bob.name).toBe('bob');
    expect(bob.status).toBe(UserStatus.Active);
    expect(bob.address?.city).toBe('Paris');
    expect(bob.createdAt).toBe('2026-01-01T10:00:00Z');
  });

  test('filters by equality and id', async () => {
    expect(await names({ name: 'ann' })).toEqual(['ann']);
    expect(await names({ id: BOB })).toEqual(['bob']);
    expect(await names({ idFilter: { ne: BOB } })).toEqual(['ann', 'joe']);
  });

  test('filters with operators', async () => {
    expect(await names({ statusFilter: { in: [UserStatus.Active, UserStatus.Trial] }, ageFilter: { gte: 18, lt: 30 } })).toEqual(['bob']);
    expect(await names({ age: 25, ageFilter: { gt: 10 } })).toEqual(['bob']);
    expect(await names({ nameFilter: { regex: '^an' } })).toEqual(['ann']);
    expect(await names({ statusFilter: { in: [] } })).toEqual([]);
  });

  test('filters lists and embedded documents', async () => {
    expect(await names({ tags: 'vip' })).toEqual(['bob']);
    expect(await names({ tagsFilter: { size: 0 } })).toEqual(['ann']);
    expect(await names({ address: { city: 'Lyon' } })).toEqual(['ann']);
  });

  test('combines filters', async () => {
    const vip: UserFilter = { tags: 'vip' };
    const inLyon: UserFilter = { address: { city: 'Lyon' } };
    expect(await names({ or: [vip, inLyon] })).toEqual(['ann', 'bob']);
    expect(await names({ not: { or: [vip, inLyon] } })).toEqual(['joe']);
    expect(await names({ and: [vip, inLyon] })).toEqual([]);
    expect(await names({ or: [] })).toEqual([]);
  });

  test('pages', async () => {
    const page = await client.queries.findUsers(null,
      new GLFindUsersOptions().sort(GlUserSortField.CreatedAt, GlSortDirection.Desc).limit(1).skip(1));
    expect(page.map((user) => user.name)).toEqual(['ann']);
  });

  test('finds one', async () => {
    expect((await client.queries.findUser({ name: 'bob' }))?.name).toBe('bob');
    expect(await client.queries.findUser({ name: 'nobody' })).toBeNull();
    await expect(client.queries.findUser({})).rejects.toThrow('more than one match');
    const youngest = await client.queries.findUser({}, new GLFindUserOptions().sort(GlUserSortField.Age, GlSortDirection.Asc));
    expect(youngest?.name).toBe('joe');
  });

  test('counts and checks', async () => {
    expect(await client.queries.countUsers()).toBe(3);
    expect(await client.queries.countUsers({ status: UserStatus.Banned })).toBe(1);
    expect(await client.queries.hasUser({ name: 'bob' })).toBe(true);
  });

  test('fetches only the selection', async () => {
    expect((await client.queries.userNames({ id: BOB }))[0].name).toBe('bob');
  });
});
