import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:test/test.dart';

const model = r'''
scalar DateTime
type User @glEntity {
  id: ID! @glId
  name: String @glField(name: "user_name")
  age: Int
  createdAt: DateTime!
  address: Address
  tenant: ID!
  orders: [Order!] @glResolved(by: ["tenant"], infer: false)
}
type Order @glEntity { id: ID! @glId total: Float! owner: ID! }
type Address { city: String @glField(name: "town") zip: String geo: Geo }
type Geo { lat: Float lng: Float }
type UserCard { id: ID! name: String }

input UserFilter @glFilter(entity: "User") { name: String }
input UserPatch @glPatch(entity: "User") { name: String }

type Query { card: UserCard }

extend type Query @glData(entity: "User") {
  findUser(filter: UserFilter!): User
  findUsers(filter: UserFilter): [User!]!
  countUsers(filter: UserFilter): Long!
}
extend type Mutation @glData(entity: "User") {
  renameUser(filter: UserFilter!, patch: UserPatch!): User
  banUsers(filter: UserFilter!, patch: UserPatch!): GLUpdateResult!
}
''';

GLParser parse(String operations, {String schema = model}) {
  final config = GeneratorConfig.fromJson({
    'typeMappings': {'DateTime': 'String'},
    'mongodbConfig': {
      'java': {'packageName': 'com.example.db'}
    },
  });
  final parser = createGrammar(config);
  parser.parse('$schema\n$operations', validate: false);
  parser.parse(buildExtraGql(parser, config)!);
  return parser;
}

List<GLDataProjection> projections(GLParser parser, String name) =>
    parser.dataProjectionsOf(parser.queries.values.firstWhere((q) => q.tokenInfo.token == name));

GLDataProjection? projection(GLParser parser, String name) {
  final found = projections(parser, name);
  return found.isEmpty ? null : found.single;
}

Matcher rejects(String message) =>
    throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains(message)));

