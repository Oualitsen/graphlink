import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:test/test.dart';

const entities = '''
scalar DateTime
scalar Money
scalar Tag
enum Status { ON OFF }
type User @glEntity {
  id: ID!  @glId
  name: String  @glField(name: "full_name")
  age: Int
  active: Boolean
  status: Status!
  created: DateTime
  balance: Money
  tag: Tag
  scores: [Int!]!
  address: Address
  previous: [Address!]!
  matrix: [[Int!]!]
}
type Address { city: String  zip: String }
type Query { a: String }
''';

const filters = '''
input UserFilter @glFilter(entity: "User") {
  id: ID
  name: String
  age: Int
  active: Boolean
  status: Status!
  created: DateTime
  balance: Money
  tag: Tag
  scores: Int
  address: AddressFilter
  previous: AddressFilter
}
input AddressFilter @glFilter(entity: "Address") { city: String }
''';

GLParser parse(String schema, {bool database = true}) {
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
  parser.parse(schema);
  return parser;
}

String sdl(GLType type) {
  final inner = type is GLListType ? '[${sdl(type.type)}]' : type.token;
  return type.nullable ? inner : '$inner!';
}

Map<String, String> membersOf(GLInputDefinition input) => {for (final f in input.fields) f.name.token: sdl(f.type)};

Matcher rejects(String message) =>
    throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains(message)));

