import { afterAll, beforeEach, describe, expect, test } from 'vitest';
import { Decimal128, ObjectId } from 'mongodb';
import { GLMongoAdapter } from '../lib/clients/complex/adapters/gl-mongo-adapter.js';
import { GraphLinkDataClient } from '../lib/clients/complex/client/graph-link-data-client.js';
import { GlCustomerSortField } from '../lib/clients/complex/enums/gl-customer-sort-field.js';
import { GlSortDirection } from '../lib/clients/complex/enums/gl-sort-direction.js';
import { OrderState } from '../lib/clients/complex/enums/order-state.js';
import { PhoneKind } from '../lib/clients/complex/enums/phone-kind.js';
import { Priority } from '../lib/clients/complex/enums/priority.js';
import { Status } from '../lib/clients/complex/enums/status.js';
import { CustomerFilter } from '../lib/clients/complex/inputs/customer-filter.js';
import type { CustomerInput } from '../lib/clients/complex/inputs/customer-input.js';
import type { OrderFilter } from '../lib/clients/complex/inputs/order-filter.js';
import { GLFindCustomersOptions } from '../lib/clients/complex/inputs/glfind-customers-options.js';
import { connect } from './mongo.js';

const REF_1 = '65f100000000000000000101';
const REF_2 = '65f100000000000000000102';
const REF_3 = '65f100000000000000000103';
const SINCE = '2026-04-01T10:00:00Z';
const AWKWARD = ['class', 'query', 'prefix', 'update', 'tag', 'value', 'key', 'filter', 'options', 'result', 'operators',
  'document', 'variables', 'adapter', 'sort'];

const { mongo, database } = connect('graphlink_ts_complex');
const client = new GraphLinkDataClient(new GLMongoAdapter(database));
afterAll(() => mongo.close());
let ann = '';
let bob = '';

const minimal = (name: string): CustomerInput => ({
  fullName: name, ratio: 0.5, balance: '1.00', since: '2025-01-01T00:00:00Z', refs: [], amounts: [], status: Status.Closed,
  priorities: [], nicknames: [], profile: { first: name, last: 'z' }, addresses: [],
});

const annInput = (): CustomerInput => ({
  ...minimal('ann'),
  default: true, class: 'class-v', new: 7, query: 'query-v', prefix: 'prefix-v', update: 'update-v', tag: 'tag-v', value: 'value-v',
  key: 'key-v', filter: 'filter-v', options: 'options-v', result: 'result-v', operators: 'operators-v', document: 'document-v',
  variables: 'variables-v', adapter: 'adapter-v', limit: 3, skip: 4, sort: 'sort-v',
  score: 10, big: 9000000000, ratio: 1.5, balance: '12.50', cents: 150, day: '2026-03-15', since: SINCE,
  ownerRef: REF_1, refs: [REF_1, REF_2], friendIds: ['f1', 'f2'], amounts: ['1.5', '2.25'], days: ['2026-01-01', '2026-02-01'],
  status: Status.Active, maybeStatus: Status.Suspended, priorities: [Priority.Low, Priority.High], nicknames: ['a', null],
  matrix: [[1, 2], [3]], shapes: [[{ x: 1, y: 2 }]],
  profile: { first: 'Ann', last: 'Lee', born: '1990-05-06', contact: { email: 'ann@example.com',
    phones: [{ number: '1', kind: PhoneKind.Mobile }, { number: '2', kind: PhoneKind.Home }] } },
  previous: { city: 'Nice', geo: { lat: 43.7, lng: 7.2 } },
  addresses: [{ city: 'Paris', zip: '75' }, { city: 'Lyon', zip: '69', labels: ['work'] }],
  tree: { label: 'root', children: [{ label: 'child', children: [{ label: 'leaf' }] }] },
});

beforeEach(async () => {
  await database.dropDatabase();
  ann = await client.mutations.createCustomer(annInput());
  bob = await client.mutations.createCustomer(minimal('bob'));
});

