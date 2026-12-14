import { afterAll, beforeEach, describe, expect, test } from 'vitest';
import { Decimal128, Long, MongoError, ObjectId } from 'mongodb';
import { GLMongoAdapter } from '../lib/clients/users/adapters/gl-mongo-adapter.js';
import { GraphLinkDataClient } from '../lib/clients/users/client/graph-link-data-client.js';
import { GlSortDirection } from '../lib/clients/users/enums/gl-sort-direction.js';
import { GlUserSortField } from '../lib/clients/users/enums/gl-user-sort-field.js';
import { UserStatus } from '../lib/clients/users/enums/user-status.js';
import { GLFindUsersOptions } from '../lib/clients/users/inputs/glfind-users-options.js';
import type { UserInput } from '../lib/clients/users/inputs/user-input.js';
import { GLMongoAdapter as ComplexAdapter } from '../lib/clients/complex/adapters/gl-mongo-adapter.js';
import { GraphLinkDataClient as ComplexClient } from '../lib/clients/complex/client/graph-link-data-client.js';
import { Status } from '../lib/clients/complex/enums/status.js';
import type { CustomerInput } from '../lib/clients/complex/inputs/customer-input.js';
import { GLMongoAdapter as NativeAdapter } from '../lib/clients/nativew/adapters/gl-mongo-adapter.js';
import { GraphLinkDataClient as NativeClient } from '../lib/clients/nativew/client/graph-link-data-client.js';
import { GLMongoAdapter as QueryAdapter } from '../lib/clients/native/adapters/gl-mongo-adapter.js';
import { GraphLinkDataClient as QueryClient } from '../lib/clients/native/client/graph-link-data-client.js';
import { GLDbErrorKind as ComplexKind, GLDbException as ComplexException } from '../lib/clients/complex/client/graph-link-data.js';
import { GLStore as ComplexStore } from '../lib/clients/complex/client/graph-link-store.js';
import { connect, seed } from './mongo.js';

const ANN = '65f100000000000000000002';
const { mongo, database } = connect('graphlink_ts_edge_cases');
const users = new GraphLinkDataClient(new GLMongoAdapter(database));
const complex = new ComplexClient(new ComplexAdapter(database));
const nativew = new NativeClient(new NativeAdapter(database));
const native = new QueryClient(new QueryAdapter(database));

beforeEach(async () => {
  await database.dropDatabase();
  await database.collection('users').insertMany(seed().users);
});
afterAll(() => mongo.close());

const user = (name: string, createdAt = '2026-04-01T10:00:00Z'): UserInput => ({ name, status: UserStatus.Trial, tags: [], createdAt });
const rawUser = (name: string) => ({ user_name: name, status: 'ACTIVE', tags: [], createdAt: new Date(0) });
const stored = (collection: string, id: unknown) => database.collection(collection).findOne({ _id: id as ObjectId });
const userCount = () => database.collection('users').countDocuments();

/** Rejected by the generated code, not by the server. */
async function refused(promise: Promise<unknown>): Promise<Error> {
  const error = await promise.then(() => null, (e: unknown) => e);
  expect(error, 'expected a refusal').toBeInstanceOf(Error);
  expect(error, String(error)).not.toBeInstanceOf(MongoError);
  expect(['DATABASE', 'DUPLICATE_KEY'], String(error)).not.toContain((error as { kind?: string }).kind);
  return error as Error;
}

async function failsNaming(field: string, promise: Promise<unknown>): Promise<void> {
  const error = await promise.then(() => null, (e: unknown) => e);
  expect(error, 'expected an error').toBeInstanceOf(Error);
  expect(String((error as Error).message)).toContain(field);
}

