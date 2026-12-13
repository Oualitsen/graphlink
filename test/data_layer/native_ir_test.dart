import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_native_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:test/test.dart';

const model = '''
enum Status { NEW PAID }
type Order @glEntity(name: "orders") {
  id: ID! @glId
  customerId: String!
  status: Status!
  total: Float! @glField(name: "amount")
  address: Address
  owner: User @glResolved(by: ["customerId"], infer: false)
}
type User @glEntity(name: "users") { id: ID! @glId }
type Address { city: String! zip: String }
type Summary { id: ID! @glId total: Float! @glField(name: "amount") }
type Revenue { customerId: String! @glField(name: "_id") total: Float! }
input OrderFilter @glFilter(entity: "Order") { customerId: String }
type Mutation { logout: Boolean }
''';

const returned = r'''
extend type Query @glData(entity: "Order") {
  summaries: [Summary!]! @glData(native: """{ "find": "orders", "projection": { "amount": 1 } }""")
  revenue: [Revenue!]! @glData(native: """{ "aggregate": "orders", "pipeline": [] }""")
}
''';

GLParser parse(String operations) {
  final config = GeneratorConfig.fromJson({
    'mongodbConfig': {
      'java': {'packageName': 'com.example.db'}
    },
  });
  final parser = createGrammar(config);
  parser.parse('$model\ntype Query { version: String }\n$returned\nextend type Query @glData(entity: "Order") {\n$operations\n}');
  return parser;
}

Matcher rejects(String message) =>
    throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains(message)));

