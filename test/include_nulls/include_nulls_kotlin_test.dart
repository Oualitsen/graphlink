import 'dart:io';

import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/constants.dart';
import 'package:graphlink/src/generators/database_generator.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/client_serializers/kotlin/kotlin_client_serializer.dart';
import 'package:graphlink/src/serializers/kotlin/kotlin_serializer.dart';
import 'package:test/test.dart';

const _schema = '''
scalar Upload $glUpload

input ProfileInput @glIncludeNulls {
  name: String
  age: Int @glIncludeNulls(if: false)
  id: ID!
}
input Choice @oneOf { a: String b: Int }
input Plain @glIncludeNulls { name: String }

type User { id: ID! name: String posts(first: Int): [String!]! }

type Query {
  user(id: ID!, filter: String, cursor: String @glIncludeNulls, profile: ProfileInput, choice: Choice): User
}
type Mutation { upload(file: Upload!, label: String, note: String @glIncludeNulls): User }
''';

String _client({bool includeNulls = false, bool apq = false, String schema = _schema}) {
  final parser = GLParser(
      autoGenerateQueries: true, generateAllFieldsFragments: true, includeNulls: includeNulls, persistedQueries: apq)
    ..parse('$kotlinJsonEncoderDecoder\n$kotlinClientAdapterGql\n$schema');
  final serializer = KotlinSerializer(parser, importPrefix: 'com.example');
  final client = KotlinClientSerializer(parser, serializer);
  return [client.getQueriesClass(), client.getMutationsClass()]
      .where((c) => c != null)
      .map((c) => c!)
      .map((c) => c.toFileContent())
      .join('\n');
}

String _input(String name, {bool includeNulls = false}) {
  final parser = GLParser(includeNulls: includeNulls)..parse(_schema);
  return KotlinSerializer(parser, importPrefix: '').serializeInputDefinition(parser.inputs[name]!);
}

void main() {
  group('toJson', () {
    test('leaves a null out unless the field carries the directive', () {
      final out = _input('ProfileInput');
      expect(out, contains('glJson__["name"] = this.name\n'));
      expect(out, contains('this.age?.let { glJson__["age"] = it }'));
      expect(out, contains('glJson__["id"] = this.id\n'));
    });

    test('with includeNulls only the opted out field is left out', () {
      final out = _input('ProfileInput', includeNulls: true);
      expect(out, contains('glJson__["name"] = this.name\n'));
      expect(out, contains('this.age?.let { glJson__["age"] = it }'));
    });

    test('a class that leaves nothing out keeps a single mapOf', () {
      final out = _input('Plain');
      expect(out, contains('fun toJson(): Map<String, Any?> = mapOf('));
      expect(out, isNot(contains('?.let { glJson__')));
    });

    test('a oneOf input always leaves nulls out', () {
      final out = _input('Choice', includeNulls: true);
      expect(out, contains('this.a?.let { glJson__["a"] = it }'));
      expect(out, contains('this.b?.let { glJson__["b"] = it }'));
      expect(out, isNot(contains('filterValues')));
    });
  });

  group('operation variables', () {
    test('a null argument is left out unless it carries the directive', () {
      final out = _client();
      expect(out, contains('mutableMapOf<String, Any?>("id" to id, "cursor" to cursor)'));
      expect(out, contains('filter?.let { glVariables__["filter"] = it }'));
      expect(out, contains('profile?.let { glVariables__["profile"] = it.toJson() }'));
      expect(out, contains('choice?.let { glVariables__["choice"] = it.toJson() }'));
    });

    test('with includeNulls every argument is written', () {
      final out = _client(includeNulls: true);
      expect(out, contains('"filter" to filter'));
      expect(out, isNot(contains('filter?.let')));
      expect(out, contains('"profile" to profile?.toJson()'));
    });

    test('a multipart upload keeps the placeholder of a given file', () {
      final out = _client();
      expect(out, contains('mutableMapOf<String, Any?>("file" to null, "note" to note)'));
      expect(out, contains('label?.let { glVariables__["label"] = it }'));
    });

    test('a split query does not bring a left out variable back as null', () {
      final out = _client(schema: '''
type User { id: ID! }
type Query {
  user(filter: String, cursor: String @glIncludeNulls, id: ID!): User @glCache(ttl: 60)
}
''');
      expect(out, contains('if (glVariables__.containsKey("filter")) {'));
      expect(out, isNot(contains('containsKey("cursor")')));
      expect(out, isNot(contains('containsKey("id")')));
    });

    test('a split query does not bring back the variables of an absent field arguments object', () {
      final out = _client(schema: '''
type User { id: ID! posts(first: Int @glIncludeNulls): [String!]! }
type Query { user(id: ID!): User @glCache(ttl: 60) }
''');
      expect(out, contains('if (glVariables__.containsKey("postsFirst")) {'));
    });

    test('with persisted queries the same variables are sent', () {
      expect(_client(apq: true), contains('filter?.let { glVariables__["filter"] = it }'));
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
      directory = Directory.systemTemp.createTempSync('kotlin_include_nulls');
      final config = GeneratorConfig.fromJson({
        'outputDir': directory.path,
        'mongodbConfig': {
          'kotlin': {'packageName': 'com.example.db'}
        },
      });
      final parser = createGrammar(config)..parse(schema, validate: false);
      parser.parse(buildExtraGql(parser, config)!);
      final paths = await generateDatabaseClasses(parser, config, DateTime.now());
      files = {for (final path in paths) path.substring(directory.path.length + 1): File(path).readAsStringSync()};
    });

    tearDownAll(() => directory.deleteSync(recursive: true));

    test('an entity leaves a null out unless the field carries the directive', () {
      final user = files['types/User.kt']!;
      expect(user, contains('this.nickname?.let { glDocument__["nickname"] = it }'));
      expect(user, contains('glDocument__["bio"] = this.bio\n'));
      expect(user, contains('glDocument__[".columns.a_"] = this.address?.toStore()\n'));
      expect(user, contains('this.home?.let { glDocument__[".columns.h_"] = it.toStore() }'));
      expect(user, contains('return GLStore.flat(glDocument__)'));
    });

    test('an insert input does the same', () {
      final input = files['inputs/UserInput.kt']!;
      expect(input, contains('if (this.nickname != null) {'));
      expect(input, isNot(contains('if (this.bio != null)')));
      expect(input, contains('document["bio"] = this.bio'));
    });
  });
}
