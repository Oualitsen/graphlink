import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/gl_queries.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_include_nulls_extension.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:graphlink/src/serializers/gl_graphql_serializer.dart';
import 'package:test/test.dart';

const _header = '''
directive @glIncludeNulls(if: Boolean = true) on INPUT_OBJECT | OBJECT | INPUT_FIELD_DEFINITION | FIELD_DEFINITION | ARGUMENT_DEFINITION
''';

GLParser _parse(String schema, {bool includeNulls = false, CodeGenerationMode mode = CodeGenerationMode.client}) {
  final g = GLParser(
    includeNulls: includeNulls,
    generateAllFieldsFragments: mode == CodeGenerationMode.client,
    autoGenerateQueries: mode == CodeGenerationMode.client,
    mode: mode,
  );
  g.parse(schema);
  return g;
}

Map<String, bool> _fields(Iterable<GLField> fields) => {for (final f in fields) f.name.token: f.includesNulls};

Map<String, bool> _input(GLParser g, String name) => _fields(g.inputs[name]!.fields);

Map<String, bool> _type(GLParser g, String name) => _fields(g.projectedTypes[name]!.fields);

Map<String, bool> _arguments(GLParser g, String operation, [GLQueryType type = GLQueryType.query]) =>
    {for (final a in g.queries[GLOperationKey(operation, type)]!.arguments) a.bareName: a.includesNulls};

Matcher _fails(String message) => throwsA(isA<ParseException>().having((e) => e.toString(), 'message', contains(message)));

const _profile = '''
input ProfileInput @glIncludeNulls {
  name: String
  nickname: String
  age: Int @glIncludeNulls(if: false)
  id: ID!
}
input PlainInput { name: String email: String @glIncludeNulls off: Int @glIncludeNulls(if: false) id: ID! }
type User { id: ID! name: String }
type Query { user(profile: ProfileInput, plain: PlainInput): User }
''';

