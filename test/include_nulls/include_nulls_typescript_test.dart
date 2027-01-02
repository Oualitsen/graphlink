import 'dart:io';

import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/generators/database_generator.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/client_serializers/typescript/typescript_client_serializer.dart';
import 'package:graphlink/src/serializers/typescript/typescript_serializer.dart';
import 'package:test/test.dart';

const _schema = '''
scalar Upload $glUpload

input ProfileInput @glIncludeNulls {
  name: String
  tags: [String]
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
  return TypeScriptClientSerializer(parser, TypeScriptSerializer(parser, importPrefix: '')).generateClient().toFileContent();
}

String _input(String name, {bool includeNulls = false}) {
  final parser = GLParser(includeNulls: includeNulls)..parse(_schema);
  return TypeScriptSerializer(parser, importPrefix: '').serializeInputDefinition(parser.inputs[name]!);
}

void main() {
  group('toJson', () {
    test('leaves a null out unless the field carries the directive', () {
      final out = _input('ProfileInput');
      expect(out, contains('"name": obj.name ?? null,'));
      expect(out, contains('"tags": (obj.tags != null ? obj.tags.map((e0) => e0) : obj.tags) ?? null,'));
      expect(out, contains('...(obj.age != null ? { "age": obj.age } : {}),'));
      expect(out, contains('"id": obj.id,'));
    });

    test('with includeNulls only the opted out field is left out', () {
      final out = _input('ProfileInput', includeNulls: true);
      expect(out, contains('"name": obj.name ?? null,'));
      expect(out, contains('...(obj.age != null ? { "age": obj.age } : {}),'));
    });

    test('a oneOf input always leaves nulls out', () {
      final out = _input('Choice', includeNulls: true);
      expect(out, contains('...(obj.a != null ? { "a": obj.a } : {}),'));
      expect(out, contains('...(obj.b != null ? { "b": obj.b } : {}),'));
    });
  });

  test('a field with a default is left out only while undefined', () {
    final parser = GLParser()..parse('''
input Page { size: Int = 5 @glIncludeNulls plain: Int = 5 }
type Query { q(page: Page): String }
''');
    final page = TypeScriptSerializer(parser, importPrefix: '').serializeInputDefinition(parser.inputs['Page']!);
    expect(page, contains('obj.size !== undefined'));
    expect(page, contains('obj.plain != null'));
  });

  group('operation variables', () {
    test('a null argument is left out unless it carries the directive', () {
      final out = _client();
      expect(out, contains("'id': args.id,"));
      expect(out, contains("...(args.filter != null ? { 'filter': args.filter } : {}),"));
      expect(out, contains("'cursor': args.cursor ?? null,"));
      expect(out, contains("...(args.profile != null ? { 'profile': ProfileInput.toJson(args.profile) } : {}),"));
      expect(out, contains("...(args.choice != null ? { 'choice': Choice.toJson(args.choice) } : {}),"));
    });

    test('with includeNulls every argument is written', () {
      final out = _client(includeNulls: true);
      expect(out, contains("'filter': args.filter ?? null,"));
      expect(out, contains("'profile': (args.profile != null ? ProfileInput.toJson(args.profile) : args.profile) ?? null,"));
    });

    test('a multipart upload keeps the placeholder of a given file', () {
      final out = _client();
      expect(out, contains("'file': null,"));
      expect(out, contains("...(args.label != null ? { 'label': args.label } : {}),"));
      expect(out, contains("'note': args.note ?? null,"));
    });

    test('a split query does not bring a left out variable back', () {
      final out = _client(schema: '''
type User { id: ID! }
type Query {
  user(filter: String, cursor: String @glIncludeNulls, id: ID!): User @glCache(ttl: 60)
}
''');
      expect(out, contains("...('filter' in gl_variables__ ? { 'filter': gl_variables__['filter'] } : {}),"));
      expect(out, contains("'cursor': gl_variables__['cursor'],"));
      expect(out, contains("'id': gl_variables__['id'],"));
    });

    test('field arguments go through the toJson of their input', () {
      final out = _client(schema: '''
type User { id: ID! posts(first: Int @glIncludeNulls): [String!]! }
type Query { user(id: ID!): User @glCache(ttl: 60) }
''');
      expect(out, contains('...(args.fieldArgs != null ? UserFieldArgs.toJson(args.fieldArgs) : {}),'));
      expect(out, contains("...('postsFirst' in gl_variables__ ? { 'postsFirst': gl_variables__['postsFirst'] } : {}),"));
    });

    test('with persisted queries the same variables are sent', () {
      expect(_client(apq: true), contains("...(args.filter != null ? { 'filter': args.filter } : {}),"));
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
      directory = Directory.systemTemp.createTempSync('typescript_include_nulls');
      final config = GeneratorConfig.fromJson({
        'outputDir': directory.path,
        'mongodbConfig': {'typescript': <String, dynamic>{}},
      });
      final parser = createGrammar(config)..parse(schema, validate: false);
      parser.parse(buildExtraGql(parser, config)!);
      final paths = await generateDatabaseClasses(parser, config, DateTime.now());
      files = {for (final path in paths) path.substring(directory.path.length + 1): File(path).readAsStringSync()};
    });

    tearDownAll(() => directory.deleteSync(recursive: true));

    test('an entity leaves a null out unless the field carries the directive', () {
      final user = files['types/user.ts']!;
      expect(user, contains('...(obj.nickname != null ? { "nickname": obj.nickname } : {}),'));
      expect(user, contains('"bio": obj.bio ?? null,'));
      expect(user, contains('".columns.a_": (obj.address != null ? Address.toStore(obj.address) : obj.address) ?? null,'));
      expect(user, contains('...(obj.home != null ? { ".columns.h_": Address.toStore(obj.home) } : {}),'));
    });

    test('an insert input does the same', () {
      final input = files['inputs/user-input.ts']!;
      expect(input, contains('if (obj.nickname != null) {'));
      expect(input, isNot(contains('if (obj.bio != null)')));
      expect(input, contains('document["bio"] = obj.bio ?? null;'));
    });
  });
}
