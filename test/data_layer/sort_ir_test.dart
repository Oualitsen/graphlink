import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_sort_extension.dart';
import 'package:test/test.dart';

const schema = '''
scalar DateTime
scalar Money
scalar Tag
enum Status { ON OFF }
type User @glEntity(name: "users") {
  id: ID!  @glId
  name: String  @glField(name: "full_name")
  age: Int
  active: Boolean
  status: Status
  createdAt: DateTime
  balance: Money
  tag: Tag
  userID: String
  scores: [Int!]
  address: Address
  previous: [Address!]
}
type Address { city: String  geo: Geo @glField(name: "location") }
type Geo { lat: Float  tags: [String!] }
type Order @glEntity { key: Tag! @glId  total: Float }
type Query { a: String }
''';

GLParser parse(String source, {bool database = true}) {
  final config = GeneratorConfig.fromJson({
    'typeMappings': {
      'DateTime': 'String',
      'Money': {'type': 'String', 'db': {'store': 'decimal', 'ordered': true}},
      'Tag': 'String',
    },
    'mongodbConfig': {
      'java': {'packageName': 'com.example.db'}
    },
  });
  final parser = createGrammar(config);
  if (!database) parser.storeSerialization = false;
  parser.parse(source);
  return parser;
}

List<String> valuesOf(GLParser parser, String name) => parser.enums[name]!.values.map((v) => v.value.token).toList();

Map<String, String> storedPathsOf(GLParser parser, String name) =>
    {for (final v in parser.enums[name]!.values) v.value.token: parser.sortPathOf(v)!};

Matcher rejects(String message) =>
    throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains(message)));

void main() {
  late GLParser parser;
  setUpAll(() => parser = parse(schema));

  test('one sort field enum per entity, none for embedded types, and one direction enum', () {
    expect(parser.enums.keys.where((k) => k.startsWith('GL')),
        unorderedEquals(['GLUserSortField', 'GLOrderSortField', 'GLSortDirection']));
  });

  test('lists sortable scalars and enums, and those of embedded objects', () {
    expect(valuesOf(parser, 'GLUserSortField'), [
      'ID', 'NAME', 'AGE', 'ACTIVE', 'STATUS', 'CREATED_AT', 'BALANCE', 'USER_ID', 'ADDRESS_CITY', 'ADDRESS_GEO_LAT',
    ]);
  });

  test('the id is sortable whatever its type', () {
    expect(valuesOf(parser, 'GLOrderSortField'), ['KEY', 'TOTAL']);
  });

  test('each value carries its stored path', () {
    final paths = storedPathsOf(parser, 'GLUserSortField');
    expect(paths['ID'], '_id');
    expect(paths['NAME'], 'full_name');
    expect(paths['ADDRESS_GEO_LAT'], 'address.location.lat');
  });

  test('directions are named on the IR', () {
    expect(valuesOf(parser, 'GLSortDirection'), ['ASC', 'DESC']);
    expect(parser.enums['GLSortDirection']!.values.map(parser.sortOrderOf),
        [GLSortOrder.ascending, GLSortOrder.descending]);
  });

  test('sort enums are never decoded, so they get no unknown value', () {
    expect(parser.enums['Status']!.unknownValue, isNotNull);
    expect(parser.enums['GLUserSortField']!.unknownValue, isNull);
    expect(parser.enums['GLSortDirection']!.unknownValue, isNull);
  });

  test('a recursive embedded object is listed once', () {
    final recursive = parse('''
type User @glEntity { id: ID! @glId root: Node }
type Node { label: String next: Node }
type Query { a: String }
''');
    expect(valuesOf(recursive, 'GLUserSortField'), ['ID', 'ROOT_LABEL']);
  });

  test('two fields that need the same value name are rejected', () {
    expect(
        () => parse('''
type User @glEntity { id: ID! @glId addressCity: String address: Address }
type Address { city: String }
type Query { a: String }
'''),
        rejects("GLUserSortField: 'addressCity' and 'address.city' both need the value ADDRESS_CITY"));
  });

  test('a declared type that takes a generated name is rejected', () {
    for (final name in ['GLUserSortField', 'GLSortDirection']) {
      expect(
          () => parse('''
enum $name { A }
type User @glEntity { id: ID! @glId }
type Query { a: String }
'''),
          rejects("'$name' is the name of a generated type"));
    }
  });

  test('nothing is generated without database output or without entities', () {
    expect(parse(schema, database: false).enums.keys.where((k) => k.startsWith('GL')), isEmpty);
    expect(parse('type Query { a: String }').enums.keys.where((k) => k.startsWith('GL')), isEmpty);
  });
}
