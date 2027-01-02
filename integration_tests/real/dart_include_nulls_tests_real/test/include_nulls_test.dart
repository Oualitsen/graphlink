import 'dart:convert';

import 'package:graphlink_dart_include_nulls_real_tests/generated/graphlink.dart';
import 'package:graphlink_dart_include_nulls_real_tests/with_nulls/generated/graphlink.dart' as with_nulls;
import 'package:test/test.dart';

const _url = 'http://127.0.0.1:9908/graphql';

Map<String, dynamic> _report(String text) => jsonDecode(text) as Map<String, dynamic>;

const _address = {'street': 'missing', 'city': 'null'};

void main() {
  late GraphLinkClient client;
  late with_nulls.GraphLinkClient nullsClient;

  setUp(() {
    client = GraphLinkClient.withHttp(url: _url);
    nullsClient = with_nulls.GraphLinkClient.withHttp(url: _url);
  });

  Future<Map<String, dynamic>> profile(ProfileInput input) async =>
      _report((await client.mutations.saveProfile(profile: input)).saveProfile);

  Future<Map<String, dynamic>> contact(ContactInput input) async =>
      _report((await client.mutations.saveContact(contact: input)).saveContact);

  group('inputs', () {
    test('a null is left out by default and written with the directive on the field', () async {
      expect(await profile(ProfileInput()), {
        'name': 'missing',
        'age': 'missing',
        'color': 'missing',
        'tags': 'missing',
        'address': 'missing',
        'nickname': 'null',
        'score': 'null',
        'mood': 'null',
        'aliases': 'null',
        'home': 'null',
      });
    });

    test('with the directive on the input every null is written but the opted out one', () async {
      expect(await contact(ContactInput(reference: 'r')), {
        'reference': 'r',
        'email': 'null',
        'phone': 'null',
        'fax': 'missing',
        'color': 'null',
        'labels': 'null',
        'address': 'null',
      });
    });

    test('a nested input follows its own directives', () async {
      final sent = await profile(ProfileInput(address: AddressInput(), home: AddressInput()));
      expect(sent['address'], _address);
      expect(sent['home'], _address);
      expect((await contact(ContactInput(reference: 'r', address: AddressInput())))['address'], _address);
    });

    test('values are sent as they are', () async {
      final sent = await profile(ProfileInput(
        name: 'ann',
        age: 3,
        color: Color.green,
        tags: ['a', 'b'],
        address: AddressInput(street: 's', city: 'c'),
        nickname: 'an',
        score: 0,
        mood: Color.red,
        aliases: [],
      ));
      expect(sent, {
        'name': 'ann',
        'age': 3,
        'color': 'GREEN',
        'tags': ['a', 'b'],
        'address': {'street': 's', 'city': 'c'},
        'nickname': 'an',
        'score': 0,
        'mood': 'RED',
        'aliases': [],
        'home': 'null',
      });
    });

    test('a null inside a list is written', () async {
      expect((await contact(ContactInput(reference: 'r', labels: ['a', null])))['labels'], ['a', null]);
    });

    test('a oneOf input leaves nulls out', () async {
      final sent = await client.mutations.lookup(by: LookupInput(email: 'e'));
      expect(_report(sent.lookup), {'email': 'e', 'phone': 'missing'});
    });
  });

  group('arguments', () {
    test('a null argument is left out unless the schema argument carries the directive', () async {
      final sent = await client.queries.searchProfiles(id: 'i');
      expect(_report(sent.searchProfiles),
          {'term': 'missing', 'limit': 'null', 'color': 'missing', 'tags': 'null', 'filter': 'missing', 'id': 'i'});
    });

    test('argument values are sent as they are', () async {
      final sent = await client.queries.searchProfiles(
          term: 't', limit: 2, color: Color.red, tags: ['x'], filter: AddressInput(street: 's'), id: 'i');
      expect(_report(sent.searchProfiles), {
        'term': 't',
        'limit': 2,
        'color': 'RED',
        'tags': ['x'],
        'filter': {'street': 's', 'city': 'null'},
        'id': 'i',
      });
    });

    test('a hand written variable without the directive follows the config', () async {
      final sent = _report((await client.queries.searchByHand(id: 'i')).searchProfiles);
      expect(sent['term'], 'missing');
      expect(sent['limit'], 'missing');
    });

    test('a cached query does not bring a left out variable back', () async {
      final sent = await client.queries.cachedSearch(id: 'i');
      expect(_report(sent.cachedSearch), {'term': 'missing', 'limit': 'null', 'id': 'i'});
    });

    test('arguments grouped into an input keep their directive', () async {
      final absent = await client.queries.directory();
      expect(_report(absent.directory.entries), {'entriesFilter': 'missing', 'entriesPage': 'missing'});
      final empty = await client.queries.directory(fieldArgs: DirectoryFieldArgs());
      expect(_report(empty.directory.entries), {'entriesFilter': 'missing', 'entriesPage': 'null'});
    });
  });

  group('arguments with a default', () {
    test('a null is sent with the directive, and means the default without it', () async {
      final sent = await client.queries.withDefaults(limit: null, plain: null, tags: null, plainTags: null, id: 'i');
      expect(_report(sent.withDefaults), {'limit': 'null', 'plain': 'missing', 'tags': 'null', 'plainTags': 'missing', 'id': 'i'});
      final grouped = await client.queries.catalog(fieldArgs: CatalogFieldArgs(itemsSize: null));
      expect(_report(grouped.catalog.items), {'itemsSize': 'null'});
    });

    test('an argument left out takes its default', () async {
      final sent = await client.queries.withDefaults(id: 'i');
      expect(_report(sent.withDefaults), {
        'limit': 10,
        'plain': 10,
        'tags': ['a'],
        'plainTags': ['a'],
        'id': 'i',
      });
    });
  });

  group('variables of a hand written operation', () {
    test('follow their own directive', () async {
      final sent = await client.queries.searchWithDirectives(tags: null, id: 'i');
      expect(_report(sent.searchProfiles),
          {'term': 'null', 'limit': 'missing', 'color': 'missing', 'tags': 'null', 'filter': 'null', 'id': 'i'});
      final values = await client.queries.searchWithDirectives(term: 't', color: Color.red, filter: AddressInput(), id: 'i');
      expect(_report(values.searchProfiles), {
        'term': 't',
        'limit': 'missing',
        'color': 'RED',
        'tags': ['a'],
        'filter': _address,
        'id': 'i',
      });
    });

    test('follow it in a cached query', () async {
      final sent = await client.queries.cachedWithDirectives(id: 'i');
      expect(_report(sent.cachedSearch), {'term': 'null', 'limit': 'missing', 'id': 'i'});
    });

    test('opt out of includeNulls', () async {
      final sent = await nullsClient.queries.searchWithDirectives(tags: null, id: 'i');
      expect(_report(sent.searchProfiles),
          {'term': 'null', 'limit': 'null', 'color': 'missing', 'tags': 'null', 'filter': 'null', 'id': 'i'});
    });
  });

  group('the same schema with includeNulls', () {
    const address = {'street': 'null', 'city': 'null'};

    test('every nullable field is written', () async {
      final sent = await nullsClient.mutations.saveProfile(profile: with_nulls.ProfileInput(address: with_nulls.AddressInput()));
      expect(_report(sent.saveProfile), {
        'name': 'null',
        'age': 'null',
        'color': 'null',
        'tags': 'null',
        'address': address,
        'nickname': 'null',
        'score': 'null',
        'mood': 'null',
        'aliases': 'null',
        'home': 'null',
      });
    });

    test('a field with if: false is still left out', () async {
      final sent = await nullsClient.mutations.saveContact(contact: with_nulls.ContactInput(reference: 'r'));
      expect(_report(sent.saveContact)['fax'], 'missing');
      expect(_report(sent.saveContact)['email'], 'null');
    });

    test('a oneOf input still leaves nulls out', () async {
      final sent = await nullsClient.mutations.lookup(by: with_nulls.LookupInput(phone: 'p'));
      expect(_report(sent.lookup), {'email': 'missing', 'phone': 'p'});
    });

    test('every nullable argument is written', () async {
      final nulls = {'term': 'null', 'limit': 'null', 'color': 'null', 'tags': 'null', 'filter': 'null', 'id': 'i'};
      expect(_report((await nullsClient.queries.searchProfiles(id: 'i')).searchProfiles), nulls);
      final byHand = _report((await nullsClient.queries.searchByHand(id: 'i')).searchProfiles);
      expect(byHand['term'], 'null');
      expect(byHand['limit'], 'null');
      expect(_report((await nullsClient.queries.cachedSearch(id: 'i')).cachedSearch), {'term': 'null', 'limit': 'null', 'id': 'i'});
      final entries = await nullsClient.queries.directory(fieldArgs: with_nulls.DirectoryFieldArgs());
      expect(_report(entries.directory.entries), {'entriesFilter': 'null', 'entriesPage': 'null'});
    });
  });
}