void main() {
  group('comparison types', () {
    late GLParser parser;
    setUpAll(() => parser = parse('$entities$filters'));

    Map<String, String> comparison(String name) => membersOf(parser.inputs[name]!);

    test('only the used ones are generated', () {
      expect(
          parser.inputs.keys.where((k) => k.startsWith('GL')),
          unorderedEquals([
            'GLIDFilter', 'GLStringFilter', 'GLIntFilter', 'GLBooleanFilter', 'GLDateTimeFilter', 'GLMoneyFilter',
            'GLTagFilter', 'GLIntListFilter',
          ]));
    });

    test('strings and ids', () {
      expect(comparison('GLStringFilter'), {
        'eq': 'String', 'ne': 'String', 'in': '[String!]', 'nin': '[String!]', 'regex': 'String',
        'regexOptions': 'String', 'exists': 'Boolean',
      });
      expect(comparison('GLIDFilter')['eq'], 'ID');
      expect(comparison('GLIDFilter')['regex'], 'String');
    });

    test('numbers and ordered scalars', () {
      for (final entry in {'GLIntFilter': 'Int', 'GLDateTimeFilter': 'DateTime', 'GLMoneyFilter': 'Money'}.entries) {
        final name = entry.key;
        final type = entry.value;
        expect(comparison(name), {
          'eq': type, 'ne': type, 'gt': type, 'gte': type, 'lt': type, 'lte': type, 'in': '[$type!]',
          'nin': '[$type!]', 'exists': 'Boolean',
        });
      }
    });

    test('booleans and unordered scalars', () {
      expect(comparison('GLBooleanFilter'), {'eq': 'Boolean', 'ne': 'Boolean', 'exists': 'Boolean'});
      expect(comparison('GLTagFilter').keys, ['eq', 'ne', 'in', 'nin', 'exists']);
    });

    test('a list field adds all and size to the element operators', () {
      expect(comparison('GLIntListFilter').keys,
          ['eq', 'ne', 'gt', 'gte', 'lt', 'lte', 'in', 'nin', 'exists', 'all', 'size']);
      expect(comparison('GLIntListFilter')['all'], '[Int!]');
      expect(comparison('GLIntListFilter')['size'], 'Int');
    });

    test('operators are named neutrally on the IR', () {
      final input = parser.inputs['GLStringFilter']!;
      expect(input.fields.map((f) => parser.filterOperatorOf(f)), [
        GLFilterOperator.eq, GLFilterOperator.ne, GLFilterOperator.isIn, GLFilterOperator.notIn,
        GLFilterOperator.regex, GLFilterOperator.regexOptions, GLFilterOperator.exists,
      ]);
    });
  });

  test('enum filters', () {
    final parser = parse('''$entities
input UserFilter @glFilter(entity: "User") { status: Status }
''');
    expect(membersOf(parser.inputs['GLStatusFilter']!),
        {'eq': 'Status', 'ne': 'Status', 'in': '[Status!]', 'nin': '[Status!]', 'exists': 'Boolean'});
  });

  group('filter members', () {
    late GLParser parser;
    setUpAll(() => parser = parse('$entities$filters'));

    GLFilterMember member(String input, String name) =>
        parser.filterMemberOf(parser.inputs[input]!.getFieldByName(name)!)!;

    test('each declared field gets an equality and an operator member, then and / or / not', () {
      expect(membersOf(parser.inputs['UserFilter']!), {
        'id': 'ID', 'idFilter': 'GLIDFilter',
        'name': 'String', 'nameFilter': 'GLStringFilter',
        'age': 'Int', 'ageFilter': 'GLIntFilter',
        'active': 'Boolean', 'activeFilter': 'GLBooleanFilter',
        'status': 'Status!',
        'created': 'DateTime', 'createdFilter': 'GLDateTimeFilter',
        'balance': 'Money', 'balanceFilter': 'GLMoneyFilter',
        'tag': 'Tag', 'tagFilter': 'GLTagFilter',
        'scores': 'Int', 'scoresFilter': 'GLIntListFilter',
        'address': 'AddressFilter',
        'previous': 'AddressFilter',
        'and': '[UserFilter!]', 'or': '[UserFilter!]', 'not': 'UserFilter',
      });
    });

    test('carry the stored name', () {
      expect(member('UserFilter', 'id').storedName, '_id');
      expect(member('UserFilter', 'nameFilter').storedName, 'full_name');
      expect(member('UserFilter', 'age').entityField!.name.token, 'age');
    });

    test('have a kind', () {
      expect(member('UserFilter', 'age').kind, GLFilterMemberKind.equality);
      expect(member('UserFilter', 'ageFilter').kind, GLFilterMemberKind.operators);
      expect(member('UserFilter', 'address').kind, GLFilterMemberKind.nested);
      expect(member('UserFilter', 'and').kind, GLFilterMemberKind.and);
      expect(member('UserFilter', 'or').kind, GLFilterMemberKind.or);
      expect(member('UserFilter', 'not').kind, GLFilterMemberKind.not);
      expect(member('UserFilter', 'and').storedName, isNull);
    });

    test('a nested filter on a list matches one element', () {
      expect(member('UserFilter', 'previous').elementMatch, isTrue);
      expect(member('UserFilter', 'address').elementMatch, isFalse);
    });

    test('a nested filter is a filter of its own', () {
      expect(membersOf(parser.inputs['AddressFilter']!).keys, ['city', 'cityFilter', 'and', 'or', 'not']);
    });
  });

  group('rejects', () {
    void check(String filter, String message) => expect(() => parse('$entities$filter'), rejects(message));

    test('a target that is not an entity or embedded type', () {
      check('input F @glFilter(entity: "Nope") { id: ID }', "F: 'Nope' is not an entity or embedded type");
    });

    test('an unknown field', () {
      check('input F @glFilter(entity: "User") { nope: ID }', 'F.nope: no such field on User');
    });

    test('another type', () {
      check('input F @glFilter(entity: "User") { age: String }', 'F.age: User.age is a Int');
    });

    test('a list: the element type is declared', () {
      check('input F @glFilter(entity: "User") { scores: [Int!] }', 'F.scores: declare the element type');
    });

    test('a nested list', () {
      check('input F @glFilter(entity: "User") { matrix: Int }', 'F.matrix: nested lists cannot be filtered');
    });

    test('a nested filter of another type', () {
      check('''
input F @glFilter(entity: "User") { address: G }
input G @glFilter(entity: "User") { age: Int }
''', 'F.address: needs a @glFilter input of Address');
    });

    test('a declared field that collides with a generated member', () {
      expect(
          () => parse('''
type User @glEntity { id: ID! @glId age: Int ageFilter: String }
input F @glFilter(entity: "User") { age: Int ageFilter: String }
type Query { a: String }
'''),
          rejects("F.ageFilter: 'ageFilter' is generated for 'age'"));
      expect(
          () => parse('''
type User @glEntity { id: ID! @glId and: String }
input F @glFilter(entity: "User") { and: String }
type Query { a: String }
'''),
          rejects("F.and: 'and' is a generated member"));
    });

    test('two filtered types that need one generated name', () {
      expect(
          () => parse('''
enum IntList { A }
type User @glEntity { id: ID! @glId scores: [Int!] kind: IntList }
input F @glFilter(entity: "User") { scores: Int kind: IntList }
type Query { a: String }
'''),
          rejects("Two filtered types need the generated name 'GLIntListFilter'"));
    });

    test('a declared type that takes a generated name', () {
      check('''
input GLIntFilter { a: Int }
input F @glFilter(entity: "User") { age: Int }
''', "'GLIntFilter' is the name of a generated type");
    });
  });

  test('without database output, filters are validated but not expanded', () {
    final parser = parse('$entities$filters', database: false);
    expect(parser.inputs['AddressFilter']!.fields.map((f) => f.name.token), ['city']);
    expect(parser.inputs.keys.where((k) => k.startsWith('GL')), isEmpty);
    expect(() => parse('$entities input F @glFilter(entity: "User") { nope: ID }', database: false),
        rejects('no such field'));
  });
}
