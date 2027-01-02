import 'dart:io';

import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/generators/database_generator.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_queries.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/model/reserved_words.dart';
import 'package:graphlink/src/naming_convention.dart';
import 'package:graphlink/src/serializers/client_serializers/go/go_client_serializer.dart';
import 'package:graphlink/src/serializers/go/go_serializer.dart';
import 'package:test/test.dart';

const _schema = '''
scalar Upload $glUpload

input ProfileInput @glIncludeNulls {
  name: String
  age: Int @glIncludeNulls(if: false)
  id: ID!
}
input Choice @oneOf { a: String b: Int }

type User { id: ID! name: String posts(first: Int): [String!]! }

type Query {
  user(id: ID!, filter: String, cursor: String @glIncludeNulls, profile: ProfileInput, choice: Choice): User
}
type Mutation { upload(file: Upload!, label: String, note: String @glIncludeNulls): User }
''';

GLParser _parser(String schema, {bool includeNulls = false, bool apq = false}) => GLParser(
    autoGenerateQueries: true,
    generateAllFieldsFragments: true,
    includeNulls: includeNulls,
    persistedQueries: apq,
    naming: NamingConvention.go,
    reservedWords: goReservedWords)
  ..parse(schema);

String _client({bool includeNulls = false, bool apq = false, String schema = _schema}) {
  final parser = _parser(schema, includeNulls: includeNulls, apq: apq);
  final client = GoClientSerializer(parser, GoSerializer(parser));
  return [
    for (final type in GLQueryType.values) client.getClassForType(type)?.body ?? '',
  ].join('\n').split('\n').map((l) => l.trim()).join('\n');
}

String _input(String name, {bool includeNulls = false}) {
  final parser = _parser(_schema, includeNulls: includeNulls);
  return GoSerializer(parser)
      .serializeInputDefinition(parser.inputs[name]!)
      .split('\n')
      .map((l) => l.trim())
      .join('\n');
}

Matcher _guarded(String field, String key) => contains('if v.$field != nil {\nm.Set("$key", v.$field)\n}');

