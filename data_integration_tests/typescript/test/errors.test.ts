import { afterAll, beforeEach, describe, expect, test } from 'vitest';
import { MongoClient, MongoServerError } from 'mongodb';
import { GLMongoAdapter } from '../lib/clients/users/adapters/gl-mongo-adapter.js';
import { GLDbErrorKind, GLDbException } from '../lib/clients/users/client/graph-link-data.js';
import { GraphLinkDataClient } from '../lib/clients/users/client/graph-link-data-client.js';
import { GLStore } from '../lib/clients/users/client/graph-link-store.js';
import { GLMongoAdapter as ComplexAdapter } from '../lib/clients/complex/adapters/gl-mongo-adapter.js';
import { GraphLinkDataClient as ComplexClient } from '../lib/clients/complex/client/graph-link-data-client.js';
import { GLDbException as ComplexException } from '../lib/clients/complex/client/graph-link-data.js';
import { connect } from './mongo.js';

const { mongo, database } = connect('graphlink_ts_errors');
const users = new GraphLinkDataClient(new GLMongoAdapter(database));
const complex = new ComplexClient(new ComplexAdapter(database));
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
});
