import { afterAll, beforeEach, describe, expect, test } from 'vitest';
import { ObjectId } from 'mongodb';
import { GLMongoAdapter } from '../lib/clients/resolved/adapters/gl-mongo-adapter.js';
import { GraphLinkDataClient } from '../lib/clients/resolved/client/graph-link-data-client.js';
import { GLResolveException, type GLDbContext } from '../lib/clients/resolved/client/graph-link-resolving.js';
import { Mood } from '../lib/clients/resolved/enums/mood.js';
import { Region } from '../lib/clients/resolved/enums/region.js';
import type { OrderResolvers } from '../lib/clients/resolved/resolvers/order-resolvers.js';
import type { UserResolvers } from '../lib/clients/resolved/resolvers/user-resolvers.js';
import type { UserLabelKey } from '../lib/clients/resolved/resolvers/user-label-key.js';
import type { UserStatsKey } from '../lib/clients/resolved/resolvers/user-stats-key.js';
import { User } from '../lib/clients/resolved/types/user.js';
import type { OrderRow } from '../lib/clients/resolved/types/order-row.js';
import { connect } from './mongo.js';

const { mongo, database } = connect('graphlink_ts_resolved');
afterAll(() => mongo.close());

const calls: string[] = [];
let ann = '';
let bob = '';
let joe = '';
let withoutStats = false;

const users: UserResolvers = {
  async orders(context: GLDbContext, keys: string[]) {
    calls.push(`orders ${keys.length} ${JSON.stringify(context.selection.storePaths())}`);
    const found = new Map<string, OrderRow[]>();
    for (const row of await context.rows.findOrders({ userId: { in: keys } })) {
      found.set(row.userId, [...(found.get(row.userId) ?? []), row]);
    }
    return found;
  },
  async label(_context: GLDbContext, key: UserLabelKey) {
    return `${key.document}-${key.found}-${key.err}`;
  },
  async stats(context: GLDbContext, key: UserStatsKey) {
    calls.push(`stats ${key.region} ${JSON.stringify(context.selection.paths())}`);
    return withoutStats ? null : { visits: key.id === ann ? 3 : 0, detail: null };
  },
  async password(_context, keys) {
    calls.push(`password ${keys.length}`);
    return new Map([[ann, 'secret']]);
  },
  async mood(_context, keys) {
    calls.push(`mood ${JSON.stringify(keys)}`);
    return new Map([['a', Mood.Good]]);
  },
  async rank(_context, keys) {
    calls.push(`rank ${JSON.stringify(keys)}`);
    return new Map(keys.map((region) => [region, region === Region.North ? 1 : 2]));
  },
};

const orders: OrderResolvers = {
  async user(context, keys) {
    calls.push(`user ${keys.length}`);
    const rows = await context.rows.findUsers({ id: { in: keys } });
    return new Map(rows.map((row) => [row.id, row]));
  },
};

const client = new GraphLinkDataClient(new GLMongoAdapter(database), users, orders);

async function order(userId: string, amount: number) {
  await database.collection('orders').insertOne({ userId, amount, createdAt: new Date() });
}

beforeEach(async () => {
  await database.dropDatabase();
  withoutStats = false;
  ann = await client.mutations.createUser({ name: 'ann', region: Region.North, nickname: 'a' });
  bob = await client.mutations.createUser({ name: 'bob', region: Region.North });
  joe = await client.mutations.createUser({ name: 'joe', region: Region.South, nickname: 'a' });
  await order(ann, 10);
  await order(ann, 20);
  await order(joe, 5);
  calls.length = 0;
});

describe('@glResolved with hand-written resolvers against MongoDB', () => {
  test('resolves only what is selected, in one call', async () => {
    const found = await client.queries.userOrders();
    expect(calls).toEqual(['orders 3 ["userId","amount"]', 'user 2']);
    const first = found.find((u) => u.id === ann)!;
    expect(first.orders).toHaveLength(2);
    expect(first.orders![0].user?.name).toBe('ann');
    expect(found.find((u) => u.id === bob)!.orders).toEqual([]);
  });

  test('calls nothing when nothing resolved is selected', async () => {
    expect(await client.queries.userNames()).toHaveLength(3);
    expect(calls).toEqual([]);
  });

  test('calls once per key without batching', async () => {
    expect((await client.queries.userStats()).find((u) => u.name === 'ann')!.stats.visits).toBe(3);
    expect(calls).toEqual(['stats NORTH ["visits"]', 'stats NORTH ["visits"]', 'stats SOUTH ["visits"]']);
  });

  test('fails when a non-null field has no value', async () => {
    withoutStats = true;
    await expect(client.queries.userStats()).rejects.toBeInstanceOf(GLResolveException);
  });

  test('shares keys and skips null ones', async () => {
    const found = await client.queries.userMoods();
    expect(calls).toEqual(['password 3', 'mood ["a"]', 'rank ["NORTH","SOUTH"]']);
    for (const user of found) {
      expect(user.password).toBe(user.id === ann ? 'secret' : null);
      expect(user.mood).toBe(user.id === bob ? null : Mood.Good);
      expect(user.rank).toBe(user.id === joe ? 2 : 1);
    }
  });

  test('does not ask for no documents', async () => {
    expect(await client.queries.userOrders({ name: 'nobody' })).toEqual([]);
    expect(await client.queries.findUser({ name: 'nobody' })).toBeNull();
    expect(calls).toEqual([]);
  });

  test('resolves a whole entity and the document of a write', async () => {
    const user = (await client.queries.findUser({ name: 'ann' }))!;
    expect(user.password).toBe('secret');
    expect(user.orders).toHaveLength(2);
    calls.length = 0;
    expect((await client.mutations.renameUser({ id: ann }, { name: 'anna' }))?.name).toBe('anna');
    expect(calls).not.toEqual([]);
  });

  test('never stores a resolved field', async () => {
    const user = (await client.queries.findUser({ id: ann }))!;
    expect('password' in User.toStore(user)).toBe(false);
    expect('orders' in User.toStore(user)).toBe(false);
    expect((await database.collection('users').findOne({ _id: new ObjectId(ann) }))!.user_name).toBe('ann');
  });

  test('needs every resolver', () => {
    expect(() => new GraphLinkDataClient(new GLMongoAdapter(database), null as never, orders)).toThrow('userResolvers is missing');
  });

  test('resolves a composite key whose fields are named like generated locals', async () => {
    await database.collection('users').updateMany({}, { $set: { document: 'd', found: 'f', err: 'e' } });
    for (const user of await client.queries.userLabels()) {
      expect(user.label).toBe('d-f-e');
    }
  });
});
