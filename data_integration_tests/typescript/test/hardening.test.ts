import { afterAll, beforeEach, describe, expect, test } from 'vitest';
import { Double, Int32, Long, MongoError, ObjectId } from 'mongodb';
import { GLMongoAdapter } from '../lib/clients/users/adapters/gl-mongo-adapter.js';
import { GraphLinkDataClient } from '../lib/clients/users/client/graph-link-data-client.js';
import { GlSortDirection } from '../lib/clients/users/enums/gl-sort-direction.js';
import { GlUserSortField } from '../lib/clients/users/enums/gl-user-sort-field.js';
import { UserStatus } from '../lib/clients/users/enums/user-status.js';
import { GLFindUsersOptions } from '../lib/clients/users/inputs/glfind-users-options.js';
import type { UserFilter } from '../lib/clients/users/inputs/user-filter.js';
import type { UserInput } from '../lib/clients/users/inputs/user-input.js';
import { GLDbException } from '../lib/clients/complex/client/graph-link-data.js';
import { GLMongoAdapter as ComplexAdapter } from '../lib/clients/complex/adapters/gl-mongo-adapter.js';
import { GraphLinkDataClient as ComplexClient } from '../lib/clients/complex/client/graph-link-data-client.js';
import { connect, seed } from './mongo.js';

const BOB = '65f100000000000000000001';
const { mongo, database } = connect('graphlink_ts_hardening');
const client = new GraphLinkDataClient(new GLMongoAdapter(database));
const users = database.collection('users');

beforeEach(async () => {
  await database.dropDatabase();
  await users.insertMany(seed().users);
});
afterAll(() => mongo.close());

const raw = (name: unknown) => ({ user_name: name, status: 'ACTIVE', tags: [], createdAt: new Date(0) });
const byName = () => new GLFindUsersOptions().sort(GlUserSortField.Name, GlSortDirection.Asc);
const names = async (filter?: UserFilter) => (await client.queries.findUsers(filter, byName())).map((u) => u.name);
const user = (createdAt: string): UserInput => ({ name: 'zed', status: UserStatus.Trial, tags: [], createdAt });

/** Rejected by the generated code, not by the server. */
async function refused(promise: Promise<unknown>): Promise<Error> {
  const error = await promise.then(() => null, (e: unknown) => e);
  expect(error, 'expected a refusal').toBeInstanceOf(Error);
  expect(error, String(error)).not.toBeInstanceOf(MongoError);
  expect(['DATABASE', 'DUPLICATE_KEY'], String(error)).not.toContain((error as { kind?: string }).kind);
  return error as Error;
}

