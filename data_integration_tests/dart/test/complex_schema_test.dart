import 'package:data_store_tests/clients/complex.dart';
import 'package:decimal/decimal.dart';
import 'package:fixnum/fixnum.dart';
import 'package:mongo_dart/mongo_dart.dart';
import 'package:test/test.dart';

import 'mongo.dart';

const ref1 = '65f100000000000000000101';
const ref2 = '65f100000000000000000102';
const ref3 = '65f100000000000000000103';
const since = '2026-04-01T10:00:00Z';
const awkward = [
  'class', 'query', 'prefix', 'update', 'tag', 'value', 'key', 'filter', 'options', 'result', 'operators', 'document',
  'variables', 'adapter', 'sort'
];

Map<String, dynamic> minimal(String name) => {
      'fullName': name, 'ratio': 0.5, 'balance': '1.00', 'since': '2025-01-01T00:00:00Z', 'refs': [], 'amounts': [],
      'status': 'CLOSED', 'priorities': [], 'nicknames': [], 'profile': {'first': name, 'last': 'z'}, 'addresses': [],
    };

Map<String, dynamic> annInput() => {
      ...minimal('ann'),
      for (final field in awkward) field: '$field-v',
      'default': true, 'new': 7, 'limit': 3, 'skip': 4, 'score': 10, 'big': 9000000000, 'ratio': 1.5, 'balance': '12.50',
      'cents': '150', 'day': '2026-03-15', 'since': since, 'ownerRef': ref1, 'refs': [ref1, ref2], 'friendIds': ['f1', 'f2'],
      'amounts': ['1.5', '2.25'], 'days': ['2026-01-01', '2026-02-01'], 'status': 'ACTIVE', 'maybeStatus': 'SUSPENDED',
      'priorities': ['LOW', 'HIGH'], 'nicknames': ['a', null], 'matrix': [[1, 2], [3]],
      'shapes': [
        [
          {'x': 1, 'y': 2}
        ]
      ],
      'profile': {
        'first': 'Ann', 'last': 'Lee', 'born': '1990-05-06',
        'contact': {
          'email': 'ann@example.com',
          'phones': [
            {'number': '1', 'kind': 'MOBILE'},
            {'number': '2', 'kind': 'HOME'}
          ]
        }
      },
      'previous': {
        'city': 'Nice',
        'geo': {'lat': 43.7, 'lng': 7.2}
      },
      'addresses': [
        {'city': 'Paris', 'zip': '75'},
        {'city': 'Lyon', 'zip': '69', 'labels': ['work']}
      ],
      'tree': {
        'label': 'root',
        'children': [
          {
            'label': 'child',
            'children': [
              {'label': 'leaf'}
            ]
          }
        ]
      },
    };

