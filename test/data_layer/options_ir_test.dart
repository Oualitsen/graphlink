import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:test/test.dart';

const model = '''
type User @glEntity { id: ID! @glId name: String! }
input UserFilter @glFilter(entity: "User") { name: String }
input UserPatch @glPatch(entity: "User") { name: String }
input UserInput { name: String! }
''';

const operations = '''
type Query @glData(entity: "User") {
  findUsers(filter: UserFilter): [User!]!
  findUser(filter: UserFilter!): User
  countUsers(filter: UserFilter): Long!
  hasUser(filter: UserFilter!): Boolean!
}
type Mutation @glData(entity: "User") {
  createUser(user: UserInput!): ID!
  banUsers(filter: UserFilter!, patch: UserPatch!): GLUpdateResult!
  deleteUsers(filter: UserFilter!): GLDeleteResult!
  touchUser(filter: UserFilter!, patch: UserPatch!): User
  popUser(filter: UserFilter!): User
}
query names { findUsers { name } }
''';

GLParser parse(String source) {
  final config = GeneratorConfig.fromJson({
    'mongodbConfig': {
      'java': {'packageName': 'com.example.db'}
    },
  });
  final parser = createGrammar(config);
  parser.parse(source, validate: false);
  parser.parse(buildExtraGql(parser, config)!);
  return parser;
}

Matcher rejects(String message) =>
    throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains(message)));

void main() {
  late GLParser parser;
  setUpAll(() => parser = parse('$model$operations'));

  test('reads and single document writes take options', () {
    final options = {
      for (final type in parser.optionsTypes.values) type.name: '${type.sortFields.token} ${type.paging}'
    };
    expect(options, {
      'GLFindUsersOptions': 'GLUserSortField true',
      'GLFindUserOptions': 'GLUserSortField false',
      'GLTouchUserOptions': 'GLUserSortField false',
      'GLPopUserOptions': 'GLUserSortField false',
    });
  });

  test('every selection of a field shares them', () {
    final query = parser.queries.values.firstWhere((q) => q.tokenInfo.token == 'names');
    final projected = parser.dataProjections[query]!.single;
    expect(parser.optionsTypeOf(projected.operation)!.name, 'GLFindUsersOptions');
  });

  test('a count has none', () {
    expect(parser.optionsTypeOf(parser.dataOperationOf(parser.types['Query']!.getFieldByName('countUsers')!)!), isNull);
  });

  test('a declared type cannot take the name', () {
    expect(() => parse('$model input GLFindUsersOptions { a: Int } type Query @glData(entity: "User") { findUsers: [User!]! }'),
        rejects("'GLFindUsersOptions' is the name of a generated type"));
  });

  test('a query and a mutation cannot need the same name', () {
    expect(
        () => parse('$model type Query @glData(entity: "User") { user(f: UserFilter!): User } '
            'type Mutation @glData(entity: "User") { user(f: UserFilter!): User }'),
        rejects("another operation already needs the name 'GLUserOptions'"));
  });
}
