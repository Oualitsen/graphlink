import { readFileSync } from 'node:fs';
import { afterAll, describe, expect, test } from 'vitest';
import { Decimal128, Long, ObjectId } from 'mongodb';
import { GLMongoAdapter } from '../lib/clients/users/adapters/gl-mongo-adapter.js';
import { GLDbBinder } from '../lib/clients/users/client/graph-link-data.js';
import { connect, seed } from './mongo.js';

type Json = Record<string, any>;
const ANY = '*';
const { mongo, database } = connect('graphlink_ts_command_contract');
const cases: { commands: Json[] } = JSON.parse(readFileSync('../cases/binder_cases.json', 'utf8'));
afterAll(() => mongo.close());

/** Numbers by value, and every BSON type in the Extended JSON form of the table. */
function comparable(value: unknown): unknown {
  if (value instanceof ObjectId) return { $oid: value.toHexString() };
  if (value instanceof Date) return { $date: value.toISOString().replace('.000Z', 'Z') };
  if (value instanceof Decimal128) return { $numberDecimal: value.toString() };
  if (value instanceof Long) return value.toString();
  if (typeof value === 'number') return String(value);
  if (Array.isArray(value)) return value.map(comparable);
  if (value !== null && typeof value === 'object') {
    const object = value as Json;
    const keys = Object.keys(object);
    if (keys.length === 1 && keys[0] === '$numberLong') return String(object.$numberLong);
    return Object.fromEntries(keys.map((key) => [key, comparable(object[key])]));
  }
  return value;
}

describe('command contract', () => {
  test('expected commands behave on a real database', async () => {
    for (const c of cases.commands) {
      await database.dropDatabase();
      for (const [collection, documents] of Object.entries(seed())) await database.collection(collection).insertMany(documents);
      if (c.error !== undefined) {
        const failure = await new GLMongoAdapter(database).execute(c.command).then(() => null, (e: unknown) => e);
        expect((failure as { kind?: string }).kind, c.name).toBe(c.error);
        continue;
      }
      const actual: Json = await new GLMongoAdapter(database).execute(c.command);
      for (const key of ['upsertedId', 'insertedId']) {
        if (c.result[key] === ANY) {
          expect(actual[key], c.name).not.toBeNull();
          actual[key] = ANY;
        }
      }
      expect(comparable(actual), c.name).toEqual(comparable(c.result));
      const collection = c.collection ?? 'users';
      if (c.after !== undefined) {
        const stored = await database.collection(collection).find().sort({ _id: 1 }).toArray();
        expect(comparable(stored), c.name).toEqual(comparable(c.after));
      }
      for (const [path, type] of Object.entries<string>(c.types?.[collection] ?? {})) {
        const wrong = await database.collection(collection).countDocuments({ [path]: { $exists: true, $not: { $type: type } } });
        expect(wrong, `${c.name}: ${collection}.${path} is not of type ${type}`).toBe(0);
      }
    }
  });

  test('plan and vars bind to the command', () => {
    for (const c of cases.commands) expect(GLDbBinder.bind(c.plan, c.vars), c.name).toEqual(c.command);
  });
});
