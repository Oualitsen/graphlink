import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:test/test.dart';

const model = '''
type User @glEntity {
  id: ID! @glId
  name: String!
  age: Int
  tags: [String!]!
  address: Address
  orders: [Order!] @glResolved(infer: false)
}
type Order @glEntity { id: ID! @glId total: Float! }
type Counter @glEntity { key: Int! @glId }
type Address { city: String! zip: String }

input UserFilter @glFilter(entity: "User") { name: String }
input UserPatch @glPatch(entity: "User") { name: String tags: [String!] }
input OrderFilter @glFilter(entity: "Order") { total: Float }
input AddressFilter @glFilter(entity: "Address") { city: String }
input AddressInput { city: String! }
input UserInput @glMapsTo(type: "User") {
  fullName: String! @glMapField(to: "name")
  age: Int
  tags: [String!]!
  address: AddressInput
}
input CounterInput { key: Int! }
''';

const operations = '''
type Query { version: String }
type Mutation { logout: Boolean }

extend type Query @glData(entity: "User") {
  users(filter: UserFilter): [User!]!
  allUsers: [User!]!
  user(filter: UserFilter!): User
  userCount(filter: UserFilter): Int!
  bigCount(filter: UserFilter): Long!
  userExists(filter: UserFilter!): Boolean!
}
extend type Mutation @glData(entity: "User") {
  createUser(user: UserInput!): ID!
  createUsers(users: [UserInput!]!): [ID!]!
  createCounter(counter: CounterInput!): Int! @glData(entity: "Counter")
  banUsers(filter: UserFilter!, patch: UserPatch!): GLUpdateResult!
  saveUser(filter: UserFilter!, patch: UserPatch!): GLUpsertResult!
  deleteUsers(filter: UserFilter!): GLDeleteResult!
  purge(filter: UserFilter!): GLDeleteResult! @glAllowEmptyFilter
  touchUser(filter: UserFilter!, patch: UserPatch!): User
  popUser(filter: UserFilter!): User
}
''';

GLParser parse(String source, {bool database = true}) {
  final config = GeneratorConfig.fromJson({
    'mongodbConfig': {
      'java': {'packageName': 'com.example.db'}
    },
  });
  final parser = createGrammar(config);
  if (!database) parser.storeSerialization = false;
  parser.parse(source, validate: false);
  parser.parse(buildExtraGql(parser, config)!);
  return parser;
}

Matcher rejects(String message) => throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains(message)));