void main() {
  late Db db;
  late GraphLinkDataClient client;
  late String ann, bob;

  setUp(() async {
    db = await connect('graphlink_dart_complex');
    client = GraphLinkDataClient(GLMongoAdapter(db));
    ann = await client.mutations.createCustomer(document: CustomerInput.fromJson(annInput()));
    bob = await client.mutations.createCustomer(document: CustomerInput.fromJson(minimal('bob')));
  });

  Future<Customer> customer(String id) async => (await client.queries.findCustomer(filter: CustomerFilter(id: id)))!;
  Future<Map<String, dynamic>> document(String id) => stored(db, 'customers', {'_id': oid(id)});
  Future<List<String>> names(CustomerFilter filter) async => [
        for (final c in await client.queries
            .findCustomers(filter: filter, options: GLFindCustomersOptions().sort(GlCustomerSortField.name, GlSortDirection.asc)))
          c.name
      ];
  Future<void> matchesAnn(CustomerFilter filter) async => expect(await names(filter), ['ann'], reason: '${filter.toStore()}');
  Future<void> update(String id, CustomerPatch patch) => client.mutations.updateCustomers(filter: CustomerFilter(id: id), patch: patch);

  test('stores every type as its own BSON type', () async {
    final stored = await document(ann);
    expect(stored['full_name'], 'ann');
    expect(stored['ownerRef'], oid(ref1));
    expect(stored['refs'], [oid(ref1), oid(ref2)]);
    expect(stored['balance'], isA<Decimal>());
    expect(stored['balance'], Decimal.parse('12.50'));
    expect(stored['cents'], Decimal.parse('150'));
    expect(stored['since'], isA<DateTime>());
    expect(stored['day'], '2026-03-15');
    expect((stored['profile'] as Map)['born'], isA<DateTime>());
    expect((stored['profile'] as Map)['last_name'], 'Lee');
    expect((stored['previous'] as Map)['town'], 'Nice');
    expect(stored['big'], Int64(9000000000), reason: 'mongo_dart reads a BSON long as an Int64');
  });

  test('stores fields with awkward names', () async {
    final stored = await document(ann);
    for (final field in awkward) {
      expect(stored[field], '$field-v', reason: field);
    }
  });

  test('reads back what was written', () async {
    final c = await customer(ann);
    expect([c.class_, c.document, c.prefix, c.default_, c.new_, c.big], ['class-v', 'document-v', 'prefix-v', true, 7, 9000000000]);
    expect(c.balance, '12.5', reason: 'mongo_dart reads a Decimal128 back without its trailing zeros');
    expect([c.cents, c.day, c.since, c.ownerRef], [150, '2026-03-15', since, ref1]);
    expect(c.refs, [ref1, ref2]);
    expect(c.amounts, ['1.5', '2.25']);
    expect(c.nicknames, ['a', null]);
    expect(c.matrix, [
      [1, 2],
      [3]
    ]);
    expect(c.shapes![0][0].y, 2);
    expect(c.profile.born, '1990-05-06');
    expect(c.profile.contact?.phones?[1].kind, PhoneKind.home);
    expect(c.tree?.children?[0].children?[0].label, 'leaf');
  });

  test('filters fields with awkward names', () async {
    for (final filter in const [
      CustomerFilter(class_: 'class-v'), CustomerFilter(query: 'query-v'), CustomerFilter(prefix: 'prefix-v'),
      CustomerFilter(update: 'update-v'), CustomerFilter(tag: 'tag-v'), CustomerFilter(value: 'value-v'),
      CustomerFilter(key: 'key-v'), CustomerFilter(filter: 'filter-v'), CustomerFilter(options: 'options-v'),
      CustomerFilter(operators: 'operators-v'), CustomerFilter(document: 'document-v'), CustomerFilter(sort: 'sort-v'),
      CustomerFilter(default_: true, new_: 7, limit: 3, skip: 4),
      CustomerFilter(prefixFilter: GlStringFilter(regex: '^prefix')),
      CustomerFilter(or: [CustomerFilter(query: 'query-v'), CustomerFilter(query: 'none')]),
    ]) {
      await matchesAnn(filter);
    }
  });

  test('filters tagged values', () async {
    for (final filter in const [
      CustomerFilter(since: since), CustomerFilter(sinceFilter: GlDateTimeFilter(gt: '2026-01-01T00:00:00Z')),
      CustomerFilter(balance: '12.50'), CustomerFilter(balanceFilter: GlBigDecimalFilter(gt: '2')),
      CustomerFilter(centsFilter: GlCentsFilter(in_: [150, 151])), CustomerFilter(day: '2026-03-15'),
      CustomerFilter(dayFilter: GlDateFilter(lte: '2026-03-15')), CustomerFilter(ownerRef: ref1),
      CustomerFilter(ownerRefFilter: GlRefFilter(in_: [ref1, ref3])), CustomerFilter(refs: ref2),
      CustomerFilter(refsFilter: GlRefListFilter(all: [ref1, ref2])), CustomerFilter(friendIds: 'f2'),
      CustomerFilter(amounts: '2.25'), CustomerFilter(days: '2026-02-01'), CustomerFilter(bigFilter: GlLongFilter(gt: 8000000000)),
      CustomerFilter(prioritiesFilter: GlPriorityListFilter(all: [Priority.low, Priority.high])),
      CustomerFilter(maybeStatusFilter: GlStatusFilter(isNull: false)),
    ]) {
      await matchesAnn(filter);
    }
  });

  test('filters embedded documents', () async {
    await matchesAnn(const CustomerFilter(profile: ProfileFilter(last: 'Lee', born: '1990-05-06')));
    await matchesAnn(const CustomerFilter(previous: AddressFilter(geo: GeoFilter(lat: 43.7))));
    await matchesAnn(const CustomerFilter(addresses: AddressFilter(city: 'Lyon', zip: '69')));
    expect(await names(const CustomerFilter(addresses: AddressFilter(city: 'Lyon', zip: '75'))), isEmpty);
    await matchesAnn(const CustomerFilter(addresses: AddressFilter(labels: 'work')));
    CustomerFilter phone(String number, PhoneKind kind) =>
        CustomerFilter(profile: ProfileFilter(contact: ContactFilter(phones: PhoneFilter(number: number, kind: kind))));
    await matchesAnn(phone('2', PhoneKind.home));
    expect(await names(phone('2', PhoneKind.mobile)), isEmpty);
    await matchesAnn(const CustomerFilter(tree: NodeFilter(children: NodeFilter(label: 'child'))));
    await matchesAnn(const CustomerFilter(tree: NodeFilter(children: NodeFilter(children: NodeFilter(label: 'leaf')))));
    await matchesAnn(
        const CustomerFilter(addresses: AddressFilter(or: [AddressFilter(city: 'Paris'), AddressFilter(city: 'none')])));
  });

  test('sorts by nested and tagged paths', () async {
    for (final field in GlCustomerSortField.values) {
      final options = GLFindCustomersOptions().sort(field, GlSortDirection.asc);
      expect(await client.queries.findCustomers(options: options), hasLength(2), reason: field.store);
    }
    final latest = GLFindCustomersOptions().sort(GlCustomerSortField.since, GlSortDirection.desc);
    expect((await client.queries.findCustomers(options: latest)).first.name, 'ann');
  });

  test('sets fields with awkward names', () async {
    await update(
        bob,
        const CustomerPatch(
            class_: 'c', query: 'q', prefix: 'p', update: 'u', tag: 't', value: 'v', key: 'k', filter: 'f', options: 'o',
            result: 'r', operators: 'op', document: 'd', variables: 'va', adapter: 'a', sort: 's', default_: false, new_: 1));
    final c = await customer(bob);
    expect([c.class_, c.query, c.prefix, c.update, c.tag, c.value, c.key, c.filter, c.options, c.result, c.operators],
        ['c', 'q', 'p', 'u', 't', 'v', 'k', 'f', 'o', 'r', 'op']);
    expect([c.document, c.variables, c.adapter, c.sort, c.default_, c.new_], ['d', 'va', 'a', 's', false, 1]);
  });

  test('patches tagged values and lists', () async {
    await update(
        ann,
        const CustomerPatch(
          balanceUpdate: GlBigDecimalRequiredUpdate(inc: '0.25'),
          centsUpdate: GlCentsUpdate(inc: 5),
          dayUpdate: GlDateUpdate(max: '2027-01-01'),
          bigUpdate: GlLongUpdate(inc: 1),
          refsUpdate: GlRefListRequiredUpdate(addToSet: ref3),
          amounts: ['9.99'],
          days: ['2030-01-01'],
          friendIdsUpdate: GlidListUpdate(pull: 'f1'),
          prioritiesUpdate: GlPriorityListRequiredUpdate(pullAll: [Priority.low]),
          ownerRef: ref2,
          matrix: [
            [9]
          ],
          nicknames: [null, 'b'],
        ));
    final c = await customer(ann);
    expect([c.balance, c.cents, c.day, c.big, c.ownerRef], ['12.75', 155, '2027-01-01', 9000000001, ref2]);
    expect(c.refs, [ref1, ref2, ref3]);
    expect([c.amounts, c.days, c.friendIds, c.priorities, c.nicknames], [
      ['9.99'],
      ['2030-01-01'],
      ['f2'],
      [Priority.high],
      [null, 'b']
    ]);
    expect(c.matrix, [
      [9]
    ]);
    await update(ann, const CustomerPatch(refsUpdate: GlRefListRequiredUpdate(pull: ref1)));
    await update(ann, const CustomerPatch(refsUpdate: GlRefListRequiredUpdate(pullAll: [ref2])));
    expect((await customer(ann)).refs, [ref3]);
  });

  test('patches embedded documents', () async {
    await update(
        ann,
        const CustomerPatch(
            profile: ProfilePatch(born: '2000-01-01', contact: ContactPatch(email: 'new@example.com')),
            previous: AddressPatch(geo: GeoPatch(lat: 1))));
    final c = await customer(ann);
    expect([c.profile.born, c.profile.last, c.profile.contact?.email], ['2000-01-01', 'Lee', 'new@example.com']);
    expect(c.profile.contact?.phones, hasLength(2));
    expect([c.previous?.geo?.lat, c.previous?.geo?.lng], [1, 7.2]);
  });

  test('replaces and unsets embedded documents', () async {
    await client.mutations
        .replaceCustomers(filter: CustomerFilter(id: ann), patch: const CustomerReplace(previous: AddressInput(city: 'Lyon')));
    final previous = (await customer(ann)).previous!;
    expect([previous.city, previous.zip, previous.geo], ['Lyon', null, null]);
    await update(ann, const CustomerPatch(previousUpdate: GlAddressUpdate(unset: true)));
    expect((await customer(ann)).previous, isNull);
    expect((await document(ann)).containsKey('previous'), isFalse);
  });

  test('guards all but the mutation that allows an empty filter', () async {
    await expectLater(client.mutations.updateCustomers(filter: const CustomerFilter(), patch: const CustomerPatch(tag: 'all')),
        throwsA(isA<GLDbException>().having((e) => e.message, 'message', contains('matches every document'))));
    expect((await client.mutations.updateAllCustomers(patch: const CustomerPatch(tag: 'all'))).matched, 2);
  });

  test('returns the document it updates or deletes', () async {
    expect((await client.mutations.updateCustomer(filter: CustomerFilter(id: bob), patch: const CustomerPatch(tag: 'x')))?.tag, 'x');
    expect((await client.mutations.deleteCustomer(filter: CustomerFilter(id: bob)))?.name, 'bob');
    expect(await client.queries.countCustomers(), 1);
  });

  test('projects', () async {
    final card = (await client.queries.customerCards(filter: CustomerFilter(id: ann))).single;
    expect([card.class_, card.profile.last, card.profile.contact?.phones?[1].number], ['class-v', 'Lee', '2']);
    final places = (await client.queries.customerPlaces(filter: CustomerFilter(id: ann)))!;
    expect(places.previous?.city, 'Nice');
    expect(places.addresses[1].zip, '69');
    expect(places.shapes![0][0].x, 1);
    expect(places.tree?.children?[0].label, 'child');
    final renamed = (await client.mutations.rename(patch: const CustomerPatch(name: 'anna'), filter: CustomerFilter(id: ann)))!;
    expect([renamed.name, renamed.balance, renamed.since], ['anna', '12.5', since]);
  });

  test('works with a string id', () async {
    final m = client.mutations;
    expect(await m.createProduct(document: const ProductInput(sku: 'pen', title: 'Pen', price: '1.20', stock: 5)), 'pen');
    expect(await m.createProducts(documents: const [ProductInput(sku: 'cup', title: 'Cup', price: '3', stock: 1)]), ['cup']);
    expect((await client.queries.findProduct(filter: const ProductFilter(sku: 'pen')))?.title, 'Pen');
    final inserted = await m.saveProduct(
        filter: const ProductFilter(sku: 'ink'),
        patch: const ProductPatch(
            title: 'Ink', priceUpdate: GlBigDecimalRequiredUpdate(setOnInsert: '2'), stockUpdate: GlIntRequiredUpdate(inc: 4)));
    expect(inserted.upsertedId, 'ink');
    expect((await client.queries.findProduct(filter: const ProductFilter(sku: 'ink')))?.stock, 4);
  });

  test('works with an int id', () async {
    final m = client.mutations;
    expect(await m.createCounter(document: const CounterInput(id: 5, hits: 1)), 5);
    expect((await m.hit(filter: const CounterFilter(id: 5), patch: const CounterPatch(hitsUpdate: GlLongRequiredUpdate(inc: 2))))?.hits, 3);
    expect((await m.saveCounter(filter: const CounterFilter(id: 6), patch: const CounterPatch(hits: 1))).upsertedId, '6');
    expect((await client.queries.findCounter(filter: const CounterFilter(id: 6)))?.id, 6);
  });

  test('works with an entity that implements an interface', () async {
    final id = await client.mutations.createOrder(
        document: OrderInput(customerId: ann, createdAt: since, state: OrderState.draft, lines: const [
      LineInput(sku: 'pen', qty: 2, price: '1.20'),
      LineInput(sku: 'cup', qty: 1, price: '3'),
    ]));
    const expensive = OrderFilter(lines: LineFilter(sku: 'cup', priceFilter: GlBigDecimalFilter(gte: '3')));
    expect((await client.queries.findOrders(filter: expensive)).single.id, id);
    expect((await client.queries.orderLines(filter: expensive)).single.lines[1].sku, 'cup');
    expect(
        (await client.mutations.updateOrder(filter: OrderFilter(id: id), patch: const OrderPatch(state: OrderState.paid)))?.state,
        OrderState.paid);
  });

  test('works with an entity named Document', () async {
    final id = await client.mutations.createDocument(document: const DocumentInput(list: ['a'], map: 'm'));
    expect((await client.queries.findDocuments(filter: DocumentFilter(id: id, list: 'a'))).single.map, 'm');
    expect(await client.mutations.updateDocument(filter: const DocumentFilter(map: 'none'), patch: const DocumentPatch(map: 'x')), isNull);
    expect((await client.mutations.deleteDocuments(filter: DocumentFilter(id: id))).deleted, 1);
    expect(await client.queries.findDocuments(), isEmpty);
  });
}
