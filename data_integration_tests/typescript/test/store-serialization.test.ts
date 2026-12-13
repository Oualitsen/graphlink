import { readFileSync } from 'node:fs';
import { describe, expect, test } from 'vitest';
import { Appointment } from '../lib/generated/types/appointment.js';
import { Counter } from '../lib/generated/types/counter.js';
import { Customer } from '../lib/generated/types/customer.js';
import { GLDbErrorKind, GLDbException } from '../lib/generated/client/graph-link-store.js';

type Doc = Record<string, unknown>;

interface Case {
  name: string;
  type: string;
  store: Doc;
  toStore?: Doc;
  json: Doc;
}

interface Model<T> {
  fromStore(doc: Doc): T;
  toStore(value: T): Doc;
  fromJson(doc: Doc): T;
  toJson(value: T): Doc;
}

const models: Record<string, Model<any>> = { Customer, Counter, Appointment };

const table: { cases: Case[]; invalid: Case[]; unwritable: Case[]; writable: Case[] } = JSON.parse(
  readFileSync(process.env.FIXTURES ?? '../fixtures/store_cases.json', 'utf8'),
);

const expectKind = (body: () => unknown, kind: GLDbErrorKind): void => {
  try {
    body();
  } catch (error) {
    expect(error).toBeInstanceOf(GLDbException);
    expect((error as GLDbException).kind).toBe(kind);
    return;
  }
  throw new Error('expected a GLDbException');
};

const numberTags = ['$numberLong', '$numberInt', '$numberDouble'];

/** Through JSON text, as an adapter or an API would see the map; a number tag reads as its number, as the driver returns it. */
const wire = (value: Doc): Doc =>
  JSON.parse(
    JSON.stringify(value, (_key, inner) => {
      const tag = inner !== null && typeof inner === 'object' ? numberTags.find((name) => typeof inner[name] === 'string') : undefined;
      return tag === undefined ? inner : Number(inner[tag]);
    }),
  );

/** A missing key equals a null one. */
function normalize(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(normalize);
  if (value !== null && typeof value === 'object') {
    return Object.fromEntries(
      Object.entries(value)
        .filter(([, v]) => v !== null && v !== undefined)
        .map(([k, v]) => [k, normalize(v)]),
    );
  }
  return value;
}

describe('documents round trip', () => {
  test.each(table.cases)('$name', (c) => {
    const model = models[c.type];
    const value = model.fromStore(c.store);
    const expected = normalize(c.toStore ?? c.store);
    expect(normalize(wire(model.toStore(value)))).toStrictEqual(expected);
    expect(normalize(wire(model.toJson(value)))).toStrictEqual(normalize(c.json));
    expect(normalize(wire(model.toStore(model.fromStore(wire(model.toStore(value))))))).toStrictEqual(expected);
    expect(normalize(wire(model.toStore(model.fromJson(wire(model.toJson(value))))))).toStrictEqual(expected);
  });
});

describe('an unknown enum value from the API cannot be stored', () => {
  test.each(table.unwritable)('$name', (c) => {
    const model = models[c.type];
    const value = model.fromJson(c.json);
    expectKind(() => model.toStore(value), GLDbErrorKind.INVALID_ARGUMENT);
  });
});

describe('edge values can be stored', () => {
  test.each(table.writable)('$name', (c) => {
    const model = models[c.type];
    expect(() => model.toStore(model.fromJson(c.json))).not.toThrow();
  });
});

describe('invalid documents are rejected', () => {
  test.each(table.invalid)('$name', (c) => {
    expectKind(() => models[c.type].fromStore(c.store), GLDbErrorKind.DECODE);
  });
});
