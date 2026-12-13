import { afterAll, beforeEach, describe, expect, test } from 'vitest';
import { ObjectId, type Document } from 'mongodb';
import { GLMongoAdapter } from '../lib/clients/engine/adapters/gl-mongo-adapter.js';
import { GLDbErrorKind, GLDbException, type GLDbAdapter } from '../lib/clients/engine/client/graph-link-data.js';
import { GraphLinkDataClient } from '../lib/clients/engine/client/graph-link-data-client.js';
import { GLResolveException } from '../lib/clients/engine/client/graph-link-resolving.js';
import type { EmployeeResolvers } from '../lib/clients/engine/resolvers/employee-resolvers.js';
import type { ItemResolvers } from '../lib/clients/engine/resolvers/item-resolvers.js';
import type { OrderResolvers } from '../lib/clients/engine/resolvers/order-resolvers.js';
import type { EmployeeRow } from '../lib/clients/engine/types/employee-row.js';
import type { ItemRow } from '../lib/clients/engine/types/item-row.js';
import { connect } from './mongo.js';

const { mongo, database } = connect('graphlink_ts_engine');
afterAll(() => mongo.close());

const commands: unknown[] = [];
const calls: string[] = [];
let throughClient = false;
let ann = '';

function grouped<T>(rows: T[], key: (row: T) => string): Map<string, T[]> {
  const found = new Map<string, T[]>();
  for (const row of rows) found.set(key(row), [...(found.get(key(row)) ?? []), row]);
  return found;
}

const orders: OrderResolvers = {
  async items(context, keys) {
    calls.push(`items ${keys.length}`);
    const filter = { orderId: { in: keys } };
    if (throughClient) await context.client.queries.findItems(filter);
    return grouped<ItemRow>(await context.rows.findItems(filter), (row) => row.orderId);
  },
};

const items: ItemResolvers = {
  async order(context, keys) {
    const filter = { id: { in: keys } };
    if (throughClient) await context.client.queries.findOrders(filter);
    return new Map((await context.rows.findOrders(filter)).map((row) => [row.id, row]));
  },
};

/** Reads through the client on purpose: the recursion ends with the hierarchy. */
const employees: EmployeeResolvers = {
  async reports(context, keys) {
    const found = await context.client.queries.findEmployees({ managerId: { in: keys } });
    return grouped<EmployeeRow>(found, (row) => row.managerId!);
  },
};

const mongoAdapter = new GLMongoAdapter(database);
const recording: GLDbAdapter = {
  execute(command) {
    commands.push(command['find'] ?? command['findOneAndUpdate']);
    return mongoAdapter.execute(command);
  },
};
const client = new GraphLinkDataClient(recording, orders, items, employees);

async function insert(collection: string, document: Document): Promise<string> {
  return (await database.collection(collection).insertOne(document)).insertedId.toHexString();
}

beforeEach(async () => {
  await database.dropDatabase();
  throughClient = false;
  ann = await insert('users', { user_name: 'ann' });
  await insert('users', { user_name: 'bob' });
  for (const [total, sku] of [[10, 'apple'], [20, 'pear']] as const) {
    const order = await insert('orders', { user_id: ann, total });
    await insert('items', { orderId: order, sku });
  }
  await insert('profiles', { userId: ann, bio: 'hi' });
  commands.length = 0;
  calls.length = 0;
});

describe('one engine for generated and hand-written resolvers', () => {
  test('runs one read per field and level', async () => {
    const users = await client.queries.userOrders();
    expect(commands).toEqual(['users', 'orders', 'items']);
    expect(calls).toEqual(['items 2']);
    expect(users[0].orders![0].items![0].sku).toBe('apple');
    expect(users[1].orders).toEqual([]);
  });

  test('goes as deep as the operation selects', async () => {
    const first = (await client.queries.userDeep())[0];
    expect(commands).toEqual(['users', 'orders', 'users', 'orders']);
    expect(first.orders![0].user!.orders).toHaveLength(2);
  });

  test('does not resolve what is not selected', async () => {
    expect(await client.queries.orderTotals()).toHaveLength(2);
    expect(commands).toEqual(['orders']);
  });

  test('sends no read for no documents', async () => {
    expect(await client.queries.findUsers({ name: 'nobody' })).toHaveLength(0);
    expect(commands).toEqual(['users']);
  });

  test('fails on a second value for a single field', async () => {
    const users = await client.queries.userProfiles();
    expect(users[0].profile?.bio).toBe('hi');
    expect(users[1].profile).toBeNull();
    await insert('profiles', { userId: ann, bio: 'again' });
    await expect(client.queries.userProfiles()).rejects.toThrow(`User.profile has more than one value for ${ann}`);
  });

  test('resolves the document of a write', async () => {
    const renamed = await client.mutations.renameUser({ id: ann }, { name: 'anna' });
    expect(renamed!.orders).toHaveLength(2);
  });

  test('reads rows without resolving', async () => {
    expect(await client.rows.findOrders()).toHaveLength(2);
    expect(commands).toEqual(['orders']);
    expect(calls).toEqual([]);
  });

  test('fails on a resolver that loops through the client', async () => {
    expect((await client.queries.findOrders())[0].user?.name).toBe('ann');
    throughClient = true;
    const looping = client.queries.findItems();
    await expect(looping).rejects.toBeInstanceOf(GLResolveException);
    await expect(looping).rejects.toThrow(/resolves back into itself.*Read with context\.rows/);
  });

  test('lets a recursion that ends go through', async () => {
    const boss = await insert('employees', { name: 'boss' });
    const lead = await insert('employees', { name: 'lead', managerId: boss });
    await insert('employees', { name: 'dev', managerId: lead });
    const found = await client.queries.findEmployees({ name: 'boss' });
    expect(found[0].reports![0].name).toBe('lead');
  });

  test('a stored key of the wrong type is DECODE', async () => {
    for (const stored of [new ObjectId(ann), 5, { a: 1 }, [1]]) {
      await database.collection('orders').deleteMany({});
      await database.collection('orders').insertOne({ user_id: stored, total: 1 });
      const failure = await client.queries.orderUsers().then(() => undefined, (error) => error);
      expect(failure).toBeInstanceOf(GLDbException);
      expect((failure as GLDbException).kind).toBe(GLDbErrorKind.DECODE);
      expect((failure as GLDbException).message).toContain('userId');
    }
  });
});