void main() {
  void rejected(String declaration, String message) => expect(() => parse(declaration), rejects(message));

  GLNativeOperation operation(GLParser parser, String name) =>
      parser.dataOperationOf(parser.types['Query']!.getFieldByName(name)!)!.native!;

  group('accepts', () {
    test('every command, with its slots', () {
      final parser = parse(r'''
  a(customer: String!): [Order!]! @glData(native: """{ "find": "orders", "filter": { "customerId": {"$gl": "customer"} }, "limit": 5 }""")
  b(since: String!): [Revenue!]! @glData(native: """{ "aggregate": "orders", "pipeline": [ { "$match": { "customerId": {"$gl": "since"} } } ] }""")
  c: [Status!]! @glData(native: """{ "distinct": "orders", "key": "status" }""")
  d(customer: String): Int! @glData(native: """{ "count": "orders", "query": { "customerId": {"$gl": "customer"} } }""")
''');
      expect(operation(parser, 'a').command, GLNativeCommand.find);
      expect(operation(parser, 'a').template['filter'], {'customerId': {r'$gl': 'customer'}});
      expect(operation(parser, 'b').command, GLNativeCommand.aggregate);
      expect(operation(parser, 'c').command, GLNativeCommand.distinct);
      expect(operation(parser, 'd').command, GLNativeCommand.count);
      expect(parser.dataOperationOf(parser.types['Query']!.getFieldByName('a')!)!.kind, GLOperationKind.native);
    });

    test('a slot in an expression place is marked, one in a value place is not', () {
      final parser = parse(r'''
  a(customer: String!): [Order!]! @glData(native: """{ "find": "orders", "filter": { "customerId": {"$gl": "customer"} } }""")
  b(since: String!, note: String!, first: Int!): [Revenue!]! @glData(native: """{ "aggregate": "orders", "pipeline": [
      { "$match": { "customerId": {"$gl": "since"} } },
      { "$set": { "note": {"$gl": "note"} } },
      { "$limit": {"$gl": "first"} } ] }""")
  c(note: String!): [Order!]! @glData(native: """{ "find": "orders", "filter": { "$expr": { "$eq": ["$status", {"$gl": "note"}] } } }""")
''');
      expect(operation(parser, 'a').expressionSlots, isEmpty);
      expect(operation(parser, 'b').expressionSlots, {'note'});
      expect(operation(parser, 'c').expressionSlots, {'note'});
      final stages = operation(parser, 'b').template['pipeline'] as List;
      expect(stages[1], {r'$set': {'note': {r'$gl': 'note', r'$glLiteral': true}}});
      expect(stages[0], {r'$match': {'customerId': {r'$gl': 'since'}}});
      expect(stages[2], {r'$limit': {r'$gl': 'first'}});
    });

    test('an object type that is not an entity is a stored type, and can hold the id', () {
      final parser = parse(r'''
  a: [Summary!]! @glData(native: """{ "find": "orders", "projection": { "amount": 1 } }""")
''');
      expect(parser.storeTypes.map((t) => t.token), containsAll(['Order', 'Summary']));
    });

    test('a field can name its own entity', () {
      final parser = parse(r'''
  a: [User!]! @glData(entity: "User", native: """{ "find": "users" }""")
''');
      expect(parser.dataOperationOf(parser.types['Query']!.getFieldByName('a')!)!.entity.token, 'User');
    });
  });

  group('rejects', () {
    test('both forms', () {
      rejected('a: [Order!]! @glData(native: """{ "find": "orders" }""", nativeFile: "x.json")', 'not both');
    });

    test('native on a root block', () {
      final config = GeneratorConfig.fromJson({
        'mongodbConfig': {
          'java': {'packageName': 'com.example.db'}
        },
      });
      final parser = createGrammar(config);
      expect(
          () => parser.parse('$model type Query { a: Int } $returned extend type Query @glData(entity: "Order", native: """{ "find": "orders" }""") { b: Int }'),
          rejects('go on a field, not on a root type'));
    });

    test('text that is not a JSON object', () {
      rejected('a: [Order!]! @glData(native: """{ "find": """)', 'not valid JSON');
      rejected('a: [Order!]! @glData(native: """[1]""")', 'must be a JSON object');
    });

    test('an unknown command and a key it does not map', () {
      rejected('a: [Order!]! @glData(native: """{ "insert": "orders" }""")', 'use find, aggregate, distinct, count');
      rejected('a: [Order!]! @glData(native: """{ "find": "orders", "hint": "x" }""")',
          "'hint' is not supported in a find yet");
    });

    test('a collection that is not the entity\'s', () {
      rejected('a: [Order!]! @glData(native: """{ "find": "other" }""")', "the command reads 'other'");
    });

    test('a write', () {
      rejected(
          r'a: [Order!]! @glData(native: """{ "aggregate": "orders", "pipeline": [ { "$out": "x" } ] }""")', "'\$out' writes");
    });

    test('a slot without an argument, and an argument without a slot', () {
      rejected(r'a: [Order!]! @glData(native: """{ "find": "orders", "filter": {"x": {"$gl": "y"}} }""")',
          "the slot 'y' is not an argument");
      rejected('a(y: String): [Order!]! @glData(native: """{ "find": "orders" }""")',
          "the argument 'y' is not used by any slot");
    });

    test('an input argument', () {
      rejected(r'a(f: OrderFilter): [Order!]! @glData(native: """{ "find": "orders", "filter": {"$gl": "f"} }""")',
          'a native argument is a scalar, an enum or a list of them');
    });

    test('a result that does not fit the command', () {
      rejected('a: Int! @glData(native: """{ "find": "orders" }""")', 'find returns an object type');
      rejected('a: Order @glData(native: """{ "distinct": "orders", "key": "x" }""")', 'distinct returns a list of scalars');
      rejected('a: [Order!]! @glData(native: """{ "count": "orders" }""")', 'count returns Int or Long');
    });

    test('an Extended JSON tag it cannot write', () {
      rejected(r'a: [Order!]! @glData(native: """{ "find": "orders", "filter": { "x": {"$numberLong": "1"} } }""")',
          "'\$numberLong' is not supported");
    });

    test('the allow-empty-filter directive', () {
      rejected('a: [Order!]! @glData(native: """{ "find": "orders" }""") @glAllowEmptyFilter',
          'does not apply to a native read');
    });

    test('a read on a field of Mutation', () {
      final config = GeneratorConfig.fromJson({
        'mongodbConfig': {
          'java': {'packageName': 'com.example.db'}
        },
      });
      final parser = createGrammar(config);
      expect(
          () => parser.parse('${model.replaceAll('type Mutation { logout: Boolean }', '')}'
              'type Query { a: Int } $returned type Mutation { logout: Boolean } '
              'extend type Mutation @glData(entity: "Order") { b: Int @glData(native: """{ "find": "orders" }""") }'),
          rejects('declare it on Query'));
    });
  });

  group('the projection of a find', () {
    String find(String projection, {String type = '[Summary!]!'}) =>
        'a: $type @glData(native: """{ "find": "orders", "projection": $projection }""")';

    test('must keep what the result type needs', () {
      parse(find('{ "amount": 1 }'));
      rejected(find('{ "customerId": 1 }'), 'leaves out Summary.total (stored as amount)');
      rejected(find('{ "amount": 1, "_id": 0 }'), 'leaves out Summary.id (stored as _id)');
    });

    test('an exclusion must not drop a required key', () {
      parse(find('{ "address": 0 }', type: '[Order!]!'));
      rejected(find('{ "amount": 0 }', type: '[Order!]!'), 'leaves out Order.total');
    });

    test('keeps the keys a resolver reads', () {
      rejected(find('{ "amount": 1, "status": 1, "address": 1 }', type: '[Order!]!'), 'leaves out Order.customerId');
    });

    test('a computed value cannot be checked', () {
      rejected(find('{ "amount": { "\$slice": 1 } }'), 'cannot be checked; use an aggregate');
    });
  });
}
