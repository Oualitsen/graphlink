import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/gl_input_definition.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';
import 'package:test/test.dart';

const entities = '''
scalar DateTime
scalar Money
scalar Tag
enum Status { ON OFF }
type User @glEntity {
  id: ID!  @glId
  name: String  @glField(name: "full_name")
  nick: String!
  age: Int
  visits: Int!
  active: Boolean
  status: Status
  created: DateTime
  balance: Money
  tag: Tag
  scores: [Int!]
  labels: [String]!
  address: Address
  previous: [Address!]!
  matrix: [[Int!]!]
}
type Address { city: String  zip: String! }
type Query { a: String }
''';

const patches = '''
input UserPatch @glPatch(entity: "User") {
  name: String
  nick: String
  age: Int
  visits: Int
  active: Boolean
  status: Status
  created: DateTime
  balance: Money
  tag: Tag
  scores: [Int!]
  labels: [String]
  address: AddressPatch
  matrix: [[Int!]!]
}
input AddressPatch @glPatch(entity: "Address") { city: String  zip: String! }
''';

GLParser parse(String schema, {bool database = true}) {
  final config = GeneratorConfig.fromJson({
    'typeMappings': {
      'DateTime': 'String',
      'Money': {'type': 'String', 'db': {'store': 'decimal', 'ordered': true}},
      'Tag': 'String',
    },
    'mongodbConfig': {
      'java': {'packageName': 'com.example.db'}
    },
  });
  final parser = createGrammar(config);
  if (!database) parser.storeSerialization = false;
  parser.parse(schema);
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
  setUpAll(() => parser = parse('$entities$patches'));

  Map<String, String> update(String name) => membersOf(parser.inputs[name]!);

  GLPatchMember member(String input, String name) =>
      parser.patchMemberOf(parser.inputs[input]!.getFieldByName(name)!)!;

  group('patch members', () {
    test('each declared field gets a set shortcut and an update member', () {
      expect(membersOf(parser.inputs['UserPatch']!), {
        'name': 'String', 'nameUpdate': 'GLStringUpdate',
        'nick': 'String', 'nickUpdate': 'GLStringRequiredUpdate',
        'age': 'Int', 'ageUpdate': 'GLIntUpdate',
        'visits': 'Int', 'visitsUpdate': 'GLIntRequiredUpdate',
        'active': 'Boolean', 'activeUpdate': 'GLBooleanUpdate',
        'status': 'Status', 'statusUpdate': 'GLStatusUpdate',
        'created': 'DateTime', 'createdUpdate': 'GLDateTimeUpdate',
        'balance': 'Money', 'balanceUpdate': 'GLMoneyUpdate',
        'tag': 'Tag', 'tagUpdate': 'GLTagUpdate',
        'scores': '[Int!]', 'scoresUpdate': 'GLIntListUpdate',
        'labels': '[String]', 'labelsUpdate': 'GLStringListRequiredUpdate',
        'address': 'AddressPatch',
        'matrix': '[[Int!]!]',
      });
    });

    test('a non-null declared field is a required shortcut only', () {
      expect(membersOf(parser.inputs['AddressPatch']!), {'city': 'String', 'cityUpdate': 'GLStringUpdate', 'zip': 'String!'});
    });

    test('have a kind and the stored name', () {
      expect(member('UserPatch', 'name').kind, GLPatchMemberKind.set);
      expect(member('UserPatch', 'nameUpdate').kind, GLPatchMemberKind.update);
      expect(member('UserPatch', 'address').kind, GLPatchMemberKind.nested);
      expect(member('UserPatch', 'name').storedName, 'full_name');
      expect(member('UserPatch', 'nameUpdate').storedName, 'full_name');
      expect(member('UserPatch', 'nameUpdate').entityField.name.token, 'name');
    });
  });

  group('update types', () {
    test('only the used ones are generated', () {
      expect(
          parser.inputs.keys.where((k) => k.startsWith('GL')),
          unorderedEquals([
            'GLStringUpdate', 'GLStringRequiredUpdate', 'GLIntUpdate', 'GLIntRequiredUpdate', 'GLBooleanUpdate',
            'GLStatusUpdate', 'GLDateTimeUpdate', 'GLMoneyUpdate', 'GLTagUpdate', 'GLIntListUpdate',
            'GLStringListRequiredUpdate',
          ]));
    });

    test('numbers', () {
      expect(update('GLIntUpdate'),
          {'inc': 'Int', 'mul': 'Int', 'min': 'Int', 'max': 'Int', 'unset': 'Boolean', 'setOnInsert': 'Int'});
      expect(update('GLMoneyUpdate').keys, ['inc', 'mul', 'min', 'max', 'unset', 'setOnInsert']);
    });

    test('ordered values that are not numbers keep min and max', () {
      expect(update('GLDateTimeUpdate').keys, ['min', 'max', 'unset', 'setOnInsert']);
    });

    test('other values', () {
      for (final name in ['GLStringUpdate', 'GLBooleanUpdate', 'GLStatusUpdate', 'GLTagUpdate']) {
        expect(update(name).keys, ['unset', 'setOnInsert'], reason: name);
      }
    });

    test('a non-null entity field cannot be unset', () {
      expect(update('GLIntRequiredUpdate').keys, ['inc', 'mul', 'min', 'max', 'setOnInsert']);
      expect(update('GLStringRequiredUpdate').keys, ['setOnInsert']);
      expect(update('GLStringListRequiredUpdate').keys,
          ['push', 'pushAll', 'addToSet', 'pull', 'pullAll', 'pop', 'setOnInsert']);
    });

    test('lists', () {
      expect(update('GLIntListUpdate'), {
        'push': 'Int', 'pushAll': '[Int!]', 'addToSet': 'Int', 'pull': 'Int', 'pullAll': '[Int!]', 'pop': 'GLPopFrom',
        'unset': 'Boolean', 'setOnInsert': '[Int!]',
      });
    });

    test('pop takes a neutral position, with no unknown value', () {
      final values = parser.enums['GLPopFrom']!.values;
      expect(values.map((v) => v.value.token), ['FIRST', 'LAST']);
      expect(values.map(parser.popPositionOf), [GLPopPosition.first, GLPopPosition.last]);
    });

    test('operators are named neutrally on the IR', () {
      expect(parser.inputs['GLIntUpdate']!.fields.map(parser.patchOperatorOf), [
        GLPatchOperator.inc, GLPatchOperator.mul, GLPatchOperator.min, GLPatchOperator.max, GLPatchOperator.unset,
        GLPatchOperator.setOnInsert,
      ]);
    });
  });

  test('a filter and a patch of the same entity live together', () {
    final parser = parse('''$entities
input F @glFilter(entity: "User") { age: Int }
input P @glPatch(entity: "User") { age: Int }
''');
    expect(membersOf(parser.inputs['F']!).keys, containsAll(['age', 'ageFilter']));
    expect(membersOf(parser.inputs['P']!).keys, ['age', 'ageUpdate']);
  });

  group('rejects', () {
    void check(String patch, String message) => expect(() => parse('$entities$patch'), rejects(message));

    void field(String declaration, String message) =>
        check('input P @glPatch(entity: "User") { $declaration }', message);

    test('a target that is not an entity or embedded type', () {
      check('input P @glPatch(entity: "Nope") { id: ID }', "P: 'Nope' is not an entity or embedded type");
    });

    test('an input that is also a filter', () {
      check('input P @glPatch(entity: "User") @glFilter(entity: "User") { age: Int }',
          'P: an input cannot be both @glFilter and @glPatch');
    });

    test('an unknown field', () => field('nope: Int', 'P.nope: no such field on User'));

    test('the id', () => field('id: ID', 'P.id: the @glId field cannot be patched'));

    test('another type', () => field('age: String', 'P.age: User.age is a Int'));

    test('the element type of a list', () => field('scores: Int', 'P.scores: declare the whole list'));

    test('a list for a single value', () => field('age: [Int]', 'P.age: User.age is not a list'));

    test('looser elements', () => field('scores: [Int]', 'P.scores: the elements of User.scores are non-null'));

    test('a list of embedded documents', () {
      check('''
input P @glPatch(entity: "User") { previous: A }
input A @glPatch(entity: "Address") { city: String }
''', 'P.previous: a list of embedded documents cannot be patched');
    });

    test('a nested patch of another type', () {
      check('''
input P @glPatch(entity: "User") { address: Q }
input Q @glPatch(entity: "User") { age: Int }
''', 'P.address: needs a @glPatch input of Address');
    });

    test('a declared field that collides with a generated member', () {
      expect(
          () => parse('''
type User @glEntity { id: ID! @glId age: Int ageUpdate: String }
input P @glPatch(entity: "User") { age: Int ageUpdate: String }
type Query { a: String }
'''),
          rejects("P.ageUpdate: 'ageUpdate' is generated for 'age'"));
    });

    test('two patched types that need one generated name', () {
      expect(
          () => parse('''
enum IntList { A }
type User @glEntity { id: ID! @glId scores: [Int!] kind: IntList }
input P @glPatch(entity: "User") { scores: [Int!] kind: IntList }
type Query { a: String }
'''),
          rejects("Two patched types need the generated name 'GLIntListUpdate'"));
    });

    test('a declared type that takes a generated name', () {
      check('''
input GLIntUpdate { a: Int }
input P @glPatch(entity: "User") { age: Int }
''', "'GLIntUpdate' is the name of a generated type");
      check('''
enum GLPopFrom { A }
input P @glPatch(entity: "User") { scores: [Int!] }
''', "'GLPopFrom' is the name of a generated type");
    });
  });

  test('without database output, patches are validated but not expanded', () {
    final parser = parse('$entities$patches', database: false);
    expect(parser.inputs['AddressPatch']!.fields.map((f) => f.name.token), ['city', 'zip']);
    expect(parser.inputs.keys.where((k) => k.startsWith('GL')), isEmpty);
    expect(parser.enums.containsKey('GLPopFrom'), isFalse);
    expect(() => parse('$entities input P @glPatch(entity: "User") { nope: ID }', database: false),
        rejects('no such field'));
  });
}
