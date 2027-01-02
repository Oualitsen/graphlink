import { describe, expect, it } from 'vitest';
import { createFetchAdapter } from '../lib/generated/client/graph-link-adapters';
import { GraphLinkClient } from '../lib/generated/client/graph-link-client';
import { Color } from '../lib/generated/enums/color';
import { ContactInput } from '../lib/generated/inputs/contact-input';
import { LookupInput } from '../lib/generated/inputs/lookup-input';
import { ProfileInput } from '../lib/generated/inputs/profile-input';
import { GraphLinkClient as NullsClient } from '../lib/with_nulls/generated/client/graph-link-client';

const url = 'http://127.0.0.1:9905/graphql';
const client = new GraphLinkClient(createFetchAdapter(url));
const nullsClient = new NullsClient(createFetchAdapter(url));

const address = { street: 'missing', city: 'null' };

const undefinedProfile = (): ProfileInput => ({
  name: undefined, age: undefined, color: undefined, tags: undefined, address: undefined,
  nickname: undefined, score: undefined, mood: undefined, aliases: undefined, home: undefined,
});

const nullProfile = (): ProfileInput => ({
  name: null, age: null, color: null, tags: null, address: null,
  nickname: null, score: null, mood: null, aliases: null, home: null,
});

const emptyProfiles = (): ProfileInput[] => [{}, undefinedProfile(), nullProfile()];

const emptyContacts = (): ContactInput[] => [
  { reference: 'r' },
  { reference: 'r', email: undefined, phone: undefined, fax: undefined, color: undefined, labels: undefined, address: undefined },
  { reference: 'r', email: null, phone: null, fax: null, color: null, labels: null, address: null },
];

async function profile(input: ProfileInput): Promise<any> {
  return JSON.parse((await client.mutations.saveProfile({ profile: input })).saveProfile);
}

async function contact(input: ContactInput): Promise<any> {
  return JSON.parse((await client.mutations.saveContact({ contact: input })).saveContact);
}

describe('inputs', () => {
  it('a null is left out by default and written with the directive on the field', async () => {
    for (const input of emptyProfiles()) {
      expect(await profile(input)).toEqual({
        name: 'missing', age: 'missing', color: 'missing', tags: 'missing', address: 'missing',
        nickname: 'null', score: 'null', mood: 'null', aliases: 'null', home: 'null',
      });
    }
  });

  it('with the directive on the input every null is written but the opted out one', async () => {
    for (const input of emptyContacts()) {
      expect(await contact(input)).toEqual({
        reference: 'r', email: 'null', phone: 'null', fax: 'missing', color: 'null', labels: 'null', address: 'null',
      });
    }
  });

  it('a nested input follows its own directives', async () => {
    for (const nested of [{}, { street: undefined, city: undefined }, { street: null, city: null }]) {
      const sent = await profile({ address: nested, home: nested });
      expect(sent.address).toEqual(address);
      expect(sent.home).toEqual(address);
      expect((await contact({ reference: 'r', address: nested })).address).toEqual(address);
    }
  });

  it('values are sent as they are', async () => {
    const sent = await profile({
      name: 'ann', age: 3, color: Color.Green, tags: ['a', 'b'], address: { street: 's', city: 'c' },
      nickname: 'an', score: 0, mood: Color.Red, aliases: [],
    });
    expect(sent).toEqual({
      name: 'ann', age: 3, color: 'GREEN', tags: ['a', 'b'], address: { street: 's', city: 'c' },
      nickname: 'an', score: 0, mood: 'RED', aliases: [], home: 'null',
    });
  });

  it('a null inside a list is written', async () => {
    expect((await contact({ reference: 'r', labels: ['a', null] })).labels).toEqual(['a', null]);
  });

  it('a oneOf input leaves nulls out', async () => {
    const inputs: LookupInput[] = [{ email: 'e' }, { email: 'e', phone: undefined }, { email: 'e', phone: null }];
    for (const by of inputs) {
      const sent = await client.mutations.lookup({ by });
      expect(JSON.parse(sent.lookup)).toEqual({ email: 'e', phone: 'missing' });
    }
  });
});

