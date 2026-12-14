import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_maps_to_extension.dart';
import 'package:test/test.dart';

const schema = r'''
type User @glEntity { id: ID! @glId name: String }
input UserInput @glMapsTo(type: "User") { name: String }
extend type Mutation @glData(entity: "User") { createUser(user: UserInput!): ID! }
''';

void main() {
  test('a database run generates the @glMapsTo mappings like a server does', () {
    final config = GeneratorConfig.fromJson({
      'mongodbConfig': {
        'java': {'packageName': 'com.example.db'}
      },
    });
    final parser = createGrammar(config);
    parser.parse(schema, validate: false);
    parser.parse(buildExtraGql(parser, config)!);

    final mappings = parser.resolveMappings(parser.inputs['UserInput']!, parser.mode);
    expect(mappings.map((m) => m.target.token), ['User']);
  });
}
