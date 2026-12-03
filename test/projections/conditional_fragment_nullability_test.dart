import 'package:graphlink/src/model/gl_queries.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/gl_graphql_serializer.dart';
import 'package:test/test.dart';

const _types = r'''
type Address { city: String! zip: String! }
type User { id: ID! name: String! email: String! address: Address! }
type Dog { name: String! bone: String! }
type Cat { name: String! }
union Pet = Dog | Cat
type Query { user: User! pet: Pet! }
''';

GLParser _parse(String operations, {bool allFields = false}) =>
    GLParser(generateAllFieldsFragments: allFields)..parse('$_types\n$operations');

GLQueryDefinition _operation(GLParser g, String name) => g.queries.values.firstWhere((q) => q.token == name);

GLTypeDefinition _root(GLParser g, String query) {
  final response = _operation(g, query).elements.first.returnProjectedType.firstType.token;
  return (g.projectedTypes[response] ?? g.projectedInterfaces[response])!;
}

Map<String, bool> _nullability(GLTypeDefinition type) => {
      for (final f in type.fields)
        if (f.name.token != GLParser.typename) f.name.token: f.type.nullable,
    };

void main() {
  for (final directive in ['include', 'skip']) {
    test('the fields of a spread with @$directive are nullable', () {
      final g = _parse('''
fragment F on User { name email }
query a(\$c: Boolean!) { user { id ...F @$directive(if: \$c) } }
''');
      expect(_nullability(_root(g, 'a')), {'id': false, 'name': true, 'email': true});
    });

    test('the fields of an inline fragment with @$directive are nullable', () {
      final g = _parse('''
query a(\$c: Boolean!) { user { id ... on User @$directive(if: \$c) { name } } }
''');
      expect(_nullability(_root(g, 'a')), {'id': false, 'name': true});
    });
  }

  test('a literal condition makes no difference', () {
    final g = _parse('fragment F on User { name } query a { user { id ...F @include(if: true) } }');
    expect(_nullability(_root(g, 'a')), {'id': false, 'name': true});
  });

  test('fragments nested in a conditional fragment are conditional too', () {
    final g = _parse(r'''
fragment Inner on User { email }
fragment Outer on User { name ...Inner }
query a($c: Boolean!) { user { id ...Outer @include(if: $c) } }
''');
    expect(_nullability(_root(g, 'a')), {'id': false, 'name': true, 'email': true});
  });

  test('only the fields of the fragment itself are affected, not their sub-fields', () {
    final g = _parse(r'''
fragment F on User { address { city } }
query a($c: Boolean!) { user { id ...F @include(if: $c) } }
''');
    final user = _root(g, 'a');
    expect(_nullability(user), {'id': false, 'address': true});
    final address = user.fields.firstWhere((f) => f.name.token == 'address').type.token;
    expect(_nullability(g.projectedTypes[address]!), {'city': false});
  });

  test('a field also selected without a condition stays required, in either order', () {
    final g = _parse(r'''
fragment F on User { id name }
query a($c: Boolean!) { user { id ...F @include(if: $c) } }
query b($c: Boolean!) { user { ...F @include(if: $c) id email } }
''');
    expect(_nullability(_root(g, 'a')), {'id': false, 'name': true});
    expect(_nullability(_root(g, 'b')), {'id': false, 'name': true, 'email': false});
  });

  test('another operation using the same fragment is not affected', () {
    final g = _parse(r'''
fragment F on User { name }
query a($c: Boolean!) { user { id ...F @include(if: $c) } }
query b { user { id ...F } }
''');
    expect(_nullability(_root(g, 'a')), {'id': false, 'name': true});
    expect(_nullability(_root(g, 'b')), {'id': false, 'name': false});
  });

  test('the text sent to the server is unchanged', () {
    final g = _parse(r'''
fragment F on User { name }
query a($c: Boolean!) { user { id ...F @include(if: $c) } }
''');
    final serializer = GLGraphqlSerializer(g);
    final fragment = serializer.serializeFragmentDefinitionBase(g.getFragmentByName('F')!);
    expect(fragment, isNot(contains('@include')));
    expect('@include'.allMatches(serializer.serializeQueryDefinition(_operation(g, 'a'))), hasLength(1));
  });

  test('a conditional fragment covering every field does not make the schema type nullable', () {
    final g = _parse(r'''
fragment F on User { id name email address { city zip } }
query a($c: Boolean!) { user { ...F @include(if: $c) } }
query b { user { id name email address { city zip } } }
''', allFields: true);
    expect(_nullability(_root(g, 'a')).values, everyElement(isTrue));
    expect(_nullability(_root(g, 'b')).values, everyElement(isFalse));
  });

  test('a field with the directive on itself does not make the schema type nullable either', () {
    final g = _parse(r'''
query a($c: Boolean!) { user { id name @include(if: $c) email address { city zip } } }
query b { user { id name email address { city zip } } }
''', allFields: true);
    expect(_nullability(_root(g, 'a'))['name'], isTrue);
    expect(_nullability(_root(g, 'b')).values, everyElement(isFalse));
  });

  test('a root field of an operation with the directive is nullable', () {
    final g = _parse(r'query a($c: Boolean!) { user @include(if: $c) { id } pet { __typename } }');
    final response = _operation(g, 'a').getGeneratedTypeDefinition();
    expect(_nullability(response), {'user': true, 'pet': false});
  });

  for (final withUnconditional in [false, true]) {
    test('a shared interface field is nullable when a member has it conditionally${withUnconditional ? ', beside an unconditional twin' : ''}', () {
      final g = GLParser()
        ..parse('''
interface Animal { name: String! }
type Dog implements Animal { name: String! bone: String! }
type Cat implements Animal { name: String! }
type Query { animal: Animal! }
query a(\$c: Boolean!) { animal { ... on Dog @include(if: \$c) { name bone } ... on Cat { name } } }
${withUnconditional ? 'query b { animal { ... on Dog { name bone } ... on Cat { name } } }' : ''}
''');
      for (final type in g.projectedTypes.values) {
        for (final name in type.getInterfaceNames()) {
          final interface = g.projectedInterfaces[name];
          for (final field in interface?.fields ?? const []) {
            final own = type.getFieldByName(field.name.token);
            if (own != null && own.type.nullable) {
              expect(field.type.nullable, isTrue, reason: '${type.token}.${field.name} against $name');
            }
          }
        }
      }
    });
  }

  test('a conditional inline fragment on a union member', () {
    final g = _parse(r'''
query a($c: Boolean!) { pet { ... on Dog @include(if: $c) { bone } ... on Cat { name } } }
''');
    final dog = g.projectedTypes.values.singleWhere((t) => t.derivedFromType?.token == 'Dog');
    final cat = g.projectedTypes['Cat']!;
    expect(_nullability(dog), {'bone': true});
    expect(_nullability(cat), {'name': false});
  });
}
