import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:test/test.dart';

String cyclic(String user) => '''
scalar DateTime
enum Mood { GOOD BAD }
type User @glEntity(name: "users") {
  id: ID! @glId
  name: String!
  email: String!
  orders: [Order!] @glResolved(infer: false)
  payments: [Payment!] @glResolved(infer: false)
  stats: Stats @glResolved(infer: false)
  rank: Int! @glResolved(infer: false)
}
type Order @glEntity(name: "orders") {
  id: ID! @glId
  userId: ID!
  total: Int! @glField(name: "amount")
  status: String!
  createdAt: DateTime!
  user: $user @glResolved(by: ["userId"], infer: false)
}
type Payment @glEntity { id: ID! @glId amount: Int }
type Stats { visits: Int! mood: Mood }
input OrderFilter @glFilter(entity: "Order") { userId: ID }
input OrderInput { userId: ID! total: Int! status: String! createdAt: DateTime! }
type Query { a: String }
extend type Query @glData(entity: "User") { findUsers: [User!]! }
extend type Query @glData(entity: "Order") {
  findOrders(filter: OrderFilter): [Order!]!
  findOrder(filter: OrderFilter!): Order
  countOrders(filter: OrderFilter): Long!
}
extend type Mutation { createOrder(order: OrderInput!): ID! @glData(entity: "Order") }
fragment Money on Order { total }
query rows { findOrders { id userId total } }
query usersWithOrders { findUsers { orders { total status } } }
query fragments { findUsers { orders { ...Money ... on Order { status } } } }
query twice { findUsers { orders { user { orders { total } } } } }
''';

GeneratorConfig config() => GeneratorConfig.fromJson({
      'outputDir': 'unused',
      'typeMappings': {'DateTime': 'String'},
      'mongodbConfig': {
        'java': {'packageName': 'com.example.db'}
      },
    });

GLParser parse(String source) => createGrammar(config())..parse(source);

Matcher rejects(String message) =>
    throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains(message)));