void main() {
  test('the config adds includeNulls, false by default', () {
    GeneratorConfig config(Object? value) => GeneratorConfig.fromJson({
          'schemaPaths': [],
          'mode': 'client',
          if (value != null) 'includeNulls': value,
        });
    expect(config(null).includeNulls, isFalse);
    expect(config(true).includeNulls, isTrue);
  });

  test('field > input > config, required fields never carry it', () {
    final g = _parse(_profile);
    expect(_input(g, 'ProfileInput'), {'name': true, 'nickname': true, 'age': false, 'id': false});
    expect(_input(g, 'PlainInput'), {'name': false, 'email': true, 'off': false, 'id': false});
  });

  test('with includeNulls every nullable field carries it unless the field opts out', () {
    final g = _parse(_profile, includeNulls: true);
    expect(_input(g, 'ProfileInput'), {'name': true, 'nickname': true, 'age': false, 'id': false});
    expect(_input(g, 'PlainInput'), {'name': true, 'email': true, 'off': false, 'id': false});
  });

  test('if: false on an input beats the config', () {
    final g = _parse('''
input A @glIncludeNulls(if: false) { a: String b: String @glIncludeNulls }
type Query { q(a: A): String }
''', includeNulls: true);
    expect(_input(g, 'A'), {'a': false, 'b': true});
  });

  test('an extension of an input follows the directive of the declaration', () {
    final g = _parse('''
input A @glIncludeNulls { a: String }
extend input A { b: String }
type Query { q(a: A): String }
''');
    expect(_input(g, 'A'), {'a': true, 'b': true});
  });

  test('a oneOf input never carries it', () {
    final g = _parse('''
input Choice @oneOf { a: String b: Int }
type Query { q(c: Choice): String }
''', includeNulls: true);
    expect(_input(g, 'Choice'), {'a': false, 'b': false});
  });

  test('types, and the types projected from them', () {
    const schema = '''
type Address { street: String zip: String @glIncludeNulls id: ID! }
type User @glIncludeNulls { id: ID! name: String nickname: String @glIncludeNulls(if: false) address: Address }
type Query { user: User }
query Partial { user { name nickname address { zip street } } }
''';
    final g = _parse(schema);
    expect(_type(g, 'User'), {'id': false, 'name': true, 'nickname': false, 'address': true});
    expect(_type(g, 'Address'), {'street': false, 'zip': true, 'id': false});
    final partial = g.projectedTypes.values.singleWhere((t) => t.fieldNames.contains('name') && t.token != 'User');
    expect(_fields(partial.fields), {'name': true, 'nickname': false, 'address': true});
  });

  test('a field made nullable by @include follows its type', () {
    final g = _parse('''
type User @glIncludeNulls { id: ID! name: String! }
type Query { user: User }
query Conditional(\$full: Boolean!) { user { id name @include(if: \$full) } }
''');
    final projected = g.projectedTypes.values.singleWhere((t) => t.token.startsWith('User_'));
    expect(_fields(projected.fields), {'id': false, 'name': true});
  });

  test('a field of an interface is not inherited by the implementing types', () {
    final g = _parse('''
interface Named { name: String @glIncludeNulls }
type User implements Named { name: String }
type Query { user: User }
''');
    expect(_type(g, 'User'), {'name': false});
  });

  test('REST response types and their @glRestNullable copies follow the schema type', () {
    final g = _parse('''
type Item @glIncludeNulls { id: ID! name: String note: String @glIncludeNulls(if: false) }
type Query {
  item: Item @glRest(path: "/item", method: GET)
  lenient: Item @glRest(path: "/lenient", method: GET) @glRestNullable
}
''');
    expect(_type(g, 'Item'), {'id': false, 'name': true, 'note': false});
    expect(_type(g, 'ItemRest'), {'id': true, 'name': true, 'note': false});
  });

  test('server types and inputs follow the same rule', () {
    final g = _parse('''
input A @glIncludeNulls { a: String }
type User { name: String @glIncludeNulls other: String }
type Query { user(a: A): User }
''', mode: CodeGenerationMode.server);
    expect(_input(g, 'A'), {'a': true});
    expect(_fields(g.types['User']!.fields), {'name': true, 'other': false});
  });

  group('operation arguments', () {
    const schema = '''
type Post { id: ID! }
type User { id: ID! posts(first: Int @glIncludeNulls, after: String, size: Int! = 3): [Post!]! }
type Query {
  user(a: String, b: String @glIncludeNulls, c: String @glIncludeNulls(if: false), d: ID!): User
}
query Hand(\$a: String, \$b: String, \$d: ID!) { user(a: \$a, b: \$b, d: \$d) { id } }
''';

    test('argument > config; hoisted arguments keep their directive on the generated field', () {
      final g = _parse(schema);
      final arguments = _arguments(g, 'user');
      expect(arguments['a'], isFalse);
      expect(arguments['b'], isTrue);
      expect(arguments['c'], isFalse);
      expect(arguments['d'], isFalse);
      expect(_input(g, 'UserFieldArgs'), {'postsFirst': true, 'postsAfter': false, 'postsSize': false});
    });

    test('with includeNulls', () {
      final g = _parse(schema, includeNulls: true);
      final arguments = _arguments(g, 'user');
      expect(arguments['a'], isTrue);
      expect(arguments['c'], isFalse);
      expect(arguments['d'], isFalse);
      expect(_input(g, 'UserFieldArgs'), {'postsFirst': true, 'postsAfter': true, 'postsSize': false});
    });

    test('variables of a hand-written operation without the directive follow the config', () {
      expect(_arguments(_parse(schema), 'Hand'), {'a': false, 'b': false, 'd': false});
      expect(_arguments(_parse(schema, includeNulls: true), 'Hand'), {'a': true, 'b': true, 'd': false});
    });

    test('the directive on a variable of a hand-written operation beats the config', () {
      const byHand = '''
type Query { q(a: String @glIncludeNulls, b: String, c: String): String }
query Hand(\$a: String, \$b: String @glIncludeNulls, \$c: String @glIncludeNulls(if: false)) { q(a: \$a, b: \$b, c: \$c) }
''';
      final g = _parse(byHand);
      expect(_arguments(g, 'Hand'), {'a': false, 'b': true, 'c': false});
      expect(_arguments(_parse(byHand, includeNulls: true), 'Hand'), {'a': true, 'b': true, 'c': false});
      final hand = g.queries[GLOperationKey('Hand', GLQueryType.query)]!;
      expect(GLGraphqlSerializer(g).serializeQueryDefinition(hand), isNot(contains('glIncludeNulls')));
    });

    test('a required variable of a hand-written operation is refused', () {
      expect(() => _parse('''
type Query { q(a: String!): String }
query Hand(\$a: String! @glIncludeNulls) { q(a: \$a) }
'''), _fails('@glIncludeNulls on Hand(\$a:)?'));
    });

    test('a null means the default only without the directive', () {
      const defaults = '''
type Query { q(a: Int = 1, b: Int = 1 @glIncludeNulls, c: Int! = 1, d: Int): String }
''';
      Map<String, bool> replaced(GLParser g) =>
          {for (final a in g.queries[GLOperationKey('q', GLQueryType.query)]!.arguments) a.bareName: a.defaultReplacesNull};
      expect(replaced(_parse(defaults)), {'a': true, 'b': false, 'c': true, 'd': false});
      expect(replaced(_parse(defaults, includeNulls: true)), {'a': false, 'b': false, 'c': true, 'd': false});
    });

    test('one variable filling two schema arguments that disagree is refused', () {
      expect(() => _parse('''
type Post { id: ID! }
type User { posts(first: Int @glIncludeNulls): [Post!]! comments(first: Int): [Post!]! }
type Query { user: User }
query Both { user { posts(first: \$n) { id } comments(first: \$n) { id } } }
'''), _fails('disagree on @glIncludeNulls'));
    });
  });

  group('errors', () {
    void refuses(String name, String schema, String message) =>
        test(name, () => expect(() => _parse('$schema\ntype Query { q: String }'), _fails(message)));

    String insult(String name, String type) => "@glIncludeNulls on $name? It is '$type': it can never be null, "
        "that is the whole point of the '!'. Human or AI, whoever wrote this owes the schema an apology. "
        "Remove the directive, or remove the '!' if you meant it.";

    refuses('a required input field', 'input ProfileInput { id: ID! @glIncludeNulls }', insult('ProfileInput.id', 'ID!'));
    refuses('a required input field with if: false', 'input A { a: String! @glIncludeNulls(if: false) }', insult('A.a', 'String!'));
    refuses('a required type field', 'type T { a: [ID!]! @glIncludeNulls }', insult('T.a', '[ID!]!'));
    refuses('a required interface field', 'interface T { a: ID! @glIncludeNulls }', insult('T.a', 'ID!'));
    test('the exact message for a field', () {
      expect(() => _parse('input ProfileInput { id: ID! @glIncludeNulls }\ntype Query { q: String }'),
          throwsA(isA<ParseException>().having((e) => e.message, 'message', insult('ProfileInput.id', 'ID!'))));
    });

    test('a required argument, with the file and line of the directive', () {
      expect(
          () => _parse('''
type Query {
  users(name: String! @glIncludeNulls): String
}
'''),
          throwsA(isA<ParseException>()
              .having((e) => e.message, 'message', insult('Query.users(name:)', 'String!'))
              .having((e) => e.info?.line, 'line', 2)));
    });
    refuses('a oneOf input', 'input A @oneOf @glIncludeNulls { a: String }', '@oneOf');
    refuses('a field of a oneOf input', 'input A @oneOf { a: String @glIncludeNulls }', '@oneOf');
    refuses('an interface', 'interface T @glIncludeNulls { a: String }', 'cannot be used on INTERFACE');
    refuses('a non boolean if', 'input A { a: String @glIncludeNulls(if: "yes") }', 'must be true or false');
    refuses('a null if', 'input A { a: String @glIncludeNulls(if: null) }', 'must be true or false');
  });

  group('a @glError type', () {
    const schema = '''
type OutOfStock @glError { code: String! sku: String left: Int @glIncludeNulls off: Int @glIncludeNulls(if: false) }
type Query { buy: String @glThrows(errors: ["OutOfStock"]) }
''';
    Map<String, bool> fields(GLParser g) => _fields(g.errorTypeDefinitions.single.fields);

    test('follows the same rule', () {
      expect(fields(_parse(schema)), {'code': false, 'sku': false, 'left': true, 'off': false});
      expect(fields(_parse(schema, includeNulls: true)), {'code': false, 'sku': true, 'left': true, 'off': false});
    });

    test('carries the directive of the type', () {
      final g = _parse(schema.replaceFirst('@glError', '@glError @glIncludeNulls'));
      expect(fields(g), {'code': false, 'sku': true, 'left': true, 'off': false});
    });

    test('refuses it on a required field', () {
      expect(() => _parse(schema.replaceFirst('String!', 'String! @glIncludeNulls')), _fails('@glIncludeNulls on OutOfStock.code?'));
    });
  });

  test('which fields and variables are left out while null', () {
    const schema = '''
scalar Upload @glUpload
type Directory { entries(filter: String, page: Int @glIncludeNulls): String! }
type Query { search(term: String, limit: Int @glIncludeNulls, id: ID!): String directory: Directory! }
type Mutation { send(file: Upload, note: String): String }
$_profile''';
    final g = _parse(schema.replaceFirst('type Query { user(profile: ProfileInput, plain: PlainInput): User }', ''));
    Set<String> omittable(String name, [GLQueryType type = GLQueryType.query]) =>
        g.omittableVariablesOf(g.queries[GLOperationKey(name, type)]!);
    expect([for (final f in g.inputs['ProfileInput']!.fields) if (f.leavesNullOut(storing: false)) f.name.token], ['age']);
    expect(omittable('search'), {'term'});
    expect(omittable('send', GLQueryType.mutation), {'note'});
    expect(omittable('directory'), {'entriesFilter', 'entriesPage'});
  });

  group('the stored documents', () {
    const schema = '''
input A { plain: String yes: String @glIncludeNulls no: String @glIncludeNulls(if: false) id: ID! }
input On @glIncludeNulls { plain: String no: String @glIncludeNulls(if: false) }
input Off @glIncludeNulls(if: false) { plain: String yes: String @glIncludeNulls }
input Choice @oneOf { a: String b: Int }
type User { id: ID! name: String nick: String @glIncludeNulls }
type Query { q(a: A, on: On, off: Off, choice: Choice, v: String): User }
''';
    GLParser parse({bool api = false, bool? store}) => GLParser(
          includeNulls: api,
          storeIncludeNulls: store,
          generateAllFieldsFragments: true,
          autoGenerateQueries: true,
        )..parse(schema);

    Map<String, bool> stored(Iterable<GLField> fields) => {for (final f in fields) f.name.token: f.includesStoredNulls};

    test('the store setting is the top-level one when absent', () {
      for (final api in [false, true]) {
        final g = parse(api: api);
        expect(g.storeIncludeNulls, api);
        expect(stored(g.inputs['A']!.fields), _input(g, 'A'));
        expect(stored(g.projectedTypes['User']!.fields), _type(g, 'User'));
      }
    });

    test('true over a top-level false only changes the store', () {
      final g = parse(store: true);
      expect(_input(g, 'A'), {'plain': false, 'yes': true, 'no': false, 'id': false});
      expect(stored(g.inputs['A']!.fields), {'plain': true, 'yes': true, 'no': false, 'id': false});
      expect(_type(g, 'User'), {'id': false, 'name': false, 'nick': true});
      expect(stored(g.projectedTypes['User']!.fields), {'id': false, 'name': true, 'nick': true});
      expect(_arguments(g, 'q').values, everyElement(isFalse));
    });

    test('an explicit false beats a top-level true', () {
      final g = parse(api: true, store: false);
      expect(_input(g, 'A'), {'plain': true, 'yes': true, 'no': false, 'id': false});
      expect(stored(g.inputs['A']!.fields), {'plain': false, 'yes': true, 'no': false, 'id': false});
      expect(stored(g.projectedTypes['User']!.fields), {'id': false, 'name': false, 'nick': true});
      expect(_arguments(g, 'q').values, everyElement(isTrue));
    });

    test('the directive of a field, input or type beats the setting on both sides', () {
      for (final api in [false, true]) {
      final store = !api;
        final g = parse(api: api, store: store);
        for (final answer in [_input(g, 'On'), stored(g.inputs['On']!.fields)]) {
          expect(answer, {'plain': true, 'no': false});
        }
        for (final answer in [_input(g, 'Off'), stored(g.inputs['Off']!.fields)]) {
          expect(answer, {'plain': false, 'yes': true});
        }
      }
    });

    test('a oneOf input and a required field never store a null', () {
      final g = parse(api: true, store: true);
      expect(stored(g.inputs['Choice']!.fields), {'a': false, 'b': false});
      expect(stored(g.inputs['A']!.fields)['id'], isFalse);
    });

    test('leavesNullOut answers for the side asked', () {
      final field = parse(store: true).inputs['A']!.getFieldByName('plain')!;
      expect(field.leavesNullOut(storing: false), isTrue);
      expect(field.leavesNullOut(storing: true), isFalse);
    });

    test('no marker reaches an emitted schema', () {
      final g = parse(store: true);
      expect(GLGraphqlSerializer(g).generateSchema(), isNot(contains('#store')));
      expect(GLGraphqlSerializer(g).serializeInputDefinition(g.inputs['A']!, g.mode), isNot(contains('#store')));
    });
  });

  test('mongodbConfig.includeNulls is read apart from the language', () {
    MongodbConfig mongodb(Map<String, dynamic> extra) => MongodbConfig.fromJson({'go': {'packageName': 'db'}, ...extra});
    expect(mongodb({}).includeNulls, isNull);
    expect(mongodb({'includeNulls': true}).includeNulls, isTrue);
    expect(mongodb({'includeNulls': false, 'generateAdapters': false}).includeNulls, isFalse);
  });

  test('the grammar of a config takes the store setting of mongodbConfig', () {
    GLParser grammar(bool api, bool? store) => createGrammar(GeneratorConfig.fromJson({
          'includeNulls': api,
          'mongodbConfig': {'go': {'packageName': 'db'}, if (store != null) 'includeNulls': store},
        }));
    expect(grammar(false, null).storeIncludeNulls, isFalse);
    expect(grammar(true, null).storeIncludeNulls, isTrue);
    expect(grammar(false, true).storeIncludeNulls, isTrue);
    expect(grammar(true, false).storeIncludeNulls, isFalse);
    expect(grammar(true, false).includeNulls, isTrue);
  });

  test('the directive reaches no emitted schema or query text', () {
    for (final includeNulls in [false, true]) {
      final g = _parse('$_header$_profile', includeNulls: includeNulls);
      final serializer = GLGraphqlSerializer(g);
      expect(serializer.generateSchema(), isNot(contains('@glIncludeNulls(if: false)')));
      expect(serializer.generateSchema().replaceAll(RegExp('directive @glIncludeNulls.*'), ''), isNot(contains('glIncludeNulls')));
      for (final query in g.queries.values) {
        expect(serializer.serializeQueryDefinition(query), isNot(contains('glIncludeNulls')));
        for (final part in serializer.divideQueryDefinition(query, g)) {
          expect(part.query, isNot(contains('glIncludeNulls')));
        }
      }
    }
  });
}