void main() {
  late GLParser parser;
  setUpAll(() => parser = parse('$model$operations'));

  GLDataOperation? operation(String root, String name) => parser.dataOperationOf(parser.types[root]!.getFieldByName(name)!);

  group('queries', () {
    test('the return type decides', () {
      final kinds = {
        for (final name in ['users', 'allUsers', 'user', 'userCount', 'bigCount', 'userExists']) name: operation('Query', name)!.kind,
      };
      expect(kinds, {
        'users': GLOperationKind.findMany,
        'allUsers': GLOperationKind.findMany,
        'user': GLOperationKind.findOne,
        'userCount': GLOperationKind.count,
        'bigCount': GLOperationKind.count,
        'userExists': GLOperationKind.exists,
      });
    });

    test('the entity and the filter', () {
      expect(operation('Query', 'userCount')!.entity.token, 'User');
      expect(operation('Query', 'users')!.filter!.type.token, 'UserFilter');
      expect(operation('Query', 'allUsers')!.filter, isNull);
    });

    test('options: paging for lists, sort for single results', () {
      expect(operation('Query', 'users')!.options, GLOperationOptions.paging);
      expect(operation('Query', 'user')!.options, GLOperationOptions.sort);
      expect(operation('Query', 'userCount')!.options, GLOperationOptions.none);
      expect(operation('Query', 'userExists')!.options, GLOperationOptions.none);
    });

    test('a field that touches no entity belongs to the API', () {
      expect(operation('Query', 'version'), isNull);
      expect(operation('Mutation', 'logout'), isNull);
    });
  });

  group('mutations', () {
    test('inputs and return type decide', () {
      final kinds = {
        for (final name in ['createUser', 'createUsers', 'createCounter', 'banUsers', 'saveUser', 'deleteUsers', 'touchUser', 'popUser'])
          name: operation('Mutation', name)!.kind,
      };
      expect(kinds, {
        'createUser': GLOperationKind.insertOne,
        'createUsers': GLOperationKind.insertMany,
        'createCounter': GLOperationKind.insertOne,
        'banUsers': GLOperationKind.updateMany,
        'saveUser': GLOperationKind.upsert,
        'deleteUsers': GLOperationKind.deleteMany,
        'touchUser': GLOperationKind.updateOne,
        'popUser': GLOperationKind.deleteOne,
      });
    });

    test('the arguments by role', () {
      final update = operation('Mutation', 'banUsers')!;
      expect(update.filter!.type.token, 'UserFilter');
      expect(update.patch!.type.token, 'UserPatch');
      expect(update.document, isNull);
      expect(operation('Mutation', 'createUser')!.document!.type.token, 'UserInput');
    });

    test('updates and deletes reject an empty filter unless allowed', () {
      for (final name in ['banUsers', 'saveUser', 'deleteUsers', 'touchUser', 'popUser']) {
        expect(operation('Mutation', name)!.rejectsEmptyFilter, isTrue, reason: name);
      }
      expect(operation('Mutation', 'purge')!.rejectsEmptyFilter, isFalse);
      expect(operation('Mutation', 'createUser')!.rejectsEmptyFilter, isFalse);
    });

    test('only the single document forms get a sort', () {
      expect(operation('Mutation', 'touchUser')!.options, GLOperationOptions.sort);
      expect(operation('Mutation', 'popUser')!.options, GLOperationOptions.sort);
      expect(operation('Mutation', 'banUsers')!.options, GLOperationOptions.none);
    });
  });

  group('rejects a query', () {
    void query(String field, String message) => expect(() => parse('$model extend type Query @glData(entity: "User") { $field }'), rejects(message));

    test('with a scalar argument', () => query('user(id: ID!): User', 'Query.user(id): a data operation takes only'));
    test('with a patch', () => query('u(p: UserPatch!): [User!]!', 'Query.u: a query takes a @glFilter input'));
    test('with two filters', () => query('u(a: UserFilter, b: UserFilter): [User!]!', 'Query.u: only one filter argument'));
    test('with a list of filters', () => query('u(f: [UserFilter!]): [User!]!', 'Query.u(f): a filter cannot be a list'));
    test('with the filter of another entity', () => query('u(f: OrderFilter): [User!]!', 'Query.u: the filter is for Order, not User'));
    test('with the filter of an embedded type', () => query('u(f: AddressFilter): Int', "Query.u(f): 'AddressFilter' targets 'Address'"));
    test('with a non-null single entity', () => query('u(f: UserFilter): User!', 'Query.u: User must be nullable'));
    test('with another return type', () => query('u(f: UserFilter): String', 'Query.u: a data query on User returns'));
    test('with a mutation result', () => query('u(f: UserFilter): GLDeleteResult!', 'Query.u: GLDeleteResult is the result of a mutation'));
  });

  group('rejects a mutation', () {
    void mutation(String field, String message, [String extra = '']) =>
        expect(() => parse('$model $extra type Query { a: String } extend type Mutation @glData(entity: "User") { $field }'), rejects(message));

    test('without inputs', () => mutation('m: User', 'Mutation.m: a data mutation needs an input'));
    test('with only a patch', () => mutation('m(p: UserPatch!): GLUpdateResult!', 'needs a @glFilter input'));
    test('with only a filter that does not delete', () => mutation('m(f: UserFilter!): GLUpdateResult!', 'a mutation with only a filter deletes'));
    test('that updates and returns something else', () => mutation('m(f: UserFilter!, p: UserPatch!): Boolean', 'an update returns'));
    test('with the filter of another entity',
        () => mutation('m(f: OrderFilter!, p: UserPatch!): GLUpdateResult!', 'the filter is for Order, not User'));
    test('that returns a non-null document', () => mutation('m(f: UserFilter!): User!', 'Mutation.m: User must be nullable'));
    test('that returns a list', () => mutation('m(f: UserFilter!): [User!]', 'cannot return a list'));
    test('that inserts and filters', () => mutation('m(u: UserInput!, f: UserFilter): ID!', 'an insert takes only its document'));
    test('that inserts without returning the id', () {
      mutation('m(u: UserInput!): Boolean', 'an insert returns the id: ID!');
      mutation('m(u: [UserInput!]!): ID!', 'an insert returns the id: [ID!]!');
    });
    test('that allows an empty filter on an insert',
        () => mutation('m(u: UserInput!): ID! @glAllowEmptyFilter', 'only applies to updates and deletes'));
  });

  group('rejects a document', () {
    void insert(String fields, String message, [String extra = '']) => expect(
        () => parse('$model $extra input I { $fields } '
            'type Query { a: String } extend type Mutation @glData(entity: "User") { m(i: I!): ID! }'),
        rejects(message));

    const valid = 'name: String! tags: [String!]!';

    test('that misses a non-null field', () => insert('name: String!', 'I must set User.tags'));
    test('that sets it with a nullable field', () => insert('name: String tags: [String!]!', 'I must set User.name'));
    test('with a field the entity lacks', () => insert('$valid nope: Int', 'I.nope: User has no field nope'));
    test('with another type', () => insert('$valid age: String', 'I.age: User.age is a Int'));
    test('with a single value for a list', () => insert('name: String! tags: String!', 'I.tags: User.tags is a list'));
    test('with looser elements', () => insert('name: String! tags: [String]!', 'the elements of User.tags are non-null'));
    test('with a resolved field', () => insert('$valid orders: [ID!]', 'I.orders: User.orders is resolved'));
    test('with an embedded input that is not shaped like the type',
        () => insert('$valid address: B', 'B.a: Address has no field a', 'input B { a: Int }'));
    test('with an incomplete embedded input', () {
      insert('$valid address: B', 'B must set Address.city', 'input B { zip: String }');
    });
    test('without an id that cannot be generated', () {
      expect(
          () => parse('$model input I { key: Int } '
              'type Query { a: String } extend type Mutation @glData(entity: "Counter") { m(i: I!): Int! }'),
          rejects('I must set Counter.key'));
    });
  });

  group('an upsert', () {
    String upsert(String patch, {String filter = 'name: String'}) => '''
type User @glEntity { id: ID! @glId name: String! tags: [String!]! home: Home }
type Home { city: String! zip: String! }
input Filter @glFilter(entity: "User") { $filter }
input HomePatch @glPatch(entity: "Home") { city: String! zip: String }
input Patch @glPatch(entity: "User") { $patch }
type Query { a: String }
extend type Mutation @glData(entity: "User") { save(filter: Filter!, patch: Patch!): GLUpsertResult! }
''';

    test('needs a source for every required field', () {
      expect(() => parse(upsert('name: String')), rejects('an upsert can insert, and User.tags is required'));
    });

    test('takes it from a non-null field, setOnInsert or an equality in the filter', () {
      parse(upsert('name: String tags: [String!]!'));
      parse(upsert('name: String tags: [String!]'));
      parse(upsert('tags: [String!]!'));
    });

    test('does not count a merge into an object that may not exist', () {
      expect(() => parse(upsert('name: String tags: [String!] home: HomePatch')), rejects('lacks Home.zip'));
    });
  });

  group('the target entity', () {
    GLParser parseOps(String operations) =>
        parse('$model input CounterFilter @glFilter(entity: "Counter") { key: Int } type Query { a: String } $operations');

    GLDataOperation? of(GLParser p, String name, [String root = 'Query']) => p.dataOperationOf(p.types[root]!.getFieldByName(name)!);

    test('is required', () {
      expect(() => parseOps('extend type Query @glData { users: [User!]! }'), rejects('Query.users: @glData needs the entity it targets'));
      expect(() => parseOps('extend type Query { users: [User!]! @glData }'), rejects('Query.users: @glData needs the entity it targets'));
    });

    test('must be an entity', () {
      expect(() => parseOps('extend type Query @glData(entity: "Nope") { users: [User!]! }'),
          rejects('Query.users: @glData(entity: "Nope") is not an entity'));
      expect(() => parseOps('extend type Query @glData(entity: "Address") { users: [User!]! }'),
          rejects('Query.users: @glData(entity: "Address") is not an entity'));
    });

    test('of the field wins over the one of its block', () {
      final parser = parseOps('extend type Query @glData(entity: "User") { '
          'users: [User!]! counters: [Counter!]! @glData(entity: "Counter") }');
      expect(of(parser, 'users')!.entity.token, 'User');
      expect(of(parser, 'counters')!.entity.token, 'Counter');
    });

    test('must be the one the query returns', () {
      expect(() => parseOps('extend type Query @glData(entity: "User") { counters: [Counter!]! }'),
          rejects('Query.counters: a data query on User returns'));
    });

    test('is the one of a count or exists without a filter', () {
      final parser = parseOps('extend type Query @glData(entity: "User") { total: Long! any: Boolean! }');
      expect(of(parser, 'total')!.kind, GLOperationKind.count);
      expect(of(parser, 'total')!.filter, isNull);
      expect(of(parser, 'any')!.kind, GLOperationKind.exists);
    });

    test('is the one of an insert whose input has no @glMapsTo', () {
      final parser = parseOps('input CounterDoc { key: Int! } '
          'extend type Mutation @glData(entity: "Counter") { create(doc: CounterDoc!): Int! }');
      expect(of(parser, 'create', 'Mutation')!.entity.token, 'Counter');
    });

    test('must be the entity of the patch', () {
      expect(() => parseOps('extend type Mutation @glData(entity: "Counter") { m(p: UserPatch!, f: CounterFilter!): GLUpdateResult! }'),
          rejects('the patch is for User, not Counter'));
    });
  });

  test('without database output nothing is classified', () {
    final parser = parse('$model type Query { user(id: ID!): User @glData(entity: "User") }', database: false);
    expect(parser.dataOperations, isEmpty);
  });
}
