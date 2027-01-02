import 'dart:io';

import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/generators/database_generator.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/model/reserved_words.dart';
import 'package:graphlink/src/naming_convention.dart';
import 'package:graphlink/src/serializers/client_serializers/python/python_client_serializer.dart';
import 'package:graphlink/src/serializers/python/python_serializer.dart';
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

GLParser _parser({bool includeNulls = false, bool apq = false}) => GLParser(
    naming: NamingConvention.python,
    reservedWords: pythonReservedWords,
    autoGenerateQueries: true,
    generateAllFieldsFragments: true,
    includeNulls: includeNulls,
    persistedQueries: apq);

String _client({bool includeNulls = false, bool apq = false, String schema = _schema}) {
  final parser = _parser(includeNulls: includeNulls, apq: apq)..parse(schema);
  final client = PythonClientSerializer(parser, PythonSerializer(parser));
  return [client.getQueriesClass(), client.getMutationsClass()].nonNulls.map((f) => f.toFileContent()).join('\n');
}

String _input(String name, {bool includeNulls = false}) {
  final parser = _parser(includeNulls: includeNulls)..parse(_schema);
  return PythonSerializer(parser).serializeInputDefinition(parser.inputs[name]!);
}

String _omitted(String key, String name, [String? value]) => '**({"$key": ${value ?? 'self.$name'}} if self.$name is not None else {})';

void main() {
  group('to_json', () {
    test('leaves a null out unless the field carries the directive', () {
      final out = _input('ProfileInput');
      expect(out, contains('"name": self.name,'));
      expect(out, contains(_omitted('age', 'age')));
      expect(out, contains('"id": self.id'));
      expect(out, allOf(isNot(contains('if self.name is not None')), isNot(contains('if self.id is not None'))));
    });

    test('with includeNulls only the opted out field is left out', () {
      final out = _input('ProfileInput', includeNulls: true);
      expect(out, contains('"name": self.name,'));
      expect(out, contains(_omitted('age', 'age')));
      expect(out, isNot(contains('if self.name is not None')));
    });

    test('a oneOf input always leaves nulls out', () {
      final out = _input('Choice', includeNulls: true);
      expect(out, contains(_omitted('a', 'a')));
      expect(out, contains(_omitted('b', 'b')));
    });
  });

  group('operation variables', () {
    test('a null argument is left out unless it carries the directive', () {
      final out = _client();
      expect(out, contains('"id": id,'));
      expect(out, contains('**({"filter": filter} if filter is not None else {})'));
      expect(out, contains('"cursor": cursor,'));
      expect(out, isNot(contains('if cursor is not None')));
      expect(out, contains('**({"profile": profile.to_json()} if profile is not None else {})'));
      expect(out, contains('**({"choice": choice.to_json()} if choice is not None else {})'));
    });

    test('with includeNulls every argument is written', () {
      final out = _client(includeNulls: true);
      expect(out, contains('"filter": filter,'));
      expect(out, isNot(contains('if filter is not None')));
      expect(out, contains('"profile": (None if profile is None else profile.to_json()),'));
    });

    test('a multipart upload keeps the placeholder of a given file', () {
      final out = _client();
      expect(out, contains('"file": None,'));
      expect(out, contains('**({"label": label} if label is not None else {})'));
      expect(out, contains('"note": note'));
      expect(out, isNot(contains('if note is not None')));
    });

    test('a split query does not bring a left out variable back as null', () {
      final out = _client(schema: '''
type User { id: ID! }
type Query {
  user(filter: String, cursor: String @glIncludeNulls, id: ID!): User @glCache(ttl: 60)
}
''');
      expect(out, contains('**({"filter": gl_variables__["filter"]} if "filter" in gl_variables__ else {})'));
      expect(out, contains('"cursor": gl_variables__.get("cursor")'));
      expect(out, contains('"id": gl_variables__.get("id")'));
    });

    test('a split query does not bring back the variables of an absent field arguments object', () {
      final out = _client(schema: '''
type User { id: ID! posts(first: Int @glIncludeNulls): [String!]! }
type Query { user(id: ID!): User @glCache(ttl: 60) }
''');
      expect(out, contains('**({"postsFirst": gl_variables__["postsFirst"]} if "postsFirst" in gl_variables__ else {})'));
    });

    test('with persisted queries the same variables are sent', () {
      expect(_client(apq: true), contains('**({"filter": filter} if filter is not None else {})'));
    });
  });

  group('to_store', () {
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
      directory = Directory.systemTemp.createTempSync('python_include_nulls');
      final config = GeneratorConfig.fromJson({
        'outputDir': directory.path,
        'typeMappings': {'ID': 'str'},
        'mongodbConfig': {'python': <String, dynamic>{}},
      });
      final parser = createGrammar(config)..parse(schema, validate: false);
      parser.parse(buildExtraGql(parser, config)!);
      final paths = await generateDatabaseClasses(parser, config, DateTime.now());
      files = {for (final path in paths) path.substring(directory.path.length + 1): File(path).readAsStringSync()};
    });

    tearDownAll(() => directory.deleteSync(recursive: true));

    test('an entity leaves a null out unless the field carries the directive', () {
      final user = files['types/user.py']!;
      expect(user, contains(_omitted('nickname', 'nickname')));
      expect(user, contains('"bio": self.bio,'));
      expect(user, isNot(contains('if self.bio is not None')));
      expect(user, contains('".columns.a_": (None if self.address is None else self.address.to_store())'));
      expect(user, contains(_omitted('.columns.h_', 'home', 'self.home.to_store()')));
    });

    test('an insert input does the same', () {
      final input = files['inputs/user_input.py']!;
      expect(input, contains('if self.nickname is not None:'));
      expect(input, isNot(contains('if self.bio is not None')));
      expect(input, contains('document["bio"] = self.bio'));
    });
  });
}
