import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:test/test.dart';

const schema = r'''
type User @glEntity(name: "users") {
  id: ID! @glId
  name: String! @glField(name: "user_name")
  age: Int
  tags: [String!]!
  createdAt: DateTime!
}
scalar DateTime
type Sales {
  region: String @glGroupBy(field: "name")
  year: Int @glGroupBy(field: "createdAt", part: YEAR)
  orders: Long! @glAggregate(fn: COUNT)
}
scalar Long
type Totals { orders: Long! @glAggregate(fn: COUNT) }
input UserFilter @glFilter(entity: "User") { name: String }
input UserPatch @glPatch(entity: "User") { name: String! tags: [String!]! createdAt: DateTime! }
input UserInput @glMapsTo(type: "User") { name: String! tags: [String!]! createdAt: DateTime! }
type Query { version: String }
type Mutation { logout: Boolean }
extend type Query @glData(entity: "User") {
  users(filter: UserFilter): [User!]!
  user(filter: UserFilter!): User
  sales: [Sales!]!
  total: Totals!
}
extend type Mutation @glData(entity: "User") {
  saveUser(filter: UserFilter!, patch: UserPatch!): GLUpsertResult!
  popUser(filter: UserFilter!): User
}
''';

GLParser parse() {
  final config = GeneratorConfig.fromJson({
    'typeMappings': {'DateTime': 'String', 'Long': 'int'},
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
  setUpAll(() => parser = parse());

  GLDataOperation operation(String root, String name) => parser.dataOperationOf(parser.types[root]!.getFieldByName(name)!)!;

  group('the sort ends with something unique', () {
    test('the id of a document for a read', () {
      for (final name in ['users', 'user']) {
        expect(parser.optionsTypeOf(operation('Query', name))!.tieBreakers, [
          ['_id', 1]
        ]);
      }
      expect(parser.optionsTypeOf(operation('Mutation', 'popUser'))!.tieBreakers, [
        ['_id', 1]
      ]);
    });

    test('every key of a group, by its name in the result', () {
      expect(parser.optionsTypeOf(operation('Query', 'sales'))!.tieBreakers, [
        ['region', 1],
        ['year', 1]
      ]);
    });

    test('a result of one row has no options', () {
      expect(parser.optionsTypeOf(operation('Query', 'total')), isNull);
    });
  });

  test('an upsert needs every non-null field but the id, under its stored name', () {
    expect(parser.requiredStoredPathsOf(operation('Mutation', 'saveUser').entity), ['user_name', 'tags', 'createdAt']);
  });

  test('regexOptions needs the regex of its comparison type', () {
    final comparison = parser.generatedComparisonTypes.firstWhere((i) => i.token == 'GLStringFilter');
    GLField? needed(GLFilterOperator operator) => parser.requiredMemberOf(
        comparison, comparison.fields.firstWhere((f) => parser.filterOperatorOf(f) == operator));
    expect(needed(GLFilterOperator.regexOptions)?.name.token, 'regex');
    expect(needed(GLFilterOperator.regex), isNull);
    expect(needed(GLFilterOperator.eq), isNull);
  });
}