describe('users', () => {
  test('sorts by id descending across pages', async () => {
    await database.collection('users').insertMany(Array.from({ length: 20 }, () => rawUser('same')));
    const expected = (await database.collection('users').find().toArray()).map((d) => d._id.toHexString()).sort().reverse();
    const seen: string[] = [];
    for (let page = 0; page < 5; page++) {
      const rows = await users.queries.findUsers(null,
        new GLFindUsersOptions().sort(GlUserSortField.Id, GlSortDirection.Desc).skip(page * 5).limit(5));
      rows.forEach((u) => seen.push(u.id));
    }
    expect(seen).toEqual(expected);
  });

  test('an empty batch creates nothing', async () => {
    expect(await users.mutations.createUsers([])).toEqual([]);
    expect(await userCount()).toBe(3);
  });

  test('impossible calendar dates are refused', async () => {
    for (const date of ['2026-02-30T10:00:00Z', '2026-04-31T10:00:00Z', '2026-13-01T10:00:00Z',
      '2026-04-01T24:00:00Z', '2026-04-01T10:60:00Z', '2026-04-01T10:00:00+0200']) {
      await refused(users.mutations.createUser(user('zed', date)));
    }
    expect(await userCount()).toBe(3);
  });

  test('a bad date in a patch is refused before the database', async () => {
    const before = await stored('users', new ObjectId(ANN));
    await refused(users.mutations.banUsers({ name: 'ann' }, { createdAt: 'yesterday' }));
    await refused(users.mutations.banUsers({ name: 'ann' }, { createdAt: '2026-02-30T10:00:00Z' }));
    expect(await stored('users', new ObjectId(ANN))).toEqual(before);
  });

  test('a malformed id in a filter is refused', async () => {
    await refused(users.queries.findUsers({ id: 'bad' }));
    await refused(users.queries.findUsers({ id: { in: ['bad'] } }));
    await refused(users.mutations.deleteUsers({ id: { nin: ['bad'] } }));
    expect(await userCount()).toBe(3);
  });

  test('a date stored as text names the field', async () => {
    await database.collection('users').insertOne({ ...rawUser('texted'), createdAt: '2026-01-01T00:00:00Z' });
    await failsNaming('createdAt', users.queries.findUser({ name: 'texted' }));
  });

  test('a list stored as a value names the field', async () => {
    await database.collection('users').insertOne({ ...rawUser('flat'), tags: 'vip' });
    await failsNaming('tags', users.queries.findUser({ name: 'flat' }));
  });

  test('an embedded document stored as a value names the field', async () => {
    await database.collection('users').insertOne({ ...rawUser('flat'), address: 'Paris' });
    await failsNaming('address', users.queries.findUser({ name: 'flat' }));
  });

  test('an upsert counts only the equalities of its filter', async () => {
    const patch = { tags: [], createdAt: '2026-04-01T10:00:00Z' };
    await users.mutations.saveUser({ and: [{ name: 'new' }, { status: UserStatus.Trial }] }, patch);
    expect((await users.queries.findUser({ name: 'new' }))?.status).toBe(UserStatus.Trial);
    const error = await refused(users.mutations.saveUser({ name: 'other', status: { in: [UserStatus.Trial] } }, patch));
    expect(error.message).toContain('status');
    expect(await database.collection('users').countDocuments({ user_name: 'other' })).toBe(0);
  });
});

