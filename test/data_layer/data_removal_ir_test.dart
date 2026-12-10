import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_input_mapping.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/gl_graphql_serializer.dart';
import 'package:test/test.dart';

const schema = r'''
scalar DateTime
enum Status { ON OFF }
enum Color { RED }
enum Shared { A }
interface Stamped { at: DateTime }
type User implements Stamped @glEntity { id: ID! @glId at: DateTime status: Status shared: Shared address: Address }
type Address { city: String color: Color }

type Account { id: ID! shared: Shared }

input UserFilter @glFilter(entity: "User") { id: ID }
input UserPatch @glPatch(entity: "User") { status: Status }
input AddressInput { city: String }
input UserInput { address: AddressInput }
input SignUp @glMapsTo(type: "User") { name: String! @glMapField(to: "id") }

type Query { account: Account }
type Mutation @glData(entity: "User") {
  insertUser(user: UserInput!): ID!
  banUsers(filter: UserFilter!, patch: UserPatch!): GLUpdateResult!
}
extend type Mutation { signUp(input: SignUp!): Account! }
extend type Query @glData(entity: "User") { findUsers(filter: UserFilter): [User!]! }

enum Kind { A }
type Order @glEntity { id: ID! @glId lines: [Line!] }
type Line { kind: Kind }
input LineInput { kind: Kind }
input OrderPatch @glPatch(entity: "Order") { lines: [LineInput!] }
''';

const operations = r'''
fragment userId on User { id }
query users { findUsers { ...userId } }
query me { account { id } }
''';

GLParser parse(String source, {String mode = 'client'}) {
  final config = GeneratorConfig.fromJson({
    'mode': mode,
    'typeMappings': {'DateTime': 'String'},
    if (mode == 'client')
      'clientConfig': {
        'java': {'packageName': 'com.example.api'}
      }
    else
      'serverConfig': {
        'spring': {'basePackage': 'com.example'}
      },
    'mongodbConfig': {
      'java': {'packageName': 'com.example.db'}
    },
  });
  final parser = createGrammar(config);
  parser.parse(source, validate: false);
  final extra = buildExtraGql(parser, config);
  parser.parse(extra ?? 'scalar Long\ntype GLDeleteResult { deleted: Long! }\ntype GLUpdateResult { matched: Long! }');
  return parser;
}

void main() {
  for (final mode in ['client', 'server']) {
    group('the $mode run', () {
      late GLParser parser;
      setUpAll(() => parser = parse(mode == 'client' ? '$schema$operations' : schema, mode: mode));

      test('has no data types', () {
        for (final name in ['User', 'Address', 'GLUpdateResult']) {
          expect(parser.types.keys, isNot(contains(name)));
        }
        expect(parser.interfaces.keys, isNot(contains('Stamped')));
        expect(parser.types.keys, contains('Account'));
      });

      test('has nothing of a patch no operation takes', () {
        expect(parser.inputs.keys, isNot(contains('OrderPatch')));
        expect(parser.inputs.keys, isNot(contains('LineInput')));
        expect(parser.enums.keys, isNot(contains('Kind')));
      });

      test('has no data inputs', () {
        for (final name in ['UserFilter', 'UserPatch', 'UserInput', 'AddressInput']) {
          expect(parser.inputs.keys, isNot(contains(name)));
        }
      });

      test('keeps an input the app takes, without its mapping', () {
        final input = parser.inputs['SignUp']!;
        expect(input.mapsTo, isEmpty);
        expect(input.getFieldByName('name')!.hasDirective(glMapField), isFalse);
      });

      test('drops the enums only data uses', () {
        expect(parser.enums.keys, isNot(contains('Status')));
        expect(parser.enums.keys, isNot(contains('Color')));
        expect(parser.enums.keys, contains('Shared'));
      });

      test('has no data operations', () {
        final fields = parser.types['Query']!.fields.map((f) => f.name.token);
        expect(fields, contains('account'));
        expect(fields, isNot(contains('findUsers')));
        expect(parser.types['Mutation']!.fields.map((f) => f.name.token), ['signUp']);
        expect(parser.queries.values.map((q) => q.tokenInfo.token), isNot(contains('users')));
        expect(parser.queries.values.map((q) => q.tokenInfo.token), isNot(contains('findUsers')));
        expect(parser.fragments.keys.where((k) => k.contains('User') || k == 'userId'), isEmpty);
      });

      test('emits a schema without the data layer', () {
        final sdl = GLGraphqlSerializer(parser).generateSchema();
        for (final word in ['User ', 'UserFilter', 'findUsers', 'insertUser', '@glData', '@glEntity', '@glMapsTo(']) {
          expect(sdl, isNot(contains(word)), reason: word);
        }
      });
    });
  }

  test('a root type with only data fields is removed', () {
    final parser = parse('type User @glEntity { id: ID! @glId } type Query { a: String } '
        'type Mutation @glData(entity: "User") { drop(f: F!): GLDeleteResult! } input F @glFilter(entity: "User") { id: ID }');
    expect(parser.types.keys, isNot(contains('Mutation')));
  });

  group('rejects', () {
    Matcher rejects(String message) =>
        throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains(message)));

    test('an app operation returning an interface only entities implement', () {
      expect(
          () => parse('interface N { id: ID! } type User implements N @glEntity { id: ID! @glId } type Query { n: N }'),
          rejects('Query.n returns the data type N'));
    });

    test('an app type mapped to an entity by @glSkipOnServer', () {
      expect(
          () => parse('type User @glEntity { id: ID! @glId } type V @glSkipOnServer(mapTo: "User") { id: ID! } '
              'type Query { a: String }'),
          rejects('V: User is a data type'));
    });
  });

  group('a schema whose queries are all data queries', () {
    const dataOnly = r'''
type User @glEntity { id: ID! @glId }
type Account { id: ID! }
type Query @glData(entity: "User") { findUsers: [User!]! }
type Mutation { touch(id: ID!): Account! }
''';

    test('is rejected for a server', () {
      expect(() => parse(dataOnly, mode: 'server'),
          throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains('without a query'))));
    });

    test('is accepted for a client', () => expect(parse(dataOnly).types.keys, isNot(contains('Query'))));

    test('is accepted for a server with a query of its own', () {
      expect(parse('$dataOnly extend type Query { me: Account }', mode: 'server').types.keys, contains('Query'));
    });
  });
}
