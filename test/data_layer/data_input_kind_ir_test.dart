import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';
import 'package:test/test.dart';

const schema = '''
type Point @glGeo(type: POINT) { coordinates: [Float!]! }
type Part { code: String!  qty: Int! }
type Line { sku: String!  qty: Int!  parts: [Part!] }
type Order @glEntity(name: "orders") {
  id: ID! @glId
  state: String!
  home: Point
  lines: [Line!]!
}
input PartInput { code: String!  qty: Int! }
input LineInput { sku: String!  qty: Int!  parts: [PartInput!] }
input NewOrder { state: String! }
input OrderFilter @glFilter(entity: "Order") { id: ID  state: String  home: Point }
input LineFilter @glFilter(entity: "Line") { sku: String }
input LinePatch @glPatch(entity: "Line") { qty: Int }
input OrderPatch @glPatch(entity: "Order") { state: String  lines: [LineInput!] }
type Query { a: String }
extend type Mutation @glData(entity: "Order") {
  updateOrders(filter: OrderFilter!, patch: OrderPatch!): GLUpdateResult!
}
''';

void main() {
  late GLParser parser;
  setUpAll(() {
    final config = GeneratorConfig.fromJson({
      'mongodbConfig': {
        'java': {'packageName': 'com.example.db'}
      },
    });
    parser = createGrammar(config);
    parser.parse(schema, validate: false);
    parser.parse(buildExtraGql(parser, config)!);
  });

  GLDataInputKind? kindOf(String name) => parser.dataInputKindOf(parser.inputs[name]!);

  test('a declared filter and a declared patch', () {
    expect(kindOf('OrderFilter'), GLDataInputKind.filter);
    expect(kindOf('OrderPatch'), GLDataInputKind.patch);
  });

  test('generated comparison and update types', () {
    expect(kindOf('GLStringFilter'), GLDataInputKind.comparison);
    expect(kindOf('GLStringRequiredUpdate'), GLDataInputKind.update);
  });

  test('geo comparison types and their companions', () {
    expect(parser.inputs.entries.where((e) => parser.dataInputKindOf(e.value) == GLDataInputKind.geoComparison), isNotEmpty);
    expect(parser.inputs.entries.where((e) => parser.dataInputKindOf(e.value) == GLDataInputKind.geoCompanion), isNotEmpty);
  });

  test('element edit types', () {
    expect(kindOf('GLLineEdit'), GLDataInputKind.edit);
  });

  test('any other input has no kind', () {
    expect(kindOf('NewOrder'), isNull);
  });
}