describe('complex: dates, references and decimals in filters and patches', () => {
  const customer = (name: string, born = '1990-05-06'): CustomerInput => ({
    fullName: name, ratio: 0.5, balance: '1.00', since: '2025-01-01T00:00:00Z', refs: [], amounts: [], status: Status.Closed,
    priorities: [], nicknames: [], profile: { first: name, last: 'z', born }, addresses: [],
  });

  test('bad values in a filter are refused', async () => {
    await complex.mutations.createCustomer(customer('ann'));
    await refused(complex.queries.findCustomers({ since: 'yesterday' }));
    await refused(complex.queries.findCustomers({ ownerRef: 'bad' }));
    await refused(complex.queries.findCustomers({ balance: 'abc' }));
    await refused(complex.queries.findCustomers({ since: { gt: '2026-02-30T00:00:00Z' } }));
  });

  test('bad values in a patch are refused before the database', async () => {
    const id = await complex.mutations.createCustomer(customer('ann'));
    const before = await stored('customers', new ObjectId(id));
    await refused(complex.mutations.updateCustomers({ id }, { since: 'yesterday' }));
    await refused(complex.mutations.updateCustomers({ id }, { balance: 'abc' }));
    await refused(complex.mutations.updateCustomers({ id }, { balance: '1.2.3' }));
    await refused(complex.mutations.updateCustomers({ id }, { ownerRef: 'bad' }));
    await refused(complex.mutations.updateCustomers({ id }, { profile: { born: '1990-02-30' } }));
    expect(await stored('customers', new ObjectId(id))).toEqual(before);
  });

  test('bad birthdays are refused', async () => {
    for (const born of ['1990-02-30', '1990-13-01', '06/05/1990', '1990-05-06T00:00:00Z']) {
      await refused(complex.mutations.createCustomer(customer('zed', born)));
    }
    expect(await database.collection('customers').countDocuments()).toBe(0);
  });

  test('a long beyond the double precision reads exactly', async () => {
    await database.collection('counters').insertOne({ _id: 1 as unknown as ObjectId, hits: Long.fromString('9007199254740993') });
    const error = await complex.queries.findCounter({ id: 1 }).then(() => undefined, (e: Error) => e);
    expect(error, 'a JavaScript number cannot hold it: DECODE, not a rounded value').toBeInstanceOf(ComplexException);
    expect((error as ComplexException).kind).toBe(ComplexKind.DECODE);
    expect(String((error as Error).message)).toContain('hits');
  });

  test('a Long is stored as a 64-bit integer', async () => {
    await complex.mutations.createCounter({ id: 2, hits: 9000000000 });
    expect(await database.collection('counters').countDocuments({ _id: 2 as unknown as ObjectId, hits: { $type: 'long' } })).toBe(1);
    // A number beyond 2^53 has already lost digits in TypeScript: it is refused, not rounded.
    await refused(complex.mutations.createCounter({ id: 3, hits: 2 ** 53 }));
    await refused(complex.mutations.createCounter({ id: 4, hits: 1e20 }));
    expect(await database.collection('counters').countDocuments()).toBe(1);
  });

  test('a small Long is stored as a 64-bit integer', async () => {
    await complex.mutations.createCounter({ id: 3, hits: 5 });
    await complex.mutations.saveCounter({ id: 4 }, { hits: 7 });
    const counters = database.collection('counters');
    expect(await counters.countDocuments({ _id: 3 as unknown as ObjectId, hits: { $type: 'long' } })).toBe(1);
    expect(await counters.countDocuments({ _id: 4 as unknown as ObjectId, hits: { $type: 'long' } })).toBe(1);
  });

  test('a scalar with an Int JSON type is stored as a 64-bit integer', async () => {
    await complex.mutations.createTally({ id: 1, n: 5 });
    expect(await database.collection('tallies').countDocuments({ _id: 1 as unknown as ObjectId, n: { $type: 'long' } })).toBe(1);
  });

  test('a Long written in a native command is stored as a 64-bit integer', async () => {
    await complex.mutations.createCounter({ id: 3, hits: 1 });
    await complex.mutations.setCounterHits(3);
    expect(await database.collection('counters').countDocuments({ _id: 3 as unknown as ObjectId, hits: { $type: 'long', $eq: 5 } })).toBe(1);
  });

  test('a Long literal in a native command is stored as a 64-bit integer', async () => {
    const counters = database.collection('counters');
    await complex.mutations.createCounter({ id: 3, hits: 1 });
    await complex.mutations.createCounter({ id: 4, hits: 1 });
    await counters.insertOne({ _id: 5 as unknown as ObjectId });
    await complex.mutations.setCounterHitsLiteral(3);
    await complex.mutations.setCounterHitsTo(4, 6);
    await complex.mutations.incCounterHitsLiteral(5);
    await complex.mutations.upsertCounterHitsLiteral(6);
    for (const [id, hits] of [[3, 5], [4, 6], [5, 2], [6, 7]]) {
      expect(await counters.countDocuments({ _id: id as unknown as ObjectId, hits: { $type: 'long', $eq: hits } }), String(id)).toBe(1);
    }
  });

  test('a whole-number Float is stored as a double', async () => {
    await complex.mutations.createCustomer({ ...customer('ann'), ratio: 2 });
    expect(await database.collection('customers').countDocuments({ ratio: { $type: 'double' } })).toBe(1);
  });

  test('an Int is stored as a 32-bit integer', async () => {
    await complex.mutations.createCounter({ id: 7, hits: 1 });
    expect(await database.collection('counters').countDocuments({ _id: { $type: 'int' } })).toBe(1);
  });

  test('an Int beyond 32 bits is refused', () => {
    for (const value of [3000000000, -2147483649]) {
      try {
        ComplexStore.whole(value);
        expect.unreachable();
      } catch (error) {
        expect(error).toBeInstanceOf(ComplexException);
        expect((error as ComplexException).kind).toBe(ComplexKind.INVALID_ARGUMENT);
      }
    }
  });

  test('a Long written from an Int argument is stored as a 64-bit integer', async () => {
    await complex.mutations.createCounter({ id: 3, hits: 1 });
    await complex.mutations.addCounterHits(3, 4);
    expect(await database.collection('counters').countDocuments({ _id: 3 as unknown as ObjectId, hits: { $type: 'long', $eq: 5 } })).toBe(1);
  });

  test('an upserted Long from the filter is stored as a 64-bit integer', async () => {
    await complex.mutations.upsertCounterByHits(8);
    expect(await database.collection('counters').countDocuments({ _id: 8 as unknown as ObjectId, hits: { $type: 'long', $eq: 5 } })).toBe(1);
  });

  test('an int beyond 32 bits in the store is DECODE', async () => {
    await database.collection('Product').insertOne({ _id: 'p' as unknown as ObjectId, title: 't', price: Decimal128.fromString('1.00'),
      stock: Long.fromNumber(3000000000) });
    const error = await complex.queries.findProduct({ sku: 'p' }).then(() => undefined, (e: Error) => e);
    expect(error).toBeInstanceOf(ComplexException);
    expect((error as ComplexException).kind).toBe(ComplexKind.DECODE);
    expect(String((error as Error).message)).toContain('stock');
  });

  test('a decimal stored as a double reads as its text', async () => {
    await database.collection('Product').insertOne({ _id: 'p' as unknown as ObjectId, title: 't', price: 1.5, stock: 1 });
    expect(Number((await complex.queries.findProduct({ sku: 'p' }))?.price)).toBe(1.5);
  });
});