void main() {
  for (final userType in ['User', 'User!']) {
    group('with Order.user: $userType', () {
      late GLParser parser;
      setUpAll(() => parser = parse(cyclic(userType)));

      List<GLResolvedCall> calls(String operation) => parser
          .resolvedCallsOf(parser.generatedDataOperations.firstWhere((p) => p.query.tokenInfo.token == operation));

      GLResolvedCall call(List<GLResolvedCall> from, String field) =>
          from.firstWhere((c) => c.resolver.field.name.token == field);

      List<String> names(List<GLResolvedCall> from) => [for (final c in from) c.resolver.field.name.token];

      GLResolver resolver(String type, String field) =>
          parser.resolverOf(parser.types[type]!.getFieldByName(field)!)!;

      group('the selection decides', () {
        test('a field that is not selected is not resolved', () {
          expect(calls('rows'), isEmpty);
        });

        test('GLSelection lists only what the fragment selects', () {
          expect(call(calls('findUsers'), 'orders').selection.keys,
              ['id', 'userId', 'total', 'status', 'createdAt']);
          final user = call(calls('findOrders'), 'user').selection.keys;
          expect(user, containsAll(['id', 'name', 'email', 'orders.id', 'orders.total']));
          expect(user, isNot(contains('orders.user')));
        });

        test('the calls below a resolver follow the fragment', () {
          expect(call(calls('findUsers'), 'orders').children, isEmpty);
          final user = call(calls('findOrders'), 'user');
          expect(names(user.children), contains('orders'));
          expect(call(user.children, 'orders').children, isEmpty);
        });

        test('named and inline fragments are expanded', () {
          expect(call(calls('fragments'), 'orders').selection.keys, unorderedEquals(['total', 'status']));
        });

        test('an explicit selection goes as deep as written', () {
          final user = call(call(calls('twice'), 'orders').children, 'user');
          expect(call(user.children, 'orders').selection.keys, ['total']);
          expect(call(user.children, 'orders').children, isEmpty);
        });

        test('the keys of the next level are selected', () {
          expect(call(calls('twice'), 'orders').selection.keys, contains('userId'));
        });
      });

      group('one method per field', () {
        test('whatever the shape selected', () {
          expect(call(calls('usersWithOrders'), 'orders').method, 'orders');
          expect(call(calls('findUsers'), 'orders').method, 'orders');
          final methods = parser.resolverInterfaces[parser.types['User']!]!.map((c) => c.method);
          expect(methods, unorderedEquals(['orders', 'payments', 'stats', 'rank']));
        });

        test('typed with the row type or the declared type', () {
          expect(parser.resolverReturnType(resolver('User', 'orders')).firstType.token, 'OrderRow');
          expect(parser.resolverReturnType(resolver('User', 'orders')).isList, isTrue);
          expect(parser.resolverReturnType(resolver('Order', 'user')).token, 'UserRow');
          expect(parser.resolverReturnType(resolver('Order', 'user')).nullable, userType == 'User');
          expect(parser.resolverReturnType(resolver('User', 'payments')).firstType.token, 'Payment');
          expect(parser.resolverReturnType(resolver('User', 'stats')).token, 'Stats');
          expect(parser.resolverReturnType(resolver('User', 'rank')).token, 'Int');
        });
      });

      group('row types', () {
        test('an entity with a resolved field gets a row class of its stored fields', () {
          final row = parser.rowTypeOf(parser.types['Order']!);
          expect(row.token, 'OrderRow');
          expect(row.fields.map((f) => f.name.token), ['id', 'userId', 'total', 'status', 'createdAt']);
          expect(parser.storedPathsOf(row), ['_id', 'userId', 'amount', 'status', 'createdAt']);
          expect(parser.isStoreType(row), isTrue);
        });

        test('an entity without one is its own row type', () {
          expect(parser.rowTypeOf(parser.types['Payment']!), same(parser.types['Payment']));
          expect(parser.projectedTypes, isNot(contains('PaymentRow')));
        });

        test('a plain type a resolver returns has a store form, with its enums', () {
          expect(parser.isStoreType(parser.types['Stats']!), isTrue);
          expect(parser.storeEnums, contains(parser.enums['Mood']));
        });
      });

      group('rows twins', () {
        test('one per data query, none for mutations', () {
          expect(parser.rowsOperations.map((p) => p.query.tokenInfo.token),
              unorderedEquals(['findUsers', 'findOrders', 'findOrder', 'countOrders']));
        });

        test('decode rows, fetch every stored field and resolve nothing', () {
          final twin = parser.rowsOperations.firstWhere((p) => p.query.tokenInfo.token == 'findOrders');
          expect(twin.resultType!.token, 'OrderRow');
          expect(twin.storedPaths, ['_id', 'userId', 'amount', 'status', 'createdAt']);
          expect(parser.resolvedCallsOf(twin), isEmpty);
          expect(parser.parametersOf(twin).map((a) => a.token), ['filter']);
          expect(parser.commandOf(twin)['filter'], {r'$gl': 'filter'});
          final count = parser.rowsOperations.firstWhere((p) => p.query.tokenInfo.token == 'countOrders');
          expect(count.resultType, isNull);
        });
      });
    });
  }

  test('the steps of an operation run level by level', () {
    final parser = parse(cyclic('User'));
    final twice = parser.generatedDataOperations.firstWhere((p) => p.query.tokenInfo.token == 'twice');
    final steps = parser.resolutionStepsOf(twice);
    expect(steps.map((s) => s.name), ['orders', 'orders_user', 'orders_user_orders']);
    expect(steps.map((s) => s.parent?.name), [null, 'orders', 'orders_user']);
    expect(steps.map((s) => s.hasChildren), [true, true, false]);
    expect(parser.handWrittenEntitiesOf([twice]).map((e) => e.token), ['User', 'Order']);
  });

  test('without a hand-written resolver there are no rows twins', () {
    final parser = parse('type A @glEntity { id: ID! @glId b: B @glResolved } type B @glEntity { id: ID! @glId } '
        'type Query { a: String } extend type Query @glData(entity: "A") { findA: [A!]! }');
    expect(parser.rowsOperations, isEmpty);
  });

  group('rejects', () {
    test('a declared type under the name of a row class', () {
      const order = 'type Order @glEntity { id: ID! @glId u: Int @glResolved } type Query { a: String }';
      expect(() => parse('$order type OrderRow { x: Int }'), rejects("'OrderRow' is the row class of Order: rename"));
      parse('type Order @glEntity { id: ID! @glId } type OrderRow { x: Int } type Query { a: String }');
    });

    test('an entity inside a type a resolver returns', () {
      expect(
          () => parse('type A @glEntity { id: ID! @glId s: S @glResolved } type S { a: A } type Query { a: String }'),
          rejects("S.a: 'A' is an entity"));
    });
  });
}
