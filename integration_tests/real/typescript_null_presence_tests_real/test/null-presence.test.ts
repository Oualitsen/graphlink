import { describe, expect, it } from 'vitest';
import { GraphLinkClient } from '../lib/generated/client/graph-link-client';
import { createFetchAdapter } from '../lib/generated/client/graph-link-adapters';
import { Color } from '../lib/generated/enums/color';
import { ProfileInput } from '../lib/generated/inputs/profile-input';

const client = new GraphLinkClient(createFetchAdapter('http://127.0.0.1:9937/graphql'));

async function received(profile: ProfileInput): Promise<Record<string, unknown>> {
  const response = await client.mutations.saveProfile({ profile });
  return JSON.parse(response.saveProfile);
}

describe('explicit null vs omitted', () => {
  it('omitted fields are not sent', async () => {
    expect(await received({})).toEqual({ name: 'missing', age: 'missing', color: 'missing', tags: 'missing', address: 'missing' });
  });

  it('an undefined field is not sent', async () => {
    expect(await received({ name: undefined, address: undefined })).toEqual({
      name: 'missing', age: 'missing', color: 'missing', tags: 'missing', address: 'missing',
    });
  });

  it('explicit nulls of every field kind are sent as null', async () => {
    expect(await received({ name: null, age: null, color: null, tags: null, address: null })).toEqual({
      name: 'null', age: 'null', color: 'null', tags: 'null', address: 'null',
    });
  });

  it('values are sent as they are', async () => {
    const sent = await received({ name: 'ann', age: 3, color: Color.Green, tags: ['a', 'b'], address: { street: 's' } });
    expect(sent.name).toBe('ann');
    expect(sent.age).toBe(3);
    expect(sent.color).toBe('GREEN');
    expect(sent.tags).toEqual(['a', 'b']);
    expect(sent.address).toEqual({ street: 's', city: 'missing' });
  });

  it('a null and an omitted field can sit in the same input', async () => {
    const sent = await received({ name: null, age: 7 });
    expect(sent.name).toBe('null');
    expect(sent.age).toBe(7);
    expect(sent.color).toBe('missing');
    expect(sent.tags).toBe('missing');
  });

  it('a nested input tells omitted from null as well', async () => {
    const sent = await received({ address: { street: null } });
    expect(sent.address).toEqual({ street: 'null', city: 'missing' });
  });
});
