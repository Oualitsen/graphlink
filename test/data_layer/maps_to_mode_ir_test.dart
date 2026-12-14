import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_maps_to_extension.dart';
import 'package:test/test.dart';

const schema = r'''
type Council { name: String! titleId: String @glSkipOnClient }
type CouncilDoc @glEntity @glMapsTo(type: "Council") { id: ID! @glId name: String! titleId: String }
type Query { council: Council }
''';

void main() {
  final config = GeneratorConfig.fromJson({
    'mongodbConfig': {
      'java': {'packageName': 'com.example.db'}
    },
  });
  final parser = createGrammar(config);
  parser.parse(schema, validate: false);
  parser.parse(buildExtraGql(parser, config)!);

  test('a database run generates the @glMapsTo mappings', () {
    final mappings = parser.resolveMappings(parser.types['CouncilDoc']!, parser.mode);
    expect(mappings.map((m) => m.target.token), ['Council']);
  });

  test('a field skipped on the client is mapped in a database run', () {
    final plan = parser.resolveMappings(parser.types['CouncilDoc']!, parser.mode).single.plan;
    final mapped = [...plan.autoMapped, ...plan.defaultParams, ...plan.requiredParams].map((m) => m.targetField.name.token);
    expect(mapped, contains('titleId'));
  });
}