describe('native writes', () => {
  test('a string argument of a pipeline update is a literal', async () => {
    const job = new ObjectId();
    await database.collection('jobs').insertOne({ _id: job, status: 'PENDING', rank: 1 });
    for (const worker of ['$status', '$$ROOT', '$$NOW']) {
      await nativew.mutations.assignWorker(job.toHexString(), worker);
      const value = (await stored('jobs', job))?.worker;
      expect(value, `"${worker}" was evaluated by the pipeline and stored ${String(value)}`).toBe(worker);
    }
  });
});

describe('native queries', () => {
  const orders = () => database.collection('orders').insertMany([
    { _id: new ObjectId(), customerId: 'c1', status: 'PAID', amount: 7.5 },
    { _id: new ObjectId(), customerId: 'c2', status: 'NEW', amount: 15 },
  ]);

  test('a string argument of any aggregation stage is a literal', async () => {
    await orders();
    const evaluated: string[] = [];
    for (const s of ['$status', '$$ROOT']) {
      const check = async (stage: string, read: () => Promise<unknown>, expected: unknown) => {
        const got = await read().catch((e: Error) => `error ${e.message}`);
        if (JSON.stringify(got) !== JSON.stringify(expected)) evaluated.push(`${stage} ${s}: ${JSON.stringify(got)}`);
      };
      await check('$facet', async () => (await native.queries.echoFacet(s)).flatMap((r) => r.a.map((e) => e.x)), [s, s]);
      await check('$lookup let', async () => (await native.queries.echoLookup(s)).flatMap((r) => r.o.map((e) => e.x)), [s, s, s, s]);
      await check('$setWindowFields', async () => (await native.queries.echoWindow(s)).map((e) => e.x), [s, s]);
      await check('$unionWith', async () => (await native.queries.echoUnion(s)).map((e) => e.x), [s, s]);
      await check('$sortByCount', async () => (await native.queries.countBy(s)).map((c) => [c.key, c.count]), [[s, 2]]);
    }
    expect(evaluated, 'arguments read as field paths').toEqual([]);
  });

  test('a list argument is the boundaries of a bucket stage', async () => {
    await orders();
    expect((await native.queries.amountBuckets([0, 10, 20])).map((b) => [b.low, b.count])).toEqual([[0, 1], [10, 1]]);
  });
});

describe('numbers', () => {
  const customer = (name: string): CustomerInput => ({
    fullName: name, ratio: 0.5, balance: '1.00', since: '2025-01-01T00:00:00Z', refs: [], amounts: [], status: Status.Closed,
    priorities: [], nicknames: [], profile: { first: name, last: 'z', born: '1990-05-06' }, addresses: [],
  });

  test('an Int with a fraction is refused before the database', async () => {
    await refused(complex.mutations.createCustomer({ ...customer('ann'), score: 1.5 }));
    await refused(complex.mutations.createCustomer({ ...customer('ann'), matrix: [[1, 2.5]] }));
    expect(await database.collection('customers').countDocuments()).toBe(0);
    const id = await complex.mutations.createCustomer(customer('ann'));
    const before = await stored('customers', new ObjectId(id));
    await refused(complex.mutations.updateCustomers({ id }, { score: 2.5 }));
    expect(await stored('customers', new ObjectId(id))).toEqual(before);
  });

  test('NaN and infinities are refused before the database', async () => {
    for (const ratio of [NaN, Infinity, -Infinity]) {
      await refused(complex.mutations.createCustomer({ ...customer('ann'), ratio }));
    }
    expect(await database.collection('customers').countDocuments()).toBe(0);
    const id = await complex.mutations.createCustomer(customer('ann'));
    const before = await stored('customers', new ObjectId(id));
    for (const ratio of [NaN, Infinity, -Infinity]) {
      await refused(complex.mutations.updateCustomers({ id }, { ratio }));
    }
    expect(await stored('customers', new ObjectId(id))).toEqual(before);
  });
});
