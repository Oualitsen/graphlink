import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/java/java_serializer.dart';
import 'package:test/test.dart';

const _schema = '''
type User { id: ID! builder: String tags: [String!]! }
type Query { user: User }
input UserInput { id: ID! tags: [String!] }
''';

String _type(String schema, String name, {required bool records}) {
  final g = GLParser()..parse(schema);
  return JavaSerializer(g, importPrefix: 'com.ex', typesAsRecords: records).doSerializeTypeDefinition(g.types[name]!);
}

String _input(String schema, String name, {required bool records}) {
  final g = GLParser()..parse(schema);
  return JavaSerializer(g, importPrefix: 'com.ex', inputsAsRecords: records).doSerializeInputDefinition(g.inputs[name]!);
}

void main() {
  for (final records in [true, false]) {
    final kind = records ? 'record' : 'class';

    test('a $kind type has a builder, build() and toBuilder()', () {
      final out = _type('type User { id: ID! name: String } type Query { user: User }', 'User', records: records);
      expect(out, contains('public static Builder builder() {'));
      expect(out, contains('public Builder toBuilder() {'));
      expect(out, contains('.name(name)'));
      expect(out, contains(records ? 'return new User(id, name);' : 'return new User(id, name, new HashSet<>(glNullSet_));'));
    });

    test('a $kind with a field named builder uses builder1() as its factory', () {
      final out = _type(_schema, 'User', records: records);
      expect(out, contains('public static Builder builder1() {'));
      expect(out, contains(records ? 'return builder1()' : 'Builder glBuilder_ = builder1()'));
      expect(out, isNot(contains('static Builder builder()')));
    });

    test('a $kind with a field named toBuilder uses toBuilder1()', () {
      final out = _type('type User { toBuilder: String } type Query { user: User }', 'User', records: records);
      expect(out, contains('public Builder toBuilder1() {'));
    });

    test('a $kind next to a type named Builder uses Builder1', () {
      final out = _type('type Builder { id: ID } type User { id: ID } type Query { user: User }', 'User', records: records);
      expect(out, contains('public static class Builder1 {'));
      expect(out, contains('public static Builder1 builder() {'));
      expect(out, contains('public Builder1 toBuilder() {'));
      expect(out, isNot(contains('class Builder ')));
    });

    test('a $kind API input gets no varargs', () {
      final out = _input(_schema, 'UserInput', records: records);
      expect(out, contains('public static Builder builder() {'));
      expect(out, isNot(contains('...')));
    });
  }

  test('a data layer input gets a varargs overload for its lists', () {
    final config = GeneratorConfig.fromJson({
      'mongodbConfig': {
        'java': {'packageName': 'com.example.db'}
      },
    });
    final g = createGrammar(config)
      ..parse('''
type User @glEntity { id: ID! @glId scores: [Int!] }
type Query { a: String }
input UserPatch @glPatch(entity: "User") { scores: [Int!] }
''');
    for (final records in [true, false]) {
      final out = JavaSerializer(g, importPrefix: 'com.ex', inputsAsRecords: records).doSerializeInputDefinition(g.inputs['UserPatch']!);
      expect(out, contains('public Builder scores(Integer... values) {'));
      expect(out, contains('this.scores = Arrays.asList(values);'));
      expect(out, contains('public Builder scores(List<Integer> scores) {'));
    }
  });
}