describe('edge cases of reads and writes', () => {
  test('a limit of zero returns no row', async () => {
    expect(await client.queries.findUsers(null, new GLFindUsersOptions().limit(0))).toHaveLength(0);
  });

  test('a negative limit or skip is refused before the database', async () => {
    await refused(client.queries.findUsers(null, new GLFindUsersOptions().limit(-1)));
    await refused(client.queries.findUsers(null, new GLFindUsersOptions().skip(-1)));
  });

  test('pages sorted on equal values cover every document once', async () => {
    await database.dropDatabase();
    for (let i = 0; i < 50; i++) await users.insertOne(raw(`u${i}`));
    const seen = new Set<string>();
    for (let page = 0; page < 10; page++) {
      const rows = await client.queries.findUsers(null,
        new GLFindUsersOptions().sort(GlUserSortField.Status, GlSortDirection.Asc).skip(page * 5).limit(5));
      rows.forEach((u) => seen.add(u.name!));
    }
    expect(seen.size).toBe(50);
  });

  test('sorts by several fields in call order', async () => {
    await users.insertOne({ ...raw('bob'), age: new Double(99) });
    const found = await client.queries.findUsers({ name: 'bob' },
      new GLFindUsersOptions().sort(GlUserSortField.Name, GlSortDirection.Asc).sort(GlUserSortField.Age, GlSortDirection.Desc));
    expect(found.map((u) => u.age)).toEqual([99, 25]);
  });

  test('an empty embedded filter is no condition', async () => {
    expect(await names({ address: {} })).toEqual(['ann', 'bob', 'joe']);
    await refused(client.mutations.deleteUsers({ address: {} }));
  });

  test('an empty operator filter is no condition', async () => {
    expect(await names({ name: {} })).toEqual(['ann', 'bob', 'joe']);
    await refused(client.mutations.deleteUsers({ name: {} }));
  });

  test('an empty string is a value, not a missing condition', async () => {
    await users.insertOne(raw(''));
    expect(await names({ name: '' })).toEqual(['']);
    expect((await client.mutations.deleteUsers({ name: '' })).deleted).toBe(1);
    expect(await client.queries.countUsers()).toBe(3);
  });

  test('values that look like operators are compared', async () => {
    await users.insertOne(raw('$gt'));
    await users.insertOne(raw('a.b'));
    expect(await names({ name: '$gt' })).toEqual(['$gt']);
    expect(await names({ name: { in: ['a.b'] } })).toEqual(['a.b']);
    await client.mutations.banUsers({ name: '$gt' }, { name: '$set' });
    expect(await names({ name: '$set' })).toEqual(['$set']);
  });

  test('regex options without a regex are refused before the database', async () => {
    await refused(names({ name: { regexOptions: 'i' } }));
  });

  test('reads an explicit null like a missing field', async () => {
    await users.insertOne({ ...raw('nil'), age: null, address: null });
    const nil = (await client.queries.findUser({ name: 'nil' }))!;
    expect(nil.age ?? null).toBeNull();
    expect(nil.address ?? null).toBeNull();
  });

  test('isNull also finds an explicit null', async () => {
    await users.insertOne({ ...raw('nil'), age: null });
    expect(await names({ age: { isNull: true } })).toContain('nil');
  });

  test('ignores fields the schema does not declare', async () => {
    await users.insertOne({ ...raw('old'), legacy: { x: 1 }, address: { city: 'Nice', street: 'x' } });
    expect((await client.queries.findUser({ name: 'old' }))?.address?.city).toBe('Nice');
  });

  test('reads a float stored as an integer', async () => {
    await users.insertOne({ ...raw('int'), age: new Int32(30) });
    await users.insertOne({ ...raw('long'), age: Long.fromNumber(31) });
    expect((await client.queries.findUser({ name: 'int' }))?.age).toBe(30);
    expect((await client.queries.findUser({ name: 'long' }))?.age).toBe(31);
  });

  test('a value of the wrong type names the field', async () => {
    await users.insertOne(raw(42));
    const error = await client.queries.findUsers().then(() => null, (e: Error) => e);
    expect(error, 'a number was read as a string').not.toBeNull();
    expect(error!.message).toContain('name');
  });

  test('a missing required field names the field', async () => {
    await users.insertOne({ user_name: 'broken', tags: [], createdAt: new Date(0) });
    expect((await refused(client.queries.findUser({ name: 'broken' }))).message).toContain('status');
  });

  test('an unknown enum value names the value', async () => {
    await users.insertOne({ ...raw('enum'), status: 'DELETED' });
    expect((await refused(client.queries.findUser({ name: 'enum' }))).message).toContain('DELETED');
  });

  test('writes a date with an offset as the same instant', async () => {
    const id = await client.mutations.createUser(user('2026-04-01T12:00:00+02:00'));
    expect((await client.queries.findUser({ id }))?.createdAt).toBe('2026-04-01T10:00:00Z');
  });

  test('keeps the milliseconds of a date', async () => {
    const id = await client.mutations.createUser(user('2026-04-01T10:00:00.123Z'));
    expect((await client.queries.findUser({ id }))?.createdAt).toBe('2026-04-01T10:00:00.123Z');
  });

  test('a date below the millisecond is refused, not truncated', async () => {
    await refused(client.mutations.createUser(user('2026-04-01T10:00:00.123456Z')));
  });

  test('a date without an offset is refused', async () => {
    await refused(client.mutations.createUser(user('2026-04-01T10:00:00')));
    expect(await client.queries.countUsers()).toBe(3);
  });

  test('a text that is no date is refused', async () => {
    await refused(client.mutations.createUser(user('yesterday')));
    expect(await client.queries.countUsers()).toBe(3);
  });

  test('reads a date before 1970', async () => {
    await users.insertOne({ ...raw('old'), createdAt: new Date('1969-07-20T20:17:00Z') });
    expect((await client.queries.findUser({ name: 'old' }))?.createdAt).toBe('1969-07-20T20:17:00Z');
  });

  test('a malformed id is refused', async () => {
    await refused(client.queries.findUser({ id: 'not-an-id' }));
  });

  test('upserts with the id of the filter', async () => {
    const id = new ObjectId().toHexString();
    const result = await client.mutations.saveUser({ id }, {
      name: 'zed', status: UserStatus.Trial, createdAt: { setOnInsert: '2026-04-01T10:00:00Z' }, tags: { setOnInsert: ['new'] },
    });
    expect(result.upsertedId).toBe(id);
    expect((await client.queries.findUser({ id }))?.name).toBe('zed');
  });

  test('an upsert that inserts a document it cannot read back is refused', async () => {
    await refused(client.mutations.saveUser({ name: 'zed' }, { name: 'zed' }));
    expect(await client.queries.countUsers()).toBe(3);
  });

  test('a failed batch reports the ids it wrote', async () => {
    const complex = new ComplexClient(new ComplexAdapter(database));
    const cup = { sku: 'cup', title: 'Cup', price: '1.00', stock: 1 };
    const pen = { sku: 'pen', title: 'Pen', price: '1.00', stock: 1 };
    const error = await complex.mutations.createProducts([pen, cup, cup]).then(() => null, (e: unknown) => e);
    expect(error).toBeInstanceOf(GLDbException);
    expect((error as GLDbException).written).toEqual(['pen', 'cup']);
    expect((await complex.queries.findProducts()).map((p) => p.sku).sort()).toEqual(['cup', 'pen']);
  });

  test('pop returns null when nothing matches', async () => {
    expect(await client.mutations.popUser({ name: 'nobody' })).toBeNull();
    expect(await client.queries.countUsers()).toBe(3);
  });

  test('renaming to the same value still returns the document', async () => {
    expect((await client.mutations.renameUser({ id: BOB }, { name: 'bob' }))?.name).toBe('bob');
  });

  const seedNames = async () => {
    await users.deleteMany({});
    const missing: Record<string, unknown> = raw('x');
    delete missing.user_name;
    await users.insertMany([raw('bob'), raw('ann'), raw(null), missing]);
  };

  test('isNull combines with ne', async () => {
    await seedNames();
    expect(await names({ name: { ne: 'bob', isNull: false } })).toEqual(['ann']);
  });

  test('isNull combines with eq', async () => {
    await seedNames();
    expect(await names({ name: { eq: 'bob', isNull: true } })).toEqual([]);
  });

  test('an update with isNull and ne leaves the excluded document', async () => {
    await seedNames();
    await client.mutations.banUsers({ name: { ne: 'bob', isNull: false } }, { status: UserStatus.Banned });
    expect(await names({ status: UserStatus.Banned })).toEqual(['ann']);
  });
});
