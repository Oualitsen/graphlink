import { afterAll, beforeEach, describe, expect, test } from 'vitest';
import { MongoClient, MongoServerError } from 'mongodb';
import { GLMongoAdapter } from '../lib/clients/users/adapters/gl-mongo-adapter.js';
import { GLDbErrorKind, GLDbException } from '../lib/clients/users/client/graph-link-data.js';
import { GraphLinkDataClient } from '../lib/clients/users/client/graph-link-data-client.js';
import { GLStore } from '../lib/clients/users/client/graph-link-store.js';
import { GLMongoAdapter as ComplexAdapter } from '../lib/clients/complex/adapters/gl-mongo-adapter.js';
import { GraphLinkDataClient as ComplexClient } from '../lib/clients/complex/client/graph-link-data-client.js';
import { GLDbException as ComplexException } from '../lib/clients/complex/client/graph-link-data.js';
import { GLMongoAdapter as NativeAdapter } from '../lib/clients/nativew/adapters/gl-mongo-adapter.js';
import { GraphLinkDataClient as NativeClient } from '../lib/clients/nativew/client/graph-link-data-client.js';
import { GLDbException as NativeException } from '../lib/clients/nativew/client/graph-link-data.js';
import { GLMongoAdapter as NativeQueryAdapter } from '../lib/clients/native/adapters/gl-mongo-adapter.js';
import { GraphLinkDataClient as NativeQueryClient } from '../lib/clients/native/client/graph-link-data-client.js';
import { GLDbErrorKind as NativeQueryKind, GLDbException as NativeQueryException } from '../lib/clients/native/client/graph-link-data.js';
import { OrderState } from '../lib/clients/complex/enums/order-state.js';
import { connect } from './mongo.js';

const { mongo, database } = connect('graphlink_ts_errors');
const users = new GraphLinkDataClient(new GLMongoAdapter(database));
const complex = new ComplexClient(new ComplexAdapter(database));
const natives = new NativeClient(new NativeAdapter(database));
beforeEach(() => database.dropDatabase());
afterAll(() => mongo.close());

async function failure(promise: Promise<unknown>): Promise<unknown> {
  return promise.then(() => null, (e: unknown) => e);
}

