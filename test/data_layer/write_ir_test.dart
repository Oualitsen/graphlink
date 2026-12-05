import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:test/test.dart';

const model = r'''
scalar DateTime
type User @glEntity { id: ID! @glId name: String @glField(name: "user_name") at: DateTime address: Address }
type Address { city: String! @glField(name: "town") }

input AddressInput @glMapsTo(type: "Address") { city: String! }
input UserInput @glMapsTo(type: "User") { title: String @glMapField(to: "name") at: DateTime address: AddressInput }
input UserFilter @glFilter(entity: "User") { name: String }
input UserPatch @glPatch(entity: "User") { name: String }

extend type Mutation @glData {
  createUser(user: UserInput!): ID!
  banUsers(filter: UserFilter!, patch: UserPatch!): GLUpdateResult!
  saveUser(filter: UserFilter!, patch: UserPatch!): GLUpsertResult!
  deleteUsers(filter: UserFilter!): GLDeleteResult!
}
''';

GLParser parse(String schema) {
  final config = GeneratorConfig.fromJson({
    'typeMappings': {'DateTime': 'String'},
    'mongodbConfig': {
      'java': {'packageName': 'com.example.db'}
    },
  });
  final parser = createGrammar(config);
  parser.parse(schema, validate: false);
  parser.parse(buildExtraGql(parser, config)!);
  return parser;
}

void main() {
  late GLParser parser;
  setUpAll(() => parser = parse('$model\n' r'mutation ban($p: UserPatch!, $f: UserFilter!) '
      r'{ banUsers(filter: $f, patch: $p) { matched modified } }'));

  GLDocumentShape shape(String input) => parser.documentShapes[parser.inputs[input]]!;
  GLDataProjection operation(String name) =>
      parser.generatedDataOperations.firstWhere((p) => p.query.tokenInfo.token == name);

  test('a document input is stored as its entity', () {
    expect(shape('UserInput').target.token, 'User');
    expect(shape('UserInput').members.map((m) => m.storedName), ['user_name', 'at', 'address']);
    expect(parser.storeTagOf(shape('UserInput').members[1].target), GLStoreTag.dateTime);
  });

  test('a nested input is stored as its embedded type', () {
    expect(shape('AddressInput').target.token, 'Address');
    expect(shape('AddressInput').members.single.storedName, 'town');
  });

  test('one input cannot be stored two ways', () {
    expect(
        () => parse('''
type A @glEntity { id: ID! @glId x: String }
type B @glEntity { id: ID! @glId x: String @glField(name: "y") }
input I @glMapsTo(type: "A") { x: String }
type User @glEntity { id: ID! @glId b: B1 a: A1 }
type A1 { x: String }
type B1 { x: String @glField(name: "y") }
input N @glMapsTo(type: "A1") @glMapsTo(type: "B1") { x: String }
input UserInput @glMapsTo(type: "User") { a: N b: N }
extend type Mutation @glData { createUser(user: UserInput!): ID! }
'''),
        throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains('stored differently'))));
  });

  test('writes are generated', () {
    expect(parser.generatedDataOperations.map((p) => p.query.tokenInfo.token),
        containsAll(['createUser', 'ban', 'banUsers', 'saveUser', 'deleteUsers']));
    expect(parser.skippedDataOperations, isEmpty);
    expect(parser.writeResultTypes.map((t) => t.token),
        unorderedEquals(['GLUpdateResult', 'GLUpsertResult', 'GLDeleteResult']));
  });

  test('parameters follow the variables of the operation', () {
    expect(parser.parametersOf(operation('ban')).map((a) => a.type.token), ['UserPatch', 'UserFilter']);
    expect(parser.parametersOf(operation('banUsers')).map((a) => a.type.token), ['UserFilter', 'UserPatch']);
  });

  test('the interfaces of stored types and of their projections are listed', () {
    final parser = parse('''
interface Dated { at: String }
interface Audited implements Dated { at: String by: String }
interface Unused { x: String }
type User implements Audited & Dated @glEntity { id: ID! @glId at: String by: String }
extend type Query @glData { findUsers: [User!]! }
query ats { findUsers { at } }
''');
    final stored = parser.interfacesOf(parser.storeTypes).map((i) => i.token);
    expect(stored, unorderedEquals(['Audited', 'Dated']));
    final projected = parser.interfacesOf(parser.projectedStoreTypes).map((i) => i.token);
    expect(projected, isNotEmpty);
    expect(projected, isNot(contains('Unused')));
  });

  test('setOnInsert is only accepted by an upsert', () {
    expect(operation('banUsers').operation.rejectsSetOnInsert, isTrue);
    expect(operation('saveUser').operation.rejectsSetOnInsert, isFalse);
    expect(operation('deleteUsers').operation.rejectsSetOnInsert, isFalse);
  });
}