describe('arguments', () => {
  const unset = [
    { id: 'i' },
    { id: 'i', term: undefined, limit: undefined, color: undefined, tags: undefined, filter: undefined },
    { id: 'i', term: null, limit: null, color: null, tags: null, filter: null },
  ];

  it('a null argument is left out unless the schema argument carries the directive', async () => {
    for (const args of unset) {
      const sent = await client.queries.searchProfiles(args);
      expect(JSON.parse(sent.searchProfiles)).toEqual({
        term: 'missing', limit: 'null', color: 'missing', tags: 'null', filter: 'missing', id: 'i',
      });
    }
  });

  it('argument values are sent as they are', async () => {
    const sent = await client.queries.searchProfiles({
      term: 't', limit: 2, color: Color.Red, tags: ['x'], filter: { street: 's' }, id: 'i',
    });
    expect(JSON.parse(sent.searchProfiles)).toEqual({
      term: 't', limit: 2, color: 'RED', tags: ['x'], filter: { street: 's', city: 'null' }, id: 'i',
    });
  });

  it('a hand written operation follows the config only', async () => {
    for (const args of [{ id: 'i' }, { id: 'i', term: undefined, limit: undefined }, { id: 'i', term: null, limit: null }]) {
      const sent = JSON.parse((await client.queries.searchByHand(args)).searchProfiles);
      expect(sent.term).toBe('missing');
      expect(sent.limit).toBe('missing');
    }
  });

  it('a cached query does not bring a left out variable back', async () => {
    for (const args of [{ id: 'i' }, { id: 'i', term: undefined, limit: undefined }, { id: 'i', term: null, limit: null }]) {
      // A client of its own, so that every call reaches the server.
      const fresh = new GraphLinkClient(createFetchAdapter(url));
      const sent = await fresh.queries.cachedSearch(args);
      expect(JSON.parse(sent.cachedSearch)).toEqual({ term: 'missing', limit: 'null', id: 'i' });
    }
  });

  it('arguments grouped into an input keep their directive', async () => {
    const absent = await client.queries.directory({});
    expect(JSON.parse(absent.directory.entries)).toEqual({ entriesFilter: 'missing', entriesPage: 'missing' });
    for (const fieldArgs of [{}, { entriesFilter: null, entriesPage: null }, { entriesFilter: undefined, entriesPage: undefined }]) {
      const empty = await client.queries.directory({ fieldArgs });
      expect(JSON.parse(empty.directory.entries)).toEqual({ entriesFilter: 'missing', entriesPage: 'null' });
    }
  });
});

