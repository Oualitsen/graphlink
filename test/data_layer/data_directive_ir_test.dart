import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:test/test.dart';

const model = '''
type User @glEntity { id: ID! @glId name: String! }
type Account { id: ID! }
input UserFilter @glFilter(entity: "User") { name: String }
input UserPatch @glPatch(entity: "User") { name: String }
input UserInput @glMapsTo(type: "User") { name: String! }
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

Set<String> dataFields(GLParser parser) => {for (final field in parser.dataOperations.keys) field.name.token};

bool marked(GLParser parser, String root, String field) =>
    parser.types[root]!.getFieldByName(field)!.hasDirective(glData);

void main() {
  group('@glData', () {
    test('on a field', () {
      final parser = parse('$model type Query { users: [User!]! @glData version: String }');
      expect(dataFields(parser), {'users'});
    });

    test('on an extension reaches the fields of that block only', () {
      final parser = parse('$model type Query { version: String } '
          'extend type Query @glData { users: [User!]! count(f: UserFilter): Int! } '
          'extend type Query { health: String } '
          'type Mutation { logout: Boolean } '
          'extend type Mutation @glData { createUser(u: UserInput!): ID! }');
      expect(dataFields(parser), {'users', 'count', 'createUser'});
      expect(marked(parser, 'Query', 'version'), isFalse);
      expect(marked(parser, 'Query', 'health'), isFalse);
      expect(marked(parser, 'Mutation', 'logout'), isFalse);
      expect(parser.types['Query']!.hasDirective(glData), isFalse);
    });

    test('on the root type reaches the fields of that block only', () {
      final parser = parse('$model type Query @glData { users: [User!]! } extend type Query { version: String } '
          'type Mutation @glData { createUser(u: UserInput!): ID! }');
      expect(dataFields(parser), {'users', 'createUser'});
      expect(marked(parser, 'Query', 'version'), isFalse);
      expect(parser.types['Query']!.hasDirective(glData), isFalse);
    });

    test('on several extensions of the same root', () {
      final parser = parse('$model type Query { a: String } '
          'extend type Query @glData { users: [User!]! } extend type Query @glData { count(f: UserFilter): Int! }');
      expect(dataFields(parser), {'users', 'count'});
    });

    test('on an extension without a base type', () {
      expect(dataFields(parse('$model extend type Query @glData { users: [User!]! }')), {'users'});
    });

    test('follows a renamed root', () {
      final parser = parse('$model schema { query: Root } type Root { a: String } '
          'extend type Root @glData { users: [User!]! }');
      expect(dataFields(parser), {'users'});
    });

    test('keeps an API operation with a mapped input out of the data layer', () {
      final parser = parse('$model type Query { a: String } '
          'type Mutation { signUp(u: UserInput!): Account! insertUser(u: UserInput!): ID! @glData }');
      expect(dataFields(parser), {'insertUser'});
    });

    group('is required', () {
      void missing(String root, String field, String reason) => expect(
          () => parse('$model type Query { a: String } extend type $root { $field }'),
          rejects('$reason, so it must be marked @glData'));

      test('to return an entity', () => missing('Query', 'users: [User!]!', 'Query.users returns User'));
      test('to take a filter', () => missing('Query', 'count(f: UserFilter): Int', 'Query.count takes UserFilter'));
      test('to take a patch',
          () => missing('Mutation', 'rename(p: UserPatch!): Boolean', 'Mutation.rename takes UserPatch'));
      test('to return a write result',
          () => missing('Mutation', 'purge: GLDeleteResult!', 'Mutation.purge returns GLDeleteResult'));
    });

    test('needs a data signature', () {
      expect(() => parse('$model type Query { version: String @glData }'),
          rejects('a data query returns an entity or takes a @glFilter input'));
    });

    group('is rejected', () {
      const placement = '@glData goes on the Query or Mutation type, or on one of their fields';
      test('on another type',
          () => expect(() => parse('$model extend type Account @glData { b: String }'), rejects(placement)));
      test('on the subscriptions', () {
        expect(() => parse('$model type Query { a: String } extend type Subscription @glData { a: String }'),
            rejects(placement));
      });
      test('on another field', () {
        expect(() => parse('$model type Query { a: String } type Other { b: String @glData }'),
            rejects('Other.b: @glData only applies to Query and Mutation fields'));
      });
    });
  });

  group('data and app types are separate', () {
    const embedded = 'type Home @glEntity { id: ID! @glId address: Address } type Address { city: String }';
    void rejected(String source, String message) => expect(() => parse('$model $embedded $source'), rejects(message));

    test('an unmarked operation cannot return an embedded type', () {
      rejected('type Query { a: Address }', 'Query.a returns the data type Address, which the app cannot serve');
    });
    test('a subscription cannot return an entity', () {
      rejected('type Query { a: String } type Subscription { u: User }',
          'Subscription.u returns the data type User, which the app cannot serve');
    });
    test('a data operation cannot return an app type', () {
      rejected('type Query { a(f: UserFilter): Account @glData }',
          'Query.a is @glData, so it cannot return the app type Account');
    });
    test('an app type cannot hold an entity', () {
      rejected('type W { user: User } type Query { a: String }', 'W.user: User is a data type');
    });
    test('an app type cannot hold an embedded type', () {
      rejected('type W { at: Address } type Query { a: String }', 'W.at: Address is a data type');
    });
    test('an app type cannot hold a write result', () {
      rejected('type W { r: GLDeleteResult } type Query { a: String }', 'W.r: GLDeleteResult is a data type');
    });
    test('the type of a resolved field is a data type', () {
      rejected(
          'type P @glEntity { id: ID! @glId a: Account @glResolved } type Query { a: Account }',
          'Query.a returns the data type Account');
    });
    test('a union cannot include a data type', () {
      rejected('union U = User | Account type Query { a: String }', 'U: User is a data type');
    });
    test('an app input cannot hold a filter', () {
      rejected('input W { f: UserFilter } type Query { a(w: W): String }', 'W.f: UserFilter is a data input');
    });
    test('enums are shared', () {
      expect(
          () => parse('enum E { X } type A @glEntity { id: ID! @glId e: E } type W { e: E } type Query { a: W }'),
          returnsNormally);
    });
    test('without database output too', () {
      expect(() => GLParser().parse('$model type Query { users: [User!]! }'),
          rejects('Query.users returns User, so it must be marked @glData'));
    });
  });

  group('skip directives are rejected', () {
    for (final directive in ['@glSkipOnClient', '@glSkipOnServer']) {
      group(directive, () {
        void skipped(String source, String path) => expect(
            () => parse('$source type Query { a: String }'), rejects('$path: $directive is not allowed'));

        test('on an entity', () => skipped('type A $directive @glEntity { id: ID! @glId }', 'A'));
        test('on an entity field', () => skipped('type A @glEntity { id: ID! @glId b: Int $directive }', 'A.b'));
        test('on a resolved field',
            () => skipped('type A @glEntity { id: ID! @glId b: Int @glResolved $directive }', 'A.b'));
        test('on an embedded type',
            () => skipped('type A @glEntity { id: ID! @glId b: B } type B $directive { c: Int }', 'B'));
        test('on an embedded field',
            () => skipped('type A @glEntity { id: ID! @glId b: B } type B { c: Int $directive }', 'B.c'));
        test('on a stored enum value',
            () => skipped('type A @glEntity { id: ID! @glId e: E } enum E { X Y $directive }', 'E.Y'));
        test('on a filter', () => skipped('$model input F $directive @glFilter(entity: "User") { name: String }', 'F'));
        test('on a patch', () => skipped('$model input P $directive @glPatch(entity: "User") { name: String }', 'P'));
        test('on a data operation', () {
          expect(() => parse('$model type Query { users: [User!]! @glData $directive }'),
              rejects('Query.users: $directive is not allowed'));
        });
      });
    }

    test('but stay on API declarations', () {
      expect(() => parse('$model type Other { a: Int @glSkipOnClient } type Query { a: String @glSkipOnServer }'),
          returnsNormally);
    });
  });
}
