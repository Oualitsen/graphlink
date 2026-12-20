import 'dart:convert';

import 'package:graphlink_dart_null_presence_real_tests/generated/graphlink.dart';
import 'package:test/test.dart';

const _url = 'http://127.0.0.1:9932/graphql';

void main() {
  late GraphLinkClient client;

  setUp(() => client = GraphLinkClient.withHttp(url: _url));

  Future<Map<String, dynamic>> received(ProfileInput profile) async {
    final text = await client.mutations.saveProfile(profile: profile);
    return jsonDecode(text.saveProfile) as Map<String, dynamic>;
  }

  test('omitted fields are not sent', () async {
    final sent = await received(ProfileInput());
    expect(sent, {'name': 'missing', 'age': 'missing', 'color': 'missing', 'tags': 'missing', 'address': 'missing'});
  });

  test('explicit nulls of every field kind are sent as null', () async {
    final sent = await received(ProfileInput(name: null, age: null, color: null, tags: null, address: null));
    expect(sent, {'name': 'null', 'age': 'null', 'color': 'null', 'tags': 'null', 'address': 'null'});
  });

  test('values are sent as they are', () async {
    final sent = await received(ProfileInput(
      name: 'ann',
      age: 3,
      color: Color.green,
      tags: ['a', 'b'],
      address: AddressInput(street: 's'),
    ));
    expect(sent['name'], 'ann');
    expect(sent['age'], 3);
    expect(sent['color'], 'GREEN');
    expect(sent['tags'], ['a', 'b']);
    expect(sent['address'], {'street': 's', 'city': 'missing'});
  });

  test('a null and an omitted field can sit in the same input', () async {
    final sent = await received(ProfileInput(name: null, age: 7));
    expect(sent['name'], 'null');
    expect(sent['age'], 7);
    expect(sent['color'], 'missing');
    expect(sent['tags'], 'missing');
  });

  test('a nested input tells omitted from null as well', () async {
    final sent = await received(ProfileInput(address: AddressInput(street: null)));
    expect(sent['address'], {'street': 'null', 'city': 'missing'});
  });
}