describe('errors', () => {
  test('a duplicate key is DUPLICATE_KEY with the driver error as cause', async () => {
    await complex.mutations.createCounter({ id: 1, hits: 1 });
    const error = await failure(complex.mutations.createCounter({ id: 1, hits: 2 }));
    expect(error).toBeInstanceOf(ComplexException);
    expect((error as GLDbException).kind).toBe(GLDbErrorKind.DUPLICATE_KEY);
    expect((error as GLDbException).cause).toBeInstanceOf(MongoServerError);
  });

  test('a refused argument is INVALID_ARGUMENT', async () => {
    const emptied = await failure(users.mutations.banUsers({}, { name: 'x' }));
    expect(emptied).toBeInstanceOf(GLDbException);
    expect((emptied as GLDbException).kind).toBe(GLDbErrorKind.INVALID_ARGUMENT);
    expect(() => GLStore.oid('not an id')).toThrow(GLDbException);
    try {
      GLStore.oid('not an id');
    } catch (error) {
      expect((error as GLDbException).kind).toBe(GLDbErrorKind.INVALID_ARGUMENT);
    }
  });

  test('an undecodable stored document is DECODE', async () => {
    await database.collection('users').insertOne({ user_name: 'x', tags: [], createdAt: '2026-01-01T00:00:00Z' });
    const error = await failure(users.queries.findUsers(null));
    expect(error).toBeInstanceOf(GLDbException);
    expect((error as GLDbException).kind).toBe(GLDbErrorKind.DECODE);
    expect(() => GLStore.readOid('not a tag')).toThrow(GLDbException);
  });

  test('a failure of the database is DATABASE with the driver error as cause', async () => {
    const unreachable = new MongoClient('mongodb://127.0.0.1:1', { serverSelectionTimeoutMS: 200 });
    try {
      const client = new GraphLinkDataClient(new GLMongoAdapter(unreachable.db('x')));
      const error = await failure(client.queries.findUsers(null));
      expect(error).toBeInstanceOf(GLDbException);
      expect((error as GLDbException).kind).toBe(GLDbErrorKind.DATABASE);
      expect((error as GLDbException).cause).toBeDefined();
    } finally {
      await unreachable.close();
    }
  });

  test('every refusal is a GLDbException', async () => {
    const emptyFilter = await failure(natives.mutations.purgeBefore(null));
    expect(emptyFilter).toBeInstanceOf(NativeException);
    expect((emptyFilter as GLDbException).kind).toBe(GLDbErrorKind.INVALID_ARGUMENT);

    const id = await complex.mutations.createOrder({
      customerId: '65f100000000000000000001', createdAt: '2026-01-01T10:00:00Z', state: OrderState.Draft,
      lines: [{ sku: 'A1', qty: 1, price: '10.00' }],
    });
    const emptyPatch = await failure(complex.mutations.updateOrders({ id }, { lines: { update: { filter: { sku: 'A1' }, patch: {} } } }));
    expect(emptyPatch).toBeInstanceOf(ComplexException);
    expect((emptyPatch as GLDbException).kind).toBe(GLDbErrorKind.INVALID_ARGUMENT);

    await database.collection('users').insertMany([{}, {}]);
    const twoResults = await failure(users.queries.findUser({}));
    expect(twoResults).toBeInstanceOf(GLDbException);
    expect((twoResults as GLDbException).kind).toBe(GLDbErrorKind.DECODE);
  });

  test('a Long beyond 64 bits is refused', () => {
    for (const value of [2n ** 63n, -(2n ** 63n) - 1n]) {
      try {
        GLStore.wide(value);
        expect.unreachable();
      } catch (error) {
        expect(error).toBeInstanceOf(GLDbException);
        expect((error as GLDbException).kind).toBe(GLDbErrorKind.INVALID_ARGUMENT);
      }
    }
  });

  test('a failed native write is DATABASE', async () => {
    await database.collection('counters').insertOne({ _id: 1 as never, hits: 'many' });
    const error = await failure(complex.mutations.incCounterHitsLiteral(1));
    expect(error).toBeInstanceOf(ComplexException);
    expect((error as GLDbException).kind).toBe(GLDbErrorKind.DATABASE);
    expect((error as GLDbException).cause).toBeInstanceOf(MongoServerError);
  });

  test('a decimal beyond 34 digits is refused', () => {
    for (const value of ['1.0000000000000000000000000000000000001', '12345678901234567890123456789012345', '1e7000', '1e-7000']) {
      try {
        GLStore.decimal(value);
        expect.unreachable();
      } catch (error) {
        expect(error).toBeInstanceOf(GLDbException);
        expect((error as GLDbException).kind).toBe(GLDbErrorKind.INVALID_ARGUMENT);
      }
    }
    expect(GLStore.decimal('1.000000000000000000000000000000000')).not.toBeNull();
  });

  test('a date with a lowercase t or z is refused', () => {
    for (const value of ['2026-01-01t10:00:00Z', '2026-01-01T10:00:00z']) {
      try {
        GLStore.date(value);
        expect.unreachable();
      } catch (error) {
        expect(error).toBeInstanceOf(GLDbException);
        expect((error as GLDbException).kind).toBe(GLDbErrorKind.INVALID_ARGUMENT);
        expect((error as GLDbException).message).toContain('T and Z');
      }
    }
  });

  test('a malformed tag sent to the adapter is an invalid argument', async () => {
    const error = await failure(new GLMongoAdapter(database).execute({ find: 'x', filter: { at: { $glDate: { x: 1 } } } }));
    expect(error).toBeInstanceOf(GLDbException);
    expect((error as GLDbException).kind).toBe(GLDbErrorKind.INVALID_ARGUMENT);
  });

  const seedTaken = async () => {
    const collection = database.collection('users');
    await collection.createIndex({ user_name: 1 }, { unique: true });
    const base = { status: 'ACTIVE', tags: [], createdAt: new Date(0) };
    await collection.insertMany([{ ...base, user_name: 'ann' }, { ...base, user_name: 'bob', age: 'old' }]);
  };

  test('a duplicate key on an update is DUPLICATE_KEY', async () => {
    await seedTaken();
    const error = await failure(users.mutations.banUsers({ name: 'ann' }, { name: 'bob' }));
    expect((error as GLDbException).kind).toBe(GLDbErrorKind.DUPLICATE_KEY);
  });

  test('a duplicate key on findOneAndUpdate is DUPLICATE_KEY', async () => {
    await seedTaken();
    const error = await failure(users.mutations.renameUser({ name: 'ann' }, { name: 'bob' }));
    expect((error as GLDbException).kind).toBe(GLDbErrorKind.DUPLICATE_KEY);
  });

  test('a refused findOneAndUpdate throws', async () => {
    await seedTaken();
    const error = await failure(users.mutations.renameUser({ name: 'bob' }, { age: { inc: 1 } }));
    expect((error as GLDbException).kind).toBe(GLDbErrorKind.DATABASE);
  });

  test('a refused count is DATABASE', async () => {
    const error = await failure(users.queries.countUsers({ name: { regex: '(' } }));
    expect((error as GLDbException).kind).toBe(GLDbErrorKind.DATABASE);
  });

  test('a refused native distinct is DATABASE', async () => {
    const client = new NativeQueryClient(new NativeQueryAdapter(database));
    const error = await failure(client.queries.customersLike('('));
    expect(error).toBeInstanceOf(NativeQueryException);
    expect((error as NativeQueryException).kind).toBe(NativeQueryKind.DATABASE);
  });

  test('a refused find is DATABASE', async () => {
    const error = await failure(users.queries.findUsers({ name: { regex: '(' } }));
    expect((error as GLDbException).kind).toBe(GLDbErrorKind.DATABASE);
  });
});
