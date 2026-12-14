import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:test/test.dart';

const schema = '''
scalar DateTime
scalar BigDecimal
scalar Date
scalar Birthday
scalar Ref
scalar Tags
scalar Long
enum Status { ON OFF }
enum Unused { A }
type User @glEntity {
  id: ID!  @glId
  friend: ID
  status: Status
  created: [DateTime!]
  balance: BigDecimal
  born: Date
  ratio: [Float!]
  score: Int
  birthday: Birthday
  ref: Ref
  tags: Tags
  address: Address
}
type Address { city: String }
type Counter @glEntity { key: Int! @glId }
type Meter @glEntity { id: ID! @glId hits: Long! }
type Query { a: String unused: Unused }
''';

Map<String, dynamic> configJson([Map<String, dynamic> scalars = const {}]) => {
      'typeMappings': {
        'DateTime': 'String',
        'BigDecimal': 'String',
        'Date': 'String',
        'Birthday': {'type': 'String', 'db': {'store': 'date'}},
        'Ref': {'type': 'String', 'db': {'store': 'objectId', 'ordered': true}},
        'Tags': 'String',
        ...scalars,
      },
      'mongodbConfig': {
        'java': {'packageName': 'com.example.db'}
      },
    };

GLParser parse(String source, [Map<String, dynamic> scalars = const {}]) {
  final config = GeneratorConfig.fromJson(configJson(scalars));
  final parser = createGrammar(config);
  parser.parse(source, validate: false);
  parser.parse(buildExtraGql(parser, config)!);
  return parser;
}

Matcher rejects(String message) =>
    throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains(message)));

void main() {
  test('a config with only mongodbConfig generates database classes', () {
    final config = GeneratorConfig.fromJson(configJson());
    expect(config.databaseOnly, isTrue);
    expect(parse(schema).storeSerialization, isTrue);
  });

  test('entities and embedded types are the store types', () {
    final parser = parse(schema);
    expect(parser.storeTypes.map((t) => t.token), unorderedEquals(['User', 'Counter', 'Meter', 'Address']));
    expect(parser.storeEnums.map((e) => e.token), ['Status']);
  });

  test('only the enums of the store types get a store form', () {
    final parser = parse(schema);
    expect(parser.hasStoreForm(parser.enums['Status']!), isTrue);
    expect(parser.hasStoreForm(parser.enums['Unused']!), isFalse);
  });

  test('a client config alone gets no store types', () {
    final parser = GLParser()..parse('type User @glEntity { id: ID! @glId } type Query { a: String }');
    expect(parser.storeTypes, isEmpty);
  });

  test('the tag of each field', () {
    final parser = parse(schema);
    final tags = {for (final f in parser.types['User']!.fields) f.name.token: parser.storeTagOf(f)};
    expect(tags, {
      'id': GLStoreTag.objectId,
      'friend': null,
      'status': null,
      'created': GLStoreTag.dateTime,
      'balance': GLStoreTag.decimal,
      'born': null,
      'ratio': GLStoreTag.real,
      'score': GLStoreTag.whole,
      'birthday': GLStoreTag.date,
      'ref': GLStoreTag.objectId,
      'tags': null,
      'address': null,
    });
    expect(parser.storeTagOf(parser.types['Counter']!.fields.single), GLStoreTag.whole);
    expect(parser.storeTagOf(parser.types['Meter']!.getFieldByName('hits')!), GLStoreTag.wide);
  });

  test('a scalar stored as a number gets the tag of that number', () {
    const numbers = '''
scalar Millis
scalar Count
scalar Ratio
type Ev @glEntity { id: ID! @glId stamp: Millis count: Count ratio: Ratio }
type Query { a: String }
''';
    final parser = parse(numbers, {
      'Millis': {'type': 'int', 'db': {'store': 'long', 'epoch': 'millis'}},
      'Count': {'type': 'int', 'db': {'store': 'int'}},
      'Ratio': {'type': 'double', 'db': {'store': 'double'}},
    });
    final tags = {for (final f in parser.types['Ev']!.fields.skip(1)) f.name.token: parser.storeTagOf(f)};
    expect(tags, {'stamp': GLStoreTag.wide, 'count': GLStoreTag.whole, 'ratio': GLStoreTag.real});
  });

  test('a scalar stored as a number must be that number in JSON', () {
    expect(
        () => parse(schema, {'Tags': {'type': 'Integer', 'jsonType': 'String', 'toJson': '{}', 'fromJson': '{}', 'db': {'store': 'long'}}}),
        rejects('User.tags: Tags must be a Int in JSON'));
  });

  test('db.ordered is read', () {
    expect(parse(schema).scalarCodecs['Ref']!.db!.ordered, isTrue);
  });

  test('an unknown db.store is rejected', () {
    expect(() => GeneratorConfig.fromJson(configJson({'Tags': {'type': 'String', 'db': {'store': 'uuid'}}})), throwsArgumentError);
  });

  test('a tagged scalar must be a string in JSON', () {
    expect(() => parse(schema, {'BigDecimal': 'Double'}), rejects('User.balance: BigDecimal must be a String in JSON'));
  });

  test('a db store must fit the jsonType', () {
    expect(
        () => parse(schema, {'Tags': {'type': 'Integer', 'jsonType': 'Int', 'toJson': '{}', 'fromJson': '{}', 'db': {'store': 'array'}}}),
        rejects('User.tags: Tags must be a List in JSON'));
  });

  test('a codec needs both directions', () {
    expect(() => parse(schema, {'Tags': {'type': 'String', 'fromJson': '{}'}}),
        rejects('typeMappings["Tags"] needs both "fromJson" and "toJson"'));
  });

  test('interfaces and unions cannot be stored', () {
    expect(() => parse('type A { a: Int } union U = A type User @glEntity { id: ID! @glId u: U } type Query { a: String }'),
        rejects("User.u: 'U' is an interface or union, which cannot be stored"));
  });

  test('stored names cannot contain dots, dollars or quotes', () {
    for (final name in [r'a.b', r'$set', "a'b", '']) {
      expect(
          () => GLParser()..parse('type User @glEntity { id: ID! @glId a: String @glField(name: "$name") } type Query { a: String }'),
          rejects('is not allowed'),
          reason: name);
    }
  });

  test('a stored name with spaces and dashes is fine', () {
    final parser = GLParser()
      ..storeSerialization = true
      ..parse('type User @glEntity { id: ID! @glId a: String @glField(name: "user name-1") } type Query { a: String }');
    expect(parser.storedNameOf(parser.types['User']!.fields[1]), 'user name-1');
  });

  test('a field cannot take the name of a generated method', () {
    expect(() => GLParser()..parse('type User @glEntity { id: ID! @glId toStore: String } type Query { a: String }'),
        rejects("'toStore' is the name of a generated method"));
  });
}
