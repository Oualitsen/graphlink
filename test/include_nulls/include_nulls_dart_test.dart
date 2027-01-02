import 'dart:io';

import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/generators/database_generator.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/client_serializers/dart/dart_client_serializer.dart';
import 'package:graphlink/src/serializers/dart/dart_serializer.dart';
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

String _client({bool includeNulls = false, bool apq = false, String schema = _schema}) {
  final parser = GLParser(
      autoGenerateQueries: true, generateAllFieldsFragments: true, includeNulls: includeNulls, persistedQueries: apq)
    ..parse(schema);
  return DartClientSerializer(parser, DartSerializer(parser, importPrefix: ''), generateAdapters: true, httpAdapter: DartHttpAdapter.http)
      .generateClient()
      .toFileContent();
}

String _input(String name, {bool includeNulls = false}) {
  final parser = GLParser(includeNulls: includeNulls)..parse(_schema);
  return DartSerializer(parser, importPrefix: '').serializeInputDefinition(parser.inputs[name]!);
}

void main() {
  group('toJson', () {
    test('leaves a null out unless the field carries the directive', () {
      final out = _input('ProfileInput');
      expect(out, allOf(contains("'name': name,"), isNot(contains("if (name != null)"))));
      expect(out, contains("if (age != null) 'age': age,"));
      expect(out, allOf(contains("'id': id,"), isNot(contains("if (id != null)"))));
    });

    test('with includeNulls only the opted out field is left out', () {
      final out = _input('ProfileInput', includeNulls: true);
      expect(out, allOf(contains("'name': name,"), isNot(contains("if (name != null)"))));
      expect(out, contains("if (age != null) 'age': age,"));
    });

    test('a oneOf input always leaves nulls out', () {
      final out = _input('Choice', includeNulls: true);
      expect(out, contains("if (a != null) 'a': a,"));
      expect(out, contains("if (b != null) 'b': b,"));
    });
  });

  group('operation variables', () {
    test('a null argument is left out unless it carries the directive', () {
      final out = _client();
      expect(out, contains("'id': id,"));
      expect(out, contains("if (filter != null) 'filter': filter,"));
      expect(out, contains("'cursor': cursor,"));
      expect(out, isNot(contains("if (cursor != null)")));
      expect(out, contains("if (profile != null) 'profile': profile.toJson(),"));
      expect(out, contains("if (choice != null) 'choice': choice.toJson(),"));
    });

    test('with includeNulls every argument is written', () {
      final out = _client(includeNulls: true);
      expect(out, contains("'filter': filter,"));
      expect(out, isNot(contains('if (filter != null)')));
      expect(out, contains("'profile': profile?.toJson(),"));
    });

    test('a multipart upload keeps the placeholder of a given file', () {
      final out = _client();
      expect(out, contains("'file': null,"));
      expect(out, contains("if (label != null) 'label': label,"));
      expect(out, contains("'note': note,"));
    });

    test('a split query does not bring a left out variable back as null', () {
      final out = _client(schema: '''
type User { id: ID! }
type Query {
  user(filter: String, cursor: String @glIncludeNulls, id: ID!): User @glCache(ttl: 60)
}
''');
      expect(out, contains("if (glVariables__.containsKey('filter')) 'filter': glVariables__['filter'],"));
      expect(out, contains("'cursor': glVariables__['cursor'],"));
      expect(out, contains("'id': glVariables__['id'],"));
    });

    test('a split query does not bring back the variables of an absent field arguments object', () {
      final out = _client(schema: '''
type User { id: ID! posts(first: Int @glIncludeNulls): [String!]! }
type Query { user(id: ID!): User @glCache(ttl: 60) }
''');
      expect(out, contains("if (glVariables__.containsKey('postsFirst')) 'postsFirst': glVariables__['postsFirst'],"));
    });

    test('with persisted queries the same variables are sent', () {
      expect(_client(apq: true), contains("if (filter != null) 'filter': filter,"));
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
      directory = Directory.systemTemp.createTempSync('dart_include_nulls');
      final config = GeneratorConfig.fromJson({
        'outputDir': directory.path,
        'mongodbConfig': {
          'dart': {'packageName': 'db'}
        },
      });
      final parser = createGrammar(config)..parse(schema, validate: false);
      parser.parse(buildExtraGql(parser, config)!);
      final paths = await generateDatabaseClasses(parser, config, DateTime.now());
      files = {for (final path in paths) path.substring(directory.path.length + 1): File(path).readAsStringSync()};
    });

    tearDownAll(() => directory.deleteSync(recursive: true));

    test('an entity leaves a null out unless the field carries the directive', () {
      final user = files['types/user.dart']!;
      expect(user, contains("if (nickname != null) 'nickname': nickname,"));
      expect(user, allOf(contains("'bio': bio,"), isNot(contains("if (bio != null)"))));
      expect(user, allOf(contains("'.columns.a_': address?.toStore(),"), isNot(contains("if (address != null)"))));
      expect(user, contains("if (home != null) '.columns.h_': home?.toStore(),"));
    });

    test('an insert input does the same', () {
      final input = files['inputs/user_input.dart']!;
      expect(input, contains('if (nickname != null) {'));
      expect(input, isNot(contains('if (bio != null)')));
      expect(input, contains("document['bio'] = bio;"));
    });
  });
}