const customer = async (id: string) => (await client.queries.findCustomer({ id }))!;
const stored = async (id: string) => (await database.collection('customers').findOne({ _id: new ObjectId(id) }))!;
const names = async (filter: CustomerFilter | null) =>
  (await client.queries.findCustomers(filter, new GLFindCustomersOptions().sort(GlCustomerSortField.Name, GlSortDirection.Asc)))
    .map((c) => c.name);
async function matchesAnn(filter: CustomerFilter) {
  expect(await names(filter), JSON.stringify(CustomerFilter.toStore(filter))).toEqual(['ann']);
}

describe('the generated TypeScript client of schema/complex.graphql against MongoDB', () => {
  test('stores every type as its own BSON type', async () => {
    const document = await stored(ann);
    expect(document.full_name).toBe('ann');
    expect(document.ownerRef).toEqual(new ObjectId(REF_1));
    expect(document.refs).toEqual([new ObjectId(REF_1), new ObjectId(REF_2)]);
    expect(document.balance).toEqual(Decimal128.fromString('12.50'));
    expect(document.cents).toEqual(Decimal128.fromString('150'));
    expect(document.since).toBeInstanceOf(Date);
    expect(document.day).toBe('2026-03-15');
    expect(document.profile.born).toBeInstanceOf(Date);
    expect(document.profile.last_name).toBe('Lee');
    expect(document.previous.town).toBe('Nice');
    expect(document.big).toBe(9000000000);
  });

  test('stores fields with awkward names', async () => {
    const document = await stored(ann);
    for (const field of AWKWARD) expect(document[field], field).toBe(`${field}-v`);
  });

  test('reads back what was written', async () => {
    const found = await customer(ann);
    expect(found).toMatchObject({
      class: 'class-v', document: 'document-v', prefix: 'prefix-v', default: true, new: 7, big: 9000000000, balance: '12.50',
      cents: 150, day: '2026-03-15', since: SINCE, ownerRef: REF_1, refs: [REF_1, REF_2], amounts: ['1.5', '2.25'],
      nicknames: ['a', null], matrix: [[1, 2], [3]],
    });
    expect(found.shapes![0][0].y).toBe(2);
    expect(found.profile.born).toBe('1990-05-06');
    expect(found.profile.contact!.phones![1].kind).toBe(PhoneKind.Home);
    expect(found.tree!.children![0].children![0].label).toBe('leaf');
  });

  test('filters fields with awkward names', async () => {
    for (const field of ['class', 'query', 'prefix', 'update', 'tag', 'value', 'key', 'filter', 'options', 'operators', 'document', 'sort']) {
      await matchesAnn({ [field]: `${field}-v` } as CustomerFilter);
    }
    await matchesAnn({ default: true, new: 7, limit: 3, skip: 4 });
    await matchesAnn({ prefixFilter: { regex: '^prefix' } });
    await matchesAnn({ or: [{ query: 'query-v' }, { query: 'none' }] });
  });

  test('filters tagged values', async () => {
    await matchesAnn({ since: SINCE });
    await matchesAnn({ sinceFilter: { gt: '2026-01-01T00:00:00Z' } });
    await matchesAnn({ balance: '12.50' });
    await matchesAnn({ balanceFilter: { gt: '2' } });
    await matchesAnn({ centsFilter: { in: [150, 151] } });
    await matchesAnn({ day: '2026-03-15' });
    await matchesAnn({ dayFilter: { lte: '2026-03-15' } });
    await matchesAnn({ ownerRef: REF_1 });
    await matchesAnn({ ownerRefFilter: { in: [REF_1, REF_3] } });
    await matchesAnn({ refs: REF_2 });
    await matchesAnn({ refsFilter: { all: [REF_1, REF_2] } });
    await matchesAnn({ friendIds: 'f2' });
    await matchesAnn({ amounts: '2.25' });
    await matchesAnn({ days: '2026-02-01' });
    await matchesAnn({ bigFilter: { gt: 8000000000 } });
    await matchesAnn({ prioritiesFilter: { all: [Priority.Low, Priority.High] } });
    await matchesAnn({ maybeStatusFilter: { exists: true } });
  });

  test('filters embedded documents', async () => {
    await matchesAnn({ profile: { last: 'Lee', born: '1990-05-06' } });
    await matchesAnn({ previous: { geo: { lat: 43.7 } } });
    await matchesAnn({ addresses: { city: 'Lyon', zip: '69' } });
    expect(await names({ addresses: { city: 'Lyon', zip: '75' } })).toEqual([]);
    await matchesAnn({ addresses: { labels: 'work' } });
    await matchesAnn({ profile: { contact: { phones: { number: '2', kind: PhoneKind.Home } } } });
    expect(await names({ profile: { contact: { phones: { number: '2', kind: PhoneKind.Mobile } } } })).toEqual([]);
    await matchesAnn({ tree: { children: { label: 'child' } } });
    await matchesAnn({ tree: { children: { children: { label: 'leaf' } } } });
    await matchesAnn({ addresses: { or: [{ city: 'Paris' }, { city: 'none' }] } });
  });

  test('sorts by nested and tagged paths', async () => {
    for (const field of Object.values(GlCustomerSortField)) {
      expect(await client.queries.findCustomers(null, new GLFindCustomersOptions().sort(field, GlSortDirection.Asc))).toHaveLength(2);
    }
    const latest = await client.queries.findCustomers(null, new GLFindCustomersOptions().sort(GlCustomerSortField.Since, GlSortDirection.Desc));
    expect(latest[0].name).toBe('ann');
  });

  test('sets fields with awkward names', async () => {
    await client.mutations.updateCustomers({ id: bob }, { class: 'c', query: 'q', prefix: 'p', update: 'u', tag: 't', value: 'v', key: 'k',
      filter: 'f', options: 'o', result: 'r', operators: 'op', document: 'd', variables: 'va', adapter: 'a', sort: 's', default: false, new: 1 });
    expect(await customer(bob)).toMatchObject({ class: 'c', query: 'q', prefix: 'p', update: 'u', tag: 't', value: 'v', key: 'k', filter: 'f',
      options: 'o', result: 'r', operators: 'op', document: 'd', variables: 'va', adapter: 'a', sort: 's' });
  });

  test('patches tagged values and lists', async () => {
    await client.mutations.updateCustomers({ id: ann }, {
      balanceUpdate: { inc: '0.25' }, centsUpdate: { inc: 5 }, dayUpdate: { max: '2027-01-01' }, bigUpdate: { inc: 1 },
      refsUpdate: { addToSet: REF_3 }, amounts: ['9.99'], days: ['2030-01-01'], friendIdsUpdate: { pull: 'f1' },
      prioritiesUpdate: { pullAll: [Priority.Low] }, ownerRef: REF_2, matrix: [[9]], nicknames: [null, 'b'],
    });
    expect(await customer(ann)).toMatchObject({
      balance: '12.75', cents: 155, day: '2027-01-01', big: 9000000001, refs: [REF_1, REF_2, REF_3], amounts: ['9.99'],
      days: ['2030-01-01'], friendIds: ['f2'], priorities: [Priority.High], ownerRef: REF_2, matrix: [[9]], nicknames: [null, 'b'],
    });
    await client.mutations.updateCustomers({ id: ann }, { refsUpdate: { pull: REF_1 } });
    await client.mutations.updateCustomers({ id: ann }, { refsUpdate: { pullAll: [REF_2] } });
    expect((await customer(ann)).refs).toEqual([REF_3]);
  });

  test('patches embedded documents', async () => {
    await client.mutations.updateCustomers({ id: ann }, {
      profile: { born: '2000-01-01', contact: { email: 'new@example.com' } }, previous: { geo: { lat: 1 } },
    });
    const found = await customer(ann);
    expect(found.profile).toMatchObject({ born: '2000-01-01', last: 'Lee' });
    expect(found.profile.contact?.email).toBe('new@example.com');
    expect(found.profile.contact?.phones).toHaveLength(2);
    expect(found.previous?.geo).toEqual({ lat: 1, lng: 7.2 });
  });

  test('replaces and unsets embedded documents', async () => {
    await client.mutations.replaceCustomers({ id: ann }, { previous: { city: 'Lyon' } });
    const found = await customer(ann);
    expect(found.previous).toMatchObject({ city: 'Lyon', zip: null, geo: null });
    await client.mutations.updateCustomers({ id: ann }, { previousUpdate: { unset: true } });
    expect((await customer(ann)).previous).toBeNull();
    expect('previous' in (await stored(ann))).toBe(false);
  });

  test('guards all but the mutation that allows an empty filter', async () => {
    await expect(client.mutations.updateCustomers({}, { tag: 'all' })).rejects.toThrow('matches every document');
    expect((await client.mutations.updateAllCustomers(null, { tag: 'all' })).matched).toBe(2);
  });

  test('returns the document it updates or deletes', async () => {
    expect((await client.mutations.updateCustomer({ id: bob }, { tag: 'x' }))?.tag).toBe('x');
    expect((await client.mutations.deleteCustomer({ id: bob }))?.name).toBe('bob');
    expect(await client.queries.countCustomers()).toBe(1);
  });

  test('projects', async () => {
    const card = (await client.queries.customerCards({ id: ann }))[0];
    expect(card.class).toBe('class-v');
    expect(card.profile.last).toBe('Lee');
    expect(card.profile.contact!.phones![1].number).toBe('2');
    const places = (await client.queries.customerPlaces({ id: ann }))!;
    expect(places.previous?.city).toBe('Nice');
    expect(places.addresses[1].zip).toBe('69');
    expect(places.shapes![0][0].x).toBe(1);
    expect(places.tree!.children![0].label).toBe('child');
    const renamed = (await client.mutations.rename({ name: 'anna' }, { id: ann }))!;
    expect(renamed).toMatchObject({ name: 'anna', balance: '12.50', since: SINCE });
  });

  test('works with a string id', async () => {
    expect(await client.mutations.createProduct({ sku: 'pen', title: 'Pen', price: '1.20', stock: 5 })).toBe('pen');
    expect(await client.mutations.createProducts([{ sku: 'cup', title: 'Cup', price: '3', stock: 1 }])).toEqual(['cup']);
    expect((await client.queries.findProduct({ sku: 'pen' }))?.title).toBe('Pen');
    const inserted = await client.mutations.saveProduct({ sku: 'ink' }, { title: 'Ink', priceUpdate: { setOnInsert: '2' }, stockUpdate: { inc: 4 } });
    expect(inserted.upsertedId).toBe('ink');
    expect((await client.queries.findProduct({ sku: 'ink' }))?.stock).toBe(4);
  });

  test('works with an Int id', async () => {
    expect(await client.mutations.createCounter({ id: 5, hits: 1 })).toBe(5);
    expect((await client.mutations.hit({ id: 5 }, { hitsUpdate: { inc: 2 } }))?.hits).toBe(3);
    expect((await client.mutations.saveCounter({ id: 6 }, { hits: 1 })).upsertedId).toBe('6');
    expect((await client.queries.findCounter({ id: 6 }))?.id).toBe(6);
  });

  test('works with an entity that implements an interface', async () => {
    const id = await client.mutations.createOrder({ customerId: ann, createdAt: SINCE, state: OrderState.Draft,
      lines: [{ sku: 'pen', qty: 2, price: '1.20' }, { sku: 'cup', qty: 1, price: '3' }] });
    const expensive: OrderFilter = { lines: { sku: 'cup', priceFilter: { gte: '3' } } };
    expect((await client.queries.findOrders(expensive))[0].id).toBe(id);
    expect((await client.queries.orderLines(expensive))[0].lines[1].price).not.toBeNull();
    expect((await client.mutations.updateOrder({ id }, { state: OrderState.Paid }))?.state).toBe(OrderState.Paid);
  });

  test('works with an entity named Document', async () => {
    const id = await client.mutations.createDocument({ list: ['a'], map: 'm' });
    expect((await client.queries.findDocuments({ id, list: 'a' }))[0].map).toBe('m');
    expect(await client.mutations.updateDocument({ map: 'none' }, { map: 'x' })).toBeNull();
    expect((await client.mutations.deleteDocuments({ id })).deleted).toBe(1);
    expect(await client.queries.findDocuments()).toEqual([]);
  });
});
