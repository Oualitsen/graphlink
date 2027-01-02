import 'dart:io';

import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/generators/database_generator.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_queries.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/client_serializers/swift/swift_client_serializer.dart';
import 'package:graphlink/src/serializers/swift/swift_serializer.dart';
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
  final client = SwiftClientSerializer(parser, SwiftSerializer(parser, importPrefix: 'Api'));
  return _trimmed([for (final type in GLQueryType.values) client.getClassForType(type)?.toFileContent() ?? ''].join('\n'));
}

String _trimmed(String source) => source.split('\n').map((l) => l.trim()).join('\n');

String _input(String name, {bool includeNulls = false}) {
  final parser = GLParser(includeNulls: includeNulls)..parse(_schema);
  return _trimmed(SwiftSerializer(parser, importPrefix: 'Api').serializeInputDefinition(parser.inputs[name]!));
}

String _leftOut(String target, String key, String name, String value) => 'if let $name = $name {\n$target["$key"] = $value\n}';

String _variable(String name, [String? value]) => _leftOut('__gl_variables__', name, name, value ?? name);

String _member(String name) => _leftOut('__gl_json__', name, name, name);

void main() {
  group('toJson', () {
    test('leaves a null out unless the field carries the directive', () {
      final out = _input('ProfileInput');
      expect(out, contains('"name": name,'));
      expect(out, isNot(contains('if let name')));
      expect(out, contains(_member('age')));
      expect(out, contains('"id": id,'));
      expect(out, isNot(contains('if let id')));
    });

    test('with includeNulls only the opted out field is left out', () {
      final out = _input('ProfileInput', includeNulls: true);
      expect(out, contains('"name": name,'));
      expect(out, isNot(contains('if let name')));
      expect(out, contains(_member('age')));
    });

    test('a oneOf input always leaves nulls out', () {
      final out = _input('Choice', includeNulls: true);
      expect(out, contains('var __gl_json__: [String: Any?] = [:]'));
      expect(out, contains(_member('a')));
      expect(out, contains(_member('b')));
      expect(out, isNot(contains('.filter')));
    });

    test('a type that leaves nothing out keeps the plain literal', () {
      final parser = GLParser()..parse('input Strict @glIncludeNulls { a: String b: Int! }');
      final out = SwiftSerializer(parser, importPrefix: 'Api').serializeInputDefinition(parser.inputs['Strict']!);
      expect(out, isNot(contains('__gl_json__')));
    });
  });

  group('operation variables', () {
    test('a null argument is left out unless it carries the directive', () {
      final out = _client();
      expect(out, contains('"id": id'));
      expect(out, contains(_variable('filter')));
      expect(out, contains('"cursor": cursor'));
      expect(out, isNot(contains('if let cursor')));
      expect(out, contains(_variable('profile', 'profile.toJson()')));
      expect(out, contains(_variable('choice', 'choice.toJson()')));
    });

    test('with includeNulls every argument is written', () {
      final out = _client(includeNulls: true);
      expect(out, contains('"filter": filter'));
      expect(out, isNot(contains('if let filter')));
      expect(out, contains('"profile": profile?.toJson()'));
    });

    test('a multipart upload keeps the placeholder of a given file', () {
      final out = _client();
      expect(out, contains('"file": nil'));
      expect(out, contains(_variable('label')));
      expect(out, contains('"note": note'));
    });

    test('a split query does not bring a left out variable back as null', () {
      final out = _client(schema: '''
type User { id: ID! }
type Query {
  user(filter: String, cursor: String @glIncludeNulls, id: ID!): User @glCache(ttl: 60)
}
''');
      expect(out, contains(_variable('filter')));
      // Both sides are `Any??`: an absent key stays absent, a null one stays.
      expect(out, contains('__gl_pqVars__["filter"] = __gl_variables__["filter"]'));
    });

    test('a split query does not bring back the variables of an absent field arguments object', () {
      final out = _client(schema: '''
type User { id: ID! posts(first: Int @glIncludeNulls): [String!]! }
type Query { user(id: ID!): User @glCache(ttl: 60) }
''');
      expect(out, contains(r'__gl_variables__.merge((fieldArgs?.toJson() ?? [:]))'));
      expect(out, contains('__gl_pqVars__["postsFirst"] = __gl_variables__["postsFirst"]'));
    });

    test('with persisted queries the same variables are sent', () {
      expect(_client(apq: true), contains(_variable('filter')));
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
      directory = Directory.systemTemp.createTempSync('swift_include_nulls');
      final config = GeneratorConfig.fromJson({
        'outputDir': directory.path,
        'mongodbConfig': {
          'swift': {'moduleName': 'Db'}
        },
      });
      final parser = createGrammar(config)..parse(schema, validate: false);
      parser.parse(buildExtraGql(parser, config)!);
      final paths = await generateDatabaseClasses(parser, config, DateTime.now());
      files = {for (final path in paths) path.substring(directory.path.length + 1): _trimmed(File(path).readAsStringSync())};
    });

    tearDownAll(() => directory.deleteSync(recursive: true));

    String file(String name) => files.entries.singleWhere((e) => e.key.endsWith('/$name.swift')).value;

    test('an entity leaves a null out unless the field carries the directive', () {
      final user = file('User');
      expect(user, contains(_leftOut('__gl_json__', 'nickname', 'nickname', 'nickname')));
      expect(user, contains('"bio": bio,'));
      expect(user, isNot(contains('if let bio')));
      expect(user, contains('".columns.a_": try address?.toStore(),'));
      expect(user, isNot(contains('if let address')));
      expect(user, contains(_leftOut('__gl_json__', '.columns.h_', 'home', 'try home.toStore()')));
      expect(user, contains('return GLStore.flat(__gl_json__)'));
    });
  });
}