void main() {
  late GLParser parser;
  setUpAll(() => parser = parse(r'''
query names($f: UserFilter) { findUsers(filter: $f) { id name } }
query places { findUsers { address { city geo { lat } } createdAt } }
query homes { findUsers { address { city zip geo { lat lng } } } }
query withOrders($f: UserFilter!) { findUser(filter: $f) { name orders { total } } }
query dashboard { card { id name } }
mutation rename($f: UserFilter!, $p: UserPatch!) { renameUser(filter: $f, patch: $p) { id } }
'''));

  GLTypeDefinition result(String name) => projection(parser, name)!.resultType!;
  List<String> fields(GLTypeDefinition type) => type.fields.map((f) => f.name.token).toList();

  group('result types', () {
    test('a selection gives a projected type', () {
      expect(result('names').token, 'User_IdName');
      expect(result('names').derivedFromType!.token, 'User');
      expect(result('rename').token, 'User_Id');
    });

    test('an operation that is not declared returns the entity', () {
      expect(result('findUsers').token, 'User');
      expect(projection(parser, 'findUsers')!.storedPaths, isNull);
    });

    test('count returns no documents', () {
      expect(projection(parser, 'countUsers')!.resultType, isNull);
      expect(projection(parser, 'countUsers')!.storedPaths, isNull);
    });

    test('API operations are not data projections', () {
      expect(projection(parser, 'dashboard'), isNull);
      expect(projection(parser, 'card'), isNull);
    });

    test('the projected types of stored types are listed', () {
      expect(parser.projectedStoreTypes.map((t) => t.token),
          containsAll(['User_IdName', 'User_AddressCreatedAt', 'Address_CityGeo', 'Geo_Lat', 'User_Id']));
      expect(parser.projectedStoreTypes.map((t) => t.token), isNot(contains('User')));
      expect(parser.projectedStoreTypes.map((t) => t.token), isNot(contains('Address')));
    });
  });

  group('a projected type keeps how its fields are stored', () {
    test('stored names and tags', () {
      final names = result('names');
      expect(names.fields.map(parser.storedNameOf), ['_id', 'user_name']);
      expect(parser.storeTagOf(names.fields.first), GLStoreTag.objectId);
    });

    test('resolved fields', () {
      final type = result('withOrders');
      expect(parser.isResolved(type.getFieldByName('orders')!), isTrue);
      expect(parser.storedFieldsOf(type).map((f) => f.name.token), isNot(contains('orders')));
    });
  });

  group('resolved fields', () {
    test('their keys are fetched and exposed, selected or not', () {
      expect(fields(result('withOrders')), ['name', 'tenant', 'orders']);
      expect(projection(parser, 'withOrders')!.storedPaths, ['user_name', 'tenant']);
    });

    test('the selection of the target is a projected type too', () {
      expect(parser.projectedStoreTypes.map((t) => t.token), contains('Order_Total'));
    });
  });

  group('stored paths', () {
    test('use stored names', () {
      expect(projection(parser, 'names')!.storedPaths, ['_id', 'user_name']);
    });

    test('are dotted for part of an embedded document', () {
      expect(projection(parser, 'places')!.storedPaths, ['createdAt', 'address.town', 'address.geo.lat']);
    });

    test('name a whole embedded document once', () {
      expect(projection(parser, 'homes')!.storedPaths, ['address']);
    });
  });

  group('a batch', () {
    test('has one projection per root field, in order', () {
      final parser = parse(r'query dashboard($f: UserFilter) { findUsers(filter: $f) { name } countUsers(filter: $f) }');
      final batch = projections(parser, 'dashboard');
      expect(batch.map((p) => p.element!.token), ['findUsers', 'countUsers']);
      expect(batch.first.storedPaths, ['user_name']);
      expect(batch.last.resultType, isNull);
      expect(batch.map((p) => p.variables.values.single), [r'$f', r'$f']);
    });

    test('of mutations', () {
      final parser = parse(r'mutation both($f: UserFilter!, $p: UserPatch!) '
          r'{ renameUser(filter: $f, patch: $p) { id } banUsers(filter: $f, patch: $p) { matched modified } }');
      expect(projections(parser, 'both').map((p) => p.element!.token), ['renameUser', 'banUsers']);
    });

    test('cannot alias a root field', () {
      expect(() => parse('query a { all: findUsers { id } }'), rejects('aliases are not supported'));
    });
  });

  test('the variables of the arguments', () {
    final update = projection(parser, 'rename')!;
    expect(update.variables.map((k, v) => MapEntry(k.type.token, v)), {'UserFilter': r'$f', 'UserPatch': r'$p'});
    expect(projection(parser, 'places')!.variables, isEmpty);
  });

  test('a cycle of resolved fields', () {
    final parser = parse('', schema: '''
type User @glEntity { id: ID! @glId orders: [Order!] @glResolved(infer: false) }
type Order @glEntity { id: ID! @glId userId: ID! user: User @glResolved(by: ["userId"], infer: false) }
type Query { users: [User!]! @glData(entity: "User") }
''');
    expect(projection(parser, 'users')!.resultType!.token, 'User');
  });

  group('rejects', () {
    void check(String operation, String message) => expect(() => parse(operation), rejects(message));

    test('an alias', () => check('query q { findUsers { n: name } }', 'q: aliases are not supported'));

    test('an alias in a fragment', () {
      check('fragment F on Address { town: city } query q { findUsers { address { ...F } } }',
          'q: aliases are not supported');
    });

    test('@include', () {
      check(r'query q($b: Boolean!) { findUsers { name @include(if: $b) } }', 'q: @include and @skip are not supported');
    });


    test('a literal argument', () {
      check('query q { findUsers(filter: {name: "a"}) { id } }', "q: pass a variable for 'filter'");
    });

    test('a missing argument', () => check('query q { findUser { id } }', "q: 'findUser' needs its argument 'filter'"));

    test('part of a result type', () {
      check(r'mutation q($f: UserFilter!, $p: UserPatch!) { banUsers(filter: $f, patch: $p) { matched } }',
          'q: GLUpdateResult is returned whole');
    });
  });
}
