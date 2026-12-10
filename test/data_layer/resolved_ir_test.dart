import 'dart:io';

import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/generators/database_generator.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_sort_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:test/test.dart';

const schema = '''
scalar DateTime
enum Level { LOW HIGH }
type User @glEntity {
  id: ID! @glId
  tenant: String
  password: String   @glResolved
  orders: [Order!]   @glResolved(by: ["id"], infer: false)
  stats: Stats!      @glResolved(by: ["tenant", "id"], batch: false)
  level: Level       @glResolved(by: ["tenant"])
  seen: [DateTime!]  @glResolved
}
type Order @glEntity {
  id: ID! @glId
  customerId: ID!
  customer: User @glResolved(by: ["customerId"], infer: false)
}
type Stats { total: Int! detail: Detail }
type Detail { a: Int }
type Query { a: String }
''';

GeneratorConfig config([String outputDir = 'unused']) => GeneratorConfig.fromJson({
      'outputDir': outputDir,
      'typeMappings': {'DateTime': 'String'},
      'mongodbConfig': {
        'java': {'packageName': 'com.example.db'}
      },
    });

GLParser parse(String source, {bool database = true}) {
  final parser = createGrammar(config());
  if (!database) parser.storeSerialization = false;
  parser.parse(source);
  return parser;
}

Matcher rejects(String message) =>
    throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains(message)));

