import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:test/test.dart';

const query = 'type Query { a: String }';

GLParser database() => GLParser()..storeSerialization = true;

GLParser parse(String schema) => database()..parse('$schema\n$query');

Matcher rejects(String message) =>
    throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains(message)));

void main() {
  group('entities and embedded types', () {
    const schema = '''
type User @glEntity(name: "users") { id: ID! @glId address: Address tags: [Tag!]! }
type Address { city: String! geo: Geo }
type Geo { lat: Float }
type Tag { label: String }
type Order @glEntity { id: ID! @glId }
type Unrelated { a: String }
''';

    test('are derived from @glEntity and entity fields', () {
      final parser = parse(schema);
      expect(parser.entityTypes.map((t) => t.token), ['User', 'Order']);
      expect(parser.embeddedTypes.map((t) => t.token), unorderedEquals(['Address', 'Geo', 'Tag']));
    });

    test('a collection is named after the type unless @glEntity(name:) says otherwise', () {
      final parser = parse(schema);
      expect(parser.collectionNameOf(parser.types['User']!), 'users');
      expect(parser.collectionNameOf(parser.types['Order']!), 'Order');
    });

    test('stored names: @glId is _id, @glField renames, others keep their name', () {
      final parser = parse('''
type User @glEntity { key: ID! @glId name: String @glField(name: "user_name") age: Int }
''');
      expect(parser.types['User']!.fields.map(parser.storedNameOf), ['_id', 'user_name', 'age']);
    });

    test('a recursive embedded type is listed once', () {
      final parser = parse('''
type User @glEntity { id: ID! @glId root: Node }
type Node { children: [Node!] }
''');
      expect(parser.embeddedTypes.map((t) => t.token), ['Node']);
    });
  });

  test('@glEntity only goes on a type', () {
    expect(() => parse('interface User @glEntity { id: ID! }'), rejects('@glEntity cannot be used on'));
    expect(() => parse('input User @glEntity { id: ID! }'), rejects('@glEntity cannot be used on'));
  });

  group('@glId', () {
    test('is required on an entity', () {
      expect(() => parse('type User @glEntity { id: ID! }'), rejects("Entity 'User' needs a field marked @glId"));
    });

    test('is unique', () {
      expect(() => parse('type User @glEntity { id: ID! @glId other: ID! @glId }'),
          rejects("Entity 'User' has more than one @glId field"));
    });

    test('is non-null', () {
      expect(() => parse('type User @glEntity { id: ID @glId }'), rejects('User.id: @glId needs a non-null field'));
    });

    test('belongs to entities only', () {
      expect(() => parse('type User { id: ID! @glId }'), rejects('User.id: @glId only applies to fields of an @glEntity'));
    });

    test('may come from a type extension', () {
      expect(() => parse('type User @glEntity { name: String }\nextend type User { id: ID! @glId }'), returnsNormally);
    });
  });

  group('fields with arguments', () {
    test('are rejected on an entity', () {
      expect(() => parse('type User @glEntity { id: ID! @glId name(upper: Boolean): String }'),
          rejects('User.name: fields of an entity cannot have arguments'));
    });

    test('are rejected on an embedded type', () {
      expect(() => parse('''
type User @glEntity { id: ID! @glId address: Address }
type Address { city(upper: Boolean): String }
'''), rejects('Address.city: fields of an embedded type cannot have arguments'));
    });
  });

  group('entity-typed fields', () {
    test('are rejected on an entity', () {
      expect(() => parse('''
type User @glEntity { id: ID! @glId orders: [Order!]! }
type Order @glEntity { id: ID! @glId }
'''), rejects("User.orders: 'Order' is an entity, store its id or mark the field @glResolved"));
    });

    test('are rejected on an embedded type', () {
      expect(() => parse('''
type User @glEntity { id: ID! @glId last: Summary }
type Summary { order: Order }
type Order @glEntity { id: ID! @glId }
'''), rejects("Summary.order: 'Order' is an entity, store its id or mark the field @glResolved"));
    });
  });

  group('@glField', () {
    test('two fields cannot share a stored name', () {
      expect(() => parse('type User @glEntity { id: ID! @glId a: String @glField(name: "b") b: String }'),
          rejects("User.b: stored name 'b' is already used by User.a"));
    });

    test('_id is taken by the @glId field', () {
      expect(() => parse('type User @glEntity { id: ID! @glId a: String @glField(name: "_id") }'),
          rejects("User.a: stored name '_id' is already used by User.id"));
    });

    test('cannot rename the @glId field', () {
      expect(() => parse('type User @glEntity { id: ID! @glId @glField(name: "key") }'),
          rejects('User.id: @glField cannot rename the @glId field'));
    });

    test('duplicates are rejected on embedded types', () {
      expect(() => parse('''
type User @glEntity { id: ID! @glId address: Address }
type Address { a: String @glField(name: "b") b: String }
'''), rejects("Address.b: stored name 'b' is already used by Address.a"));
    });

    test('only applies to entity and embedded types', () {
      expect(() => parse('type Plain { a: String @glField(name: "b") }'),
          rejects('Plain.a: @glField only applies to entity and embedded types'));
    });
  });
}
