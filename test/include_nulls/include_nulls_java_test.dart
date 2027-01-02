import 'dart:io';

import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/constants.dart';
import 'package:graphlink/src/generators/database_generator.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/client_serializers/java/java_client_constants.dart';
import 'package:graphlink/src/serializers/client_serializers/java/java_client_serializer.dart';
import 'package:graphlink/src/serializers/client_serializers/java/java_reactive_flavor.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:graphlink/src/serializers/java/java_serializer.dart';
import 'package:test/test.dart';

const _preamble = '''
$javaJsonEncoderDecorder
$javaClientAdapterNoParamSync
$javaGraphLinkWebSocketAdapter
''';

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

String _client({bool includeNulls = false, bool apq = false, JavaReactiveFlavor? flavor, String schema = _schema}) {
  final parser = GLParser(
      autoGenerateQueries: true, generateAllFieldsFragments: true, includeNulls: includeNulls, persistedQueries: apq)
    ..parse(_preamble + schema);
  final client = JavaClientSerializer(parser, JavaSerializer(parser, importPrefix: ''),
      flavor: flavor ?? JavaReactiveFlavor.blocking);
  return [client.getQueriesClass(), client.getMutationsClass()].map((c) => c?.toFileContent() ?? '').join('\n');
}

String _input(String name, {bool includeNulls = false, bool records = false}) {
  final parser = GLParser(includeNulls: includeNulls)..parse(_schema);
  return JavaSerializer(parser, importPrefix: '', inputsAsRecords: records).serializeInputDefinition(parser.inputs[name]!);
}

String _guard(String name) => 'if ($name != null) {';

Matcher _puts(String key) => contains('glMap__.put("$key",');

void main() {
  group('toJson', () {
    for (final records in [false, true]) {
      test('leaves a null out unless the field carries the directive${records ? ' (record)' : ''}', () {
        final out = _input('ProfileInput', records: records);
        expect(out, allOf(_puts('name'), isNot(contains(_guard('name')))));
        expect(out, contains(_guard('age')));
        expect(out, allOf(_puts('id'), isNot(contains(_guard('id')))));
      });
    }

    test('with includeNulls only the opted out field is left out', () {
      final out = _input('ProfileInput', includeNulls: true);
      expect(out, allOf(_puts('name'), isNot(contains(_guard('name')))));
      expect(out, contains(_guard('age')));
    });

    test('a oneOf input always leaves nulls out', () {
      final out = _input('Choice', includeNulls: true);
      expect(out, contains(_guard('a')));
      expect(out, contains(_guard('b')));
    });
  });

  group('a field with a default', () {
    const schema = '''
input Page { size: Int = 5 @glIncludeNulls tags: [String!] = ["a"] @glIncludeNulls plain: Int = 5 }
type Query { q(page: Page): String }
''';

    for (final records in [false, true]) {
      test('keeps a null it is given when it carries the directive${records ? ' (record)' : ''}', () {
        final parser = GLParser()..parse(schema);
        final java = JavaSerializer(parser, importPrefix: '', inputsAsRecords: records).serializeInputDefinition(parser.inputs['Page']!);
        expect(java, contains('private Integer size = 5;'));
        expect(java, contains('private List<String> tags = Arrays.asList("a");'));
        expect(java, contains('import java.util.Arrays;'));
        expect(java, isNot(contains('size != null ? size : 5')));
        expect(java, contains('private Integer plain;'));
      });
    }
  });

  test('a server input with a default decodes an absent key to it and keeps a null', () {
    final parser = GLParser(mode: CodeGenerationMode.server)..parse('''
input Page { size: Int = 5 @glIncludeNulls plain: Int = 5 }
type Query { q(page: Page): String }
''');
    final java = JavaSerializer(parser, importPrefix: '').serializeInputDefinition(parser.inputs['Page']!);
    expect(java, contains('json.containsKey("size") ?'));
    expect(java, contains('(Integer) 5'));
    expect(java, isNot(contains('json.containsKey("plain")')));
  });

  group('operation variables', () {
    String put(String name) => 'glVariables__.put("$name",';

    test('a null argument is left out unless it carries the directive', () {
      final out = _client();
      expect(out, contains(put('id')));
      expect(out, isNot(contains(_guard('id'))));
      expect(out, contains(_guard('filter')));
      expect(out, contains(put('cursor')));
      expect(out, isNot(contains(_guard('cursor'))));
      expect(out, contains(_guard('profile')));
      expect(out, contains('glVariables__.put("profile", profile.toJson());'));
      expect(out, contains(_guard('choice')));
    });

    test('with includeNulls every argument is written', () {
      final out = _client(includeNulls: true);
      expect(out, contains(put('filter')));
      expect(out, isNot(contains(_guard('filter'))));
      expect(out, isNot(contains(_guard('profile'))));
    });

    test('a multipart upload keeps the placeholder of a given file', () {
      final out = _client();
      expect(out, contains('glVariables__.put("file", null);'));
      expect(out, contains(_guard('label')));
      expect(out, isNot(contains(_guard('note'))));
    });

    for (final entry in {
      'Reactor': JavaReactiveFlavor.reactor,
      'RxJava 3': JavaReactiveFlavor.rxjava3,
      'Mutiny': JavaReactiveFlavor.mutiny,
    }.entries) {
      test('the reactive flavor ${entry.key} sends the same variables', () {
        final out = _client(flavor: entry.value);
        expect(out, contains(_guard('filter')));
        expect(out, isNot(contains(_guard('cursor'))));
      });
    }

    test('a split query does not bring a left out variable back as null', () {
      final out = _client(schema: '''
type User { id: ID! }
type Query {
  user(filter: String, cursor: String @glIncludeNulls, id: ID!): User @glCache(ttl: 60)
}
''');
      expect(out, contains('if (glVariables__.containsKey("filter")) {'));
      expect(out, contains('pqVars.put("cursor", glVariables__.get("cursor"));'));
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
      expect(_client(apq: true), contains(_guard('filter')));
    });

    test('the Gson codec writes the nulls it is given', () {
      expect(gsonCodecClass, contains('new GsonBuilder().serializeNulls().create()'));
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
      directory = Directory.systemTemp.createTempSync('java_include_nulls');
      final config = GeneratorConfig.fromJson({
        'outputDir': directory.path,
        'mongodbConfig': {
          'java': {'packageName': 'db'}
        },
      });
      final parser = createGrammar(config)..parse(schema, validate: false);
      parser.parse(buildExtraGql(parser, config)!);
      final paths = await generateDatabaseClasses(parser, config, DateTime.now());
      files = {for (final path in paths) path.split('/').last: File(path).readAsStringSync()};
    });

    tearDownAll(() => directory.deleteSync(recursive: true));

    test('an entity leaves a null out unless the field carries the directive', () {
      final user = files['User.java']!;
      expect(user, contains(_guard('nickname')));
      expect(user, isNot(contains(_guard('bio'))));
      expect(user, isNot(contains(_guard('address'))));
      expect(user, contains(_guard('home')));
    });

    test('an insert input does the same', () {
      final input = files['UserInput.java']!;
      expect(input, contains('if (this.nickname != null) {'));
      expect(input, isNot(contains('if (this.bio != null)')));
      expect(input, contains('document.put("bio", this.bio);'));
    });
  });
}