void main() {
  late GLParser parser;
  setUpAll(() => parser = parse(schema));

  GLResolver resolver(String type, String field) => parser.resolverOf(parser.types[type]!.getFieldByName(field)!)!;

  group('resolvers', () {
    test('one per resolved field, grouped by entity', () {
      expect(parser.resolversOf(parser.types['User']!).map((r) => r.field.name.token),
          ['password', 'orders', 'stats', 'level', 'seen']);
      expect(parser.resolversOf(parser.types['Order']!).map((r) => r.field.name.token), ['customer']);
      expect(parser.resolverInterfaceName(parser.types['User']!), 'UserResolvers');
    });

    test('the key is the id unless by says otherwise', () {
      expect(resolver('User', 'password').keyFields.map((f) => f.name.token), ['id']);
      expect(resolver('Order', 'customer').keyFields.map((f) => f.name.token), ['customerId']);
      expect(resolver('User', 'level').keyFields.map((f) => f.name.token), ['tenant']);
    });

    test('one key field gives its type, never null', () {
      expect(resolver('User', 'orders').keyClassName, isNull);
      expect(resolver('User', 'orders').keyType.token, 'ID');
      expect(resolver('User', 'level').keyType.token, 'String');
      expect(resolver('User', 'level').keyType.nullable, isFalse);
    });

    test('several key fields give a key class', () {
      final stats = resolver('User', 'stats');
      expect(stats.keyFields.map((f) => f.name.token), ['tenant', 'id']);
      expect(stats.keyClassName, 'UserStatsKey');
      expect(stats.keyType.token, 'UserStatsKey');
    });

    test('a nullable key field is flagged', () {
      expect(resolver('User', 'stats').hasNullableKey, isTrue);
      expect(resolver('User', 'orders').hasNullableKey, isFalse);
    });

    test('batched by default', () {
      expect(resolver('User', 'orders').batch, isTrue);
      expect(resolver('User', 'stats').batch, isFalse);
    });

    test('what a missing key gives', () {
      expect(resolver('User', 'password').onMissing, GLMissingResult.nullValue);
      expect(resolver('User', 'orders').onMissing, GLMissingResult.emptyList);
      expect(resolver('User', 'stats').onMissing, GLMissingResult.error);
    });
  });

  group('a resolved field is not stored', () {
    test('it is not a stored field', () {
      expect(parser.storedFieldsOf(parser.types['User']!).map((f) => f.name.token), ['id', 'tenant']);
    });

    test('its type, enums and tags stay out of the store', () {
      expect(parser.embeddedTypes, isEmpty);
      expect(parser.storeTypes.map((t) => t.token), unorderedEquals(['User', 'Order']));
      expect(parser.storeEnums, isEmpty);
      expect(parser.storeTagsOf(parser.types['User']!), {GLStoreTag.objectId});
    });

    test('it cannot be sorted on', () {
      expect(parser.enums[parser.sortFieldEnumName(parser.types['User']!)]!.values.map((v) => v.value.token),
          ['ID', 'TENANT']);
    });
  });

  group('rejects', () {
    void user(String fields, String message) => expect(
        () => parse('type User @glEntity { id: ID! @glId $fields } type Query { a: String }'), rejects(message));

    test('an unknown key', () => user('a: Int @glResolved(by: ["nope"])', "User.a: 'nope' is not a field of User"));

    test('an empty by', () => user('a: Int @glResolved(by: [])', "User.a: 'by' must name at least one field"));

    test('a key named twice', () => user('a: Int @glResolved(by: ["id", "id"])', "User.a: 'by' names a field twice"));

    test('a resolved key', () {
      user('a: Int @glResolved b: Int @glResolved(by: ["a"])', "User.b: 'a' is resolved itself");
    });

    test('a list key', () => user('t: [ID!] a: Int @glResolved(by: ["t"])', "User.a: 't' cannot be a key"));

    test('a resolved id', () {
      expect(() => parse('type User @glEntity { id: ID! @glId @glResolved } type Query { a: String }'),
          rejects('User.id: the @glId field cannot be @glResolved'));
    });

    test('a stored name on a resolved field', () {
      user('a: Int @glResolved @glField(name: "b")', 'User.a: a @glResolved field is not stored');
    });

    test('a stored field under the name of a resolved one', () {
      user('a: Int @glResolved b: Int @glField(name: "a")', "User.a: User.b is stored as 'a'");
    });

    test('a field outside an entity', () {
      user('s: S }  type S { a: Int @glResolved', 'S.a: @glResolved only applies to fields of an @glEntity');
    });

    test('a filter or a patch on a resolved field', () {
      const entity = 'type User @glEntity { id: ID! @glId a: Int @glResolved } type Query { x: String }';
      expect(() => parse('$entity input F @glFilter(entity: "User") { a: Int }'),
          rejects('F.a: a resolved field cannot be filtered'));
      expect(() => parse('$entity input P @glPatch(entity: "User") { a: Int }'),
          rejects('P.a: a resolved field cannot be patched'));
    });

    test('declared types that take a generated name', () {
      user('a: Int @glResolved } type UserResolvers { x: Int', "'UserResolvers' is the name of a generated type");
      user('t: ID a: Int @glResolved(by: ["t", "id"]) } type UserAKey { x: Int',
          "'UserAKey' is the name of a generated type");
    });
  });

  test('without database output, resolved fields are validated and get no resolver', () {
    expect(parse(schema, database: false).resolvers, isEmpty);
    expect(
        () => parse('type User @glEntity { id: ID! @glId a: Int @glResolved(by: ["x"]) } type Query { a: String }',
            database: false),
        rejects("'x' is not a field of User"));
  });

  group('what the generated operations call', () {
    late GLParser operations;
    setUpAll(() => operations = parse(r'''
type User @glEntity {
  id: ID! @glId
  name: String @glField(name: "user_name")
  password: String @glResolved
  orders: [Order!] @glResolved(infer: false)
  stats: Stats @glResolved(by: ["name"])
}
type Order @glEntity { id: ID! @glId total: Int! @glField(name: "amount") userId: ID! user: User @glResolved(by: ["userId"], infer: false) }
enum Mood { GOOD BAD }
type Stats { mood: Mood visits: Int }
type Query { a: String }
input F @glFilter(entity: "User") { id: ID }
extend type Query @glData(entity: "User") { findUsers: [User!]! countUsers(filter: F): Int! }
query totals { findUsers { orders { total user { name } } } }
query brief { findUsers { password stats { visits } } }
'''));

    List<GLResolvedCall> calls(String operation) => operations.resolvedCallsOf(
        operations.generatedDataOperations.firstWhere((p) => p.query.tokenInfo.token == operation));

    test('one call per selected resolved field', () {
      expect(calls('brief').map((c) => c.resolver.field.name.token), ['password', 'stats']);
      expect(calls('countUsers'), isEmpty);
    });

    test('a method per shape of the field', () {
      expect(calls('brief').first.method, 'password');
      expect(calls('brief').last.method, startsWith('stats_'));
      expect(calls('totals').single.method, startsWith('orders_'));
    });

    test('the selection under the field, with what is stored', () {
      final selection = calls('totals').single.selection;
      expect(selection['total'], 'amount');
      expect(selection['userId'], 'userId');
      expect(selection.containsKey('user.name'), isTrue);
      expect(selection['user.name'], isNull);
    });

    test('an interface per entity whose resolved fields are returned', () {
      expect(operations.resolverInterfaces.keys.map((e) => e.token), contains('User'));
    });

    test('what only resolved fields reach', () {
      expect(operations.resolvedOnlyTypes.map((t) => t.token), contains('Stats'));
      expect(operations.resolvedOnlyTypes.map((t) => t.token), isNot(contains('Order')));
      expect(operations.resolvedOnlyEnums.map((e) => e.token), ['Mood']);
    });
  });

  test('Swift does not generate resolved fields', () async {
    final directory = Directory.systemTemp.createTempSync('resolved');
    addTearDown(() => directory.deleteSync(recursive: true));
    final swift = GeneratorConfig.fromJson({
      'outputDir': directory.path,
      'mongodbConfig': {
        'swift': {'moduleName': 'Example'}
      },
    });
    await expectLater(generateDatabaseClasses(parser, swift, DateTime.now()),
        rejects('User.password: @glResolved fields are only generated for Java, Kotlin, TypeScript, Python, Go and Dart so far'));
    expect(directory.listSync(), isEmpty);
  });
}
