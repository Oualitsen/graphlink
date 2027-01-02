import { readFileSync } from 'node:fs';
import { describe, expect, test } from 'vitest';
import { Appointment } from '../lib/clients/nulls/types/appointment.js';
import { Customer } from '../lib/clients/nulls/types/customer.js';

type Doc = Record<string, unknown>;

interface Case {
  name: string;
  type: string;
  store: Doc;
  toStore: Doc;
  toJson: Doc;
}

const models: Record<string, { fromStore(doc: Doc): any; toStore(value: any): Doc; toJson(value: any): Doc }> = { Customer, Appointment };

const table: { cases: Case[] } = JSON.parse(readFileSync('../fixtures/store_nulls_cases.json', 'utf8'));

const numberTags = ['$glLong', '$glInt', '$glDouble'];

const wire = (value: Doc): Doc =>
  JSON.parse(
    JSON.stringify(value, (_key, inner) => {
      const tag = inner !== null && typeof inner === 'object' ? numberTags.find((name) => typeof inner[name] === 'string') : undefined;
      return tag === undefined ? inner : Number(inner[tag]);
    }),
  );

describe('toStore writes the nulls toJson leaves out', () => {
  test.each(table.cases)('$name', (c) => {
    const model = models[c.type];
    const value = model.fromStore(c.store);
    expect(wire(model.toStore(value))).toStrictEqual(c.toStore);
    expect(wire(model.toJson(value))).toStrictEqual(c.toJson);
  });
});