describe('the same schema with includeNulls', () => {
  const nestedNulls = { street: 'null', city: 'null' };

  it('every nullable field is written', async () => {
    for (const input of [{ address: {} }, { ...undefinedProfile(), address: { street: undefined } }]) {
      const sent = await nullsClient.mutations.saveProfile({ profile: input });
      expect(JSON.parse(sent.saveProfile)).toEqual({
        name: 'null', age: 'null', color: 'null', tags: 'null', address: nestedNulls,
        nickname: 'null', score: 'null', mood: 'null', aliases: 'null', home: 'null',
      });
    }
  });

  it('a field with if: false is still left out', async () => {
    for (const input of emptyContacts()) {
      const sent = JSON.parse((await nullsClient.mutations.saveContact({ contact: input })).saveContact);
      expect(sent.fax).toBe('missing');
      expect(sent.email).toBe('null');
    }
  });

  it('a oneOf input still leaves nulls out', async () => {
    for (const by of [{ phone: 'p' }, { phone: 'p', email: null }, { phone: 'p', email: undefined }]) {
      const sent = await nullsClient.mutations.lookup({ by });
      expect(JSON.parse(sent.lookup)).toEqual({ email: 'missing', phone: 'p' });
    }
  });

  it('every nullable argument is written', async () => {
    const nulls = { term: 'null', limit: 'null', color: 'null', tags: 'null', filter: 'null', id: 'i' };
    for (const args of [{ id: 'i' }, { id: 'i', term: undefined, filter: undefined }, { id: 'i', term: null, filter: null }]) {
      expect(JSON.parse((await nullsClient.queries.searchProfiles(args)).searchProfiles)).toEqual(nulls);
    }
    const byHand = JSON.parse((await nullsClient.queries.searchByHand({ id: 'i' })).searchProfiles);
    expect(byHand.term).toBe('null');
    expect(byHand.limit).toBe('null');
    const cached = await nullsClient.queries.cachedSearch({ id: 'i', term: undefined });
    expect(JSON.parse(cached.cachedSearch)).toEqual({ term: 'null', limit: 'null', id: 'i' });
    const entries = await nullsClient.queries.directory({ fieldArgs: {} });
    expect(JSON.parse(entries.directory.entries)).toEqual({ entriesFilter: 'null', entriesPage: 'null' });
  });
});

describe('arguments with a default', () => {
  it('a null is sent with the directive, and means the default without it', async () => {
    const sent = await client.queries.withDefaults({ limit: null, plain: null, tags: null, plainTags: null, id: 'i' });
    expect(JSON.parse(sent.withDefaults)).toEqual({ limit: 'null', plain: 10, tags: 'null', plainTags: ['a'], id: 'i' });
    const grouped = await client.queries.catalog({ fieldArgs: { itemsSize: null } });
    expect(JSON.parse(grouped.catalog.items)).toEqual({ itemsSize: 'null' });
  });

  it('an argument left out takes its default', async () => {
    for (const args of [{ id: 'i' }, { id: 'i', limit: undefined, plain: undefined, tags: undefined, plainTags: undefined }]) {
      const sent = await client.queries.withDefaults(args);
      expect(JSON.parse(sent.withDefaults)).toEqual({ limit: 10, plain: 10, tags: ['a'], plainTags: ['a'], id: 'i' });
    }
    for (const fieldArgs of [{}, { itemsSize: undefined }]) {
      const grouped = await client.queries.catalog({ fieldArgs });
      expect(JSON.parse(grouped.catalog.items)).toEqual({ itemsSize: 'missing' });
    }
  });
});

describe('variables of a hand written operation', () => {
  it('follow their own directive', async () => {
    for (const args of [{ id: 'i', tags: null }, { id: 'i', term: null, limit: null, color: null, tags: null, filter: null }]) {
      const sent = await client.queries.searchWithDirectives(args);
      expect(JSON.parse(sent.searchProfiles)).toEqual({
        term: 'null', limit: 'missing', color: 'missing', tags: 'null', filter: 'null', id: 'i',
      });
    }
    const values = await client.queries.searchWithDirectives({ term: 't', color: Color.Red, filter: {}, id: 'i' });
    expect(JSON.parse(values.searchProfiles)).toEqual({
      term: 't', limit: 'missing', color: 'RED', tags: ['a'], filter: address, id: 'i',
    });
  });

  it('follow it in a cached query', async () => {
    const sent = await client.queries.cachedWithDirectives({ id: 'i' });
    expect(JSON.parse(sent.cachedSearch)).toEqual({ term: 'null', limit: 'missing', id: 'i' });
  });

  it('opt out of includeNulls', async () => {
    const sent = await nullsClient.queries.searchWithDirectives({ id: 'i', tags: null });
    expect(JSON.parse(sent.searchProfiles)).toEqual({
      term: 'null', limit: 'null', color: 'missing', tags: 'null', filter: 'null', id: 'i',
    });
  });
});
