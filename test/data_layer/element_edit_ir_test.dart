import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';
import 'package:test/test.dart';

const entities = '''
type Part { code: String!  qty: Int! }
type Line { sku: String!  qty: Int!  parts: [Part!] }
type Order @glEntity(name: "orders") {
  id: ID! @glId
  state: String!
  lines: [Line!]!
  returns: [Line!]
}
input PartInput { code: String!  qty: Int! }
input LineInput { sku: String!  qty: Int!  parts: [PartInput!] }
input OrderFilter @glFilter(entity: "Order") { id: ID }
''';

const partRoles = '''
input PartFilter @glFilter(entity: "Part") { code: String }
input PartPatch @glPatch(entity: "Part") { qty: Int }
''';

const lineFilter = 'input LineFilter @glFilter(entity: "Line") { sku: String  qty: Int }\n';
const linePatch = 'input LinePatch @glPatch(entity: "Line") { qty: Int  parts: [PartInput!] }\n';

const orderPatch = '''
input OrderPatch @glPatch(entity: "Order") { state: String  lines: [LineInput!]  returns: [LineInput!] }
''';

const operations = '''
type Query { a: String }
extend type Mutation @glData(entity: "Order") {
  updateOrders(filter: OrderFilter!, patch: OrderPatch!): GLUpdateResult!
  updateOrder(filter: OrderFilter!, patch: OrderPatch!): Order
  renameOrders(filter: OrderFilter!, patch: StatePatch!): GLUpdateResult!
}
input StatePatch @glPatch(entity: "Order") { state: String }
''';

const full = '$entities$partRoles$lineFilter$linePatch$orderPatch$operations';

GLParser parse(String schema) {
  final config = GeneratorConfig.fromJson({
    'mongodbConfig': {
      'java': {'packageName': 'com.example.db'}
    },
  });
  final parser = createGrammar(config);
  parser.parse(schema, validate: false);
  parser.parse(buildExtraGql(parser, config)!);
  return parser;
}

String sdl(GLType type) {
  final inner = type is GLListType ? '[${sdl(type.type)}]' : type.token;
  return type.nullable ? inner : '$inner!';
}

Map<String, String> membersOf(GLInputDefinition input) => {for (final f in input.fields) f.name.token: sdl(f.type)};

Matcher rejects(String message) =>
    throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains(message)));

void main() {
  late GLParser parser;
  setUpAll(() => parser = parse(full));

  GLInputDefinition input(String name) => parser.inputs[name]!;

  Map<String, Object> command(String operation) =>
      parser.commandOf(parser.generatedDataOperations.firstWhere((p) => p.query.tokenInfo.token == operation));

  group('the list update type', () {
    test('has update and updateAll', () {
      final members = membersOf(input('GLLineInputListRequiredUpdate'));
      expect(members['update'], 'GLLineEdit');
      expect(members['updateAll'], 'LinePatch');
    });

    test('is optional exactly when the list is', () {
      expect(parser.optionalListUpdates, contains(input('GLLineInputListUpdate')));
      expect(parser.optionalListUpdates, isNot(contains(input('GLLineInputListRequiredUpdate'))));
    });

    test('keeps its own operators', () {
      final update = input('GLLineInputListRequiredUpdate');
      expect(parser.patchOperatorOf(update.getFieldByName('update')!), GLPatchOperator.update);
      expect(parser.patchOperatorOf(update.getFieldByName('updateAll')!), GLPatchOperator.updateAll);
    });

    for (final entry in {
      'no filter': '$entities$partRoles$linePatch$orderPatch',
      'no patch': '$entities$partRoles$lineFilter$orderPatch',
      'two filters':
          '$entities$partRoles$lineFilter$linePatch$orderPatch input Other @glFilter(entity: "Line") { sku: String }',
      'two patches':
          '$entities$partRoles$lineFilter$linePatch$orderPatch input Other @glPatch(entity: "Line") { qty: Int }',
    }.entries) {
      test('has neither with ${entry.key}', () {
        final parsed = parse('${entry.value} type Query { a: String }');
        final members = membersOf(parsed.inputs['GLLineInputListRequiredUpdate']!);
        expect(members.keys, isNot(contains('update')));
        expect(members.keys, isNot(contains('updateAll')));
        expect(parsed.inputs.containsKey('GLLineEdit'), isFalse);
      });
    }

    test('each list of the same element type has its own member', () {
      final members = membersOf(input('OrderPatch'));
      expect(members['linesUpdate'], 'GLLineInputListRequiredUpdate');
      expect(members['returnsUpdate'], 'GLLineInputListUpdate');
    });

    test('a list inside the element gets its own update', () {
      expect(membersOf(input('LinePatch'))['partsUpdate'], 'GLPartInputListUpdate');
      expect(membersOf(input('GLPartInputListUpdate'))['update'], 'GLPartEdit');
    });
  });

  group('the edit holder', () {
    test('takes the filter and the patch of the element type', () {
      expect(membersOf(input('GLLineEdit')), {'filter': 'LineFilter!', 'patch': 'LinePatch!'});
      expect(parser.generatedEditTypes, contains(input('GLLineEdit')));
      expect(parser.generatedUpdateTypes.keys, contains(input('GLLineEdit')));
    });

    test('is shared by the lists of one type', () {
      expect(membersOf(input('GLLineInputListUpdate'))['update'], 'GLLineEdit');
      expect(parser.inputs.keys.where((name) => name == 'GLLineEdit'), hasLength(1));
    });

    test('cannot take a declared name', () {
      expect(
          () => parse('$full input GLLineEdit { sku: String }'), rejects("'GLLineEdit' is the name of a generated type"));
    });
  });

  group('the command', () {
    test('of an update that can edit elements has an array filter slot', () {
      expect(command('updateOrders')['arrayFilters'], {r'$gl': 'arrayFilters'});
      expect(command('updateOrder')['arrayFilters'], {r'$gl': 'arrayFilters'});
    });

    test('of an update that cannot has none', () {
      expect(command('renameOrders').containsKey('arrayFilters'), isFalse);
    });

    test('has the slot when only a nested merge leads to a list', () {
      final parsed = parse('''
$entities$partRoles
type Box @glEntity { id: ID! @glId  content: Content! }
type Content { parts: [Part!]! }
input ContentPatch @glPatch(entity: "Content") { parts: [PartInput!] }
input BoxPatch @glPatch(entity: "Box") { content: ContentPatch }
input BoxFilter @glFilter(entity: "Box") { id: ID }
type Query { a: String }
extend type Mutation @glData(entity: "Box") { updateBoxes(filter: BoxFilter!, patch: BoxPatch!): GLUpdateResult! }
''');
      final projection = parsed.generatedDataOperations.single;
      expect(parsed.commandOf(projection)['arrayFilters'], {r'$gl': 'arrayFilters'});
    });
  });

  test('a patch of an element type that holds itself is accepted', () {
    final parsed = parse('''
type Node @glEntity { id: ID! @glId  children: [Child!]! }
type Child { name: String!  children: [Child!] }
input ChildInput { name: String!  children: [ChildInput!] }
input ChildFilter @glFilter(entity: "Child") { name: String }
input ChildPatch @glPatch(entity: "Child") { name: String  children: [ChildInput!] }
input NodePatch @glPatch(entity: "Node") { children: [ChildInput!] }
type Query { a: String }
''');
    expect(parsed.hasElementEdits(parsed.inputs['NodePatch']!), isTrue);
  });
}
