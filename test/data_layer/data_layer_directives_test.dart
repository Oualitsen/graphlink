import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/internal_directive_declarations.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:test/test.dart';

const schema = '''
type User @glEntity(name: "users") {
  id: ID! @glId
  name: String @glField(name: "user_name")
}
input UserFilter @glFilter(entity: "User") { name: String }
input UserPatch @glPatch(entity: "User") { name: String }
type Query { findUsers(filter: UserFilter): [User!]! @glData(entity: "User") }
type Mutation { deleteUsers(filter: UserFilter!): Boolean @glData(entity: "User") @glAllowEmptyFilter }
''';

const resultSchema = 'type Query { a: String }';

GeneratorConfig config({bool mongodb = true}) => GeneratorConfig.fromJson({
      'mode': 'client',
      'clientConfig': {
        'java': {'packageName': 'com.example.api'}
      },
      if (mongodb)
        'mongodbConfig': {
          'java': {'packageName': 'com.example.db'}
        },
    });

final databaseOnly = GeneratorConfig.fromJson({
  'mongodbConfig': {
    'java': {'packageName': 'com.example.db'}
  },
});

GLParser parseWithExtra(String source) {
  final c = databaseOnly;
  final parser = createGrammar(c);
  final extra = buildExtraGql(parser, c)!;
  parser.parse(source, validate: false);
  parser.parse(extra);
  return parser;
}

void main() {
  test('the data layer directives are built in', () {
    expect(() => GLParser().parse(schema), returnsNormally);
  });

  test('the data layer directives are declared for IDEs', () {
    final sdl = directiveDeclarationsForIde();
    for (final name in ['@glEntity', '@glId', '@glField', '@glFilter', '@glPatch', '@glAllowEmptyFilter', '@glData']) {
      expect(sdl, contains('directive $name'));
    }
  });

  test('mongodbConfig reads the Java package', () {
    expect((config().mongodbConfig!.language as JavaClientConfig).packageName, 'com.example.db');
    expect(config(mongodb: false).mongodbConfig, isNull);
  });

  test('the reference adapter is generated unless turned off', () {
    final java = {'packageName': 'com.example.db'};
    expect(MongodbConfig.fromJson({'java': java}).generateAdapters, isTrue);
    expect(MongodbConfig.fromJson({'java': java, 'generateAdapters': false}).generateAdapters, isFalse);
    expect(() => MongodbConfig.fromJson({'generateAdapters': false}), throwsArgumentError);
  });

  test('mongodbConfig needs a supported language', () {
    expect(() => MongodbConfig.fromJson({}), throwsArgumentError);
  });

  test('mongodbConfig adds the result types', () {
    final parser = parseWithExtra(resultSchema);
    expect(parser.types.keys, containsAll(['GLUpdateResult', 'GLUpsertResult', 'GLDeleteResult']));
    expect(parser.types['GLUpsertResult']!.fields.map((f) => f.name.token), ['matched', 'modified', 'upsertedId']);
  });

  test('the result types accept a user-declared Long scalar', () {
    expect(() => parseWithExtra('scalar Long\n$resultSchema'), returnsNormally);
  });

  test('without mongodbConfig there are no result types', () {
    final c = config(mongodb: false);
    expect(buildExtraGql(createGrammar(c), c), isNot(contains('GLUpdateResult')));
  });
}