void main() {
  group('toJson', () {
    test('leaves a null out unless the field carries the directive', () {
      final out = _input('ProfileInput');
      expect(out, allOf(contains('m.Set("name", v.Name)'), isNot(contains('if v.Name != nil'))));
      expect(out, _guarded('Age', 'age'));
      expect(out, allOf(contains('m.Set("id", v.Id)'), isNot(contains('if v.Id != nil'))));
    });

    test('with includeNulls only the opted out field is left out', () {
      final out = _input('ProfileInput', includeNulls: true);
      expect(out, allOf(contains('m.Set("name", v.Name)'), isNot(contains('if v.Name != nil'))));
      expect(out, _guarded('Age', 'age'));
    });

    test('a oneOf input always leaves nulls out', () {
      final out = _input('Choice', includeNulls: true);
      expect(out, _guarded('A', 'a'));
      expect(out, _guarded('B', 'b'));
    });
  });

  group('operation variables', () {
    test('a null argument is left out unless it carries the directive', () {
      final out = _client();
      expect(out, contains('"id": id,'));
      expect(out, contains('if glOpts__.Filter != nil {\nglVariables__["filter"] = glOpts__.Filter\n}'));
      expect(out, contains('"cursor": glOpts__.Cursor,'));
      expect(out, isNot(contains('if glOpts__.Cursor != nil')));
      expect(out, contains('if glOpts__.Profile != nil {\nglVariables__["profile"] = glOpts__.Profile\n}'));
      expect(out, contains('if glOpts__.Choice != nil {\nglVariables__["choice"] = glOpts__.Choice\n}'));
    });

    test('with includeNulls every argument is written', () {
      final out = _client(includeNulls: true);
      expect(out, contains('"filter": glOpts__.Filter,'));
      expect(out, isNot(contains('if glOpts__.Filter != nil')));
      expect(out, contains('"profile": glOpts__.Profile,'));
    });

    test('a multipart upload keeps the placeholder of a given file', () {
      final out = _client();
      expect(out, contains('"file": nil,'));
      expect(out, contains('if glOpts__.Label != nil {\nglVariables__["label"] = glOpts__.Label\n}'));
      expect(out, contains('"note": glOpts__.Note,'));
    });

    test('a split query does not bring a left out variable back as null', () {
      final out = _client(schema: '''
type User { id: ID! }
type Query {
  user(filter: String, cursor: String @glIncludeNulls, id: ID!): User @glCache(ttl: 60)
}
''');
      expect(out, contains('Variables: glPickVariables(glVariables__, "filter", "cursor", "id"),'));
    });

    test('a split query does not bring back the variables of an absent field arguments object', () {
      final out = _client(schema: '''
type User { id: ID! posts(first: Int @glIncludeNulls): [String!]! }
type Query { user(id: ID!): User @glCache(ttl: 60) }
''');
      expect(out, contains('glPickVariables(glVariables__, '));
      expect(out, contains('"postsFirst"'));
    });

    test('with persisted queries the same variables are sent', () {
      expect(_client(apq: true), contains('if glOpts__.Filter != nil {'));
    });

    test('a scalar with a codec is left out while the argument is null', () {
      const schema = '''
scalar Stamp
type Query { at(since: Stamp): String }
''';
      final parser = GLParser(
          autoGenerateQueries: true,
          generateAllFieldsFragments: true,
          naming: NamingConvention.go,
          reservedWords: goReservedWords)
        ..parse(schema);
      final out = GoClientSerializer(
              parser, GoSerializer(parser, typeMapOverrides: {'Stamp': 'time.Time'}))
          .getClassForType(GLQueryType.query)!
          .body;
      expect(out, contains('glVariables__["since"] = '));
      expect(out, contains('if glOpts__.Since != nil {'));
    });
  });

  group('toStore', () {
    late Directory directory;
    late Map<String, String> files;

    const schema = '''
type Address { city: String! street: String zip: String @glIncludeNulls }
type User @glEntity(name: "users") {
  id: ID! @glId
  nickname: String
  bio: String @glIncludeNulls
  address: Address @glField(storage: COLUMNS, prefix: "a_") @glIncludeNulls
  home: Address @glField(storage: COLUMNS, prefix: "h_")
}
input UserInput { nickname: String bio: String @glIncludeNulls }
input UserFilter @glFilter(entity: "User") { id: ID }
extend type Query { user(filter: UserFilter): User @glData(entity: "User") }
extend type Mutation { createUser(user: UserInput!): ID! @glData(entity: "User") }
''';

    setUpAll(() async {
      directory = Directory.systemTemp.createTempSync('go_include_nulls');
      final config = GeneratorConfig.fromJson({
        'outputDir': directory.path,
        'mongodbConfig': {
          'go': {'packageName': 'db'}
        },
      });
      final parser = createGrammar(config)..parse(schema, validate: false);
      parser.parse(buildExtraGql(parser, config)!);
      final paths = await generateDatabaseClasses(parser, config, DateTime.now());
      files = {
        for (final path in paths)
          path.substring(directory.path.length + 1):
              File(path).readAsStringSync().split('\n').map((l) => l.trim()).join('\n')
      };
    });

    tearDownAll(() => directory.deleteSync(recursive: true));

    String file(String name) => files.entries.singleWhere((e) => e.key.endsWith('/$name') || e.key == name).value;

    String toStore(String source) => source.substring(source.indexOf(') ToStore() (JsonObject, error) {'));

    test('an entity leaves a null out unless the field carries the directive', () {
      final user = toStore(file('user.go'));
      expect(user, contains('if v.Nickname != nil {'));
      expect(user, isNot(contains('if v.Bio != nil')));
      expect(user, isNot(contains('if v.Address != nil')));
      expect(user, contains('if v.Home != nil {'));
    });

    test('an insert input does the same', () {
      final input = toStore(file('user_input.go'));
      expect(input, contains('if v.Nickname != nil {'));
      expect(input, isNot(contains('if v.Bio != nil')));
      expect(input, contains('m.Set("bio", value)'));
    });
  });
}
