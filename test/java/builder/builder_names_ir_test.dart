import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_builder_extension.dart';
import 'package:test/test.dart';

GLParser _parse(String schema) => GLParser()..parse(schema);

GLParser _data() {
  final config = GeneratorConfig.fromJson({
    'mongodbConfig': {
      'java': {'packageName': 'com.example.db'}
    },
  });
  return createGrammar(config)
    ..parse('''
type User @glEntity { id: ID! @glId name: String scores: [Int!] labels: [String] matrix: [[Int!]!] }
type Query { a: String }
input UserPatch @glPatch(entity: "User") { name: String scores: [Int!] labels: [String] matrix: [[Int!]!] }
input Plain { tags: [String!] }
''');
}

void main() {
  test('the names are builder, Builder and toBuilder by default', () {
    final g = _parse('type User { id: ID! } type Query { user: User }');
    final names = g.builderNamesOf(g.types['User']!);
    expect(names.factory, 'builder');
    expect(names.className, 'Builder');
    expect(names.toBuilder, 'toBuilder');
  });

  test('a field named builder moves the factory to builder1', () {
    final g = _parse('type User { builder: String } type Query { user: User }');
    final names = g.builderNamesOf(g.types['User']!);
    expect(names.factory, 'builder1');
    expect(names.toBuilder, 'toBuilder');
  });

  test('a field named toBuilder moves the method to toBuilder1', () {
    final g = _parse('type User { toBuilder: String } type Query { user: User }');
    final names = g.builderNamesOf(g.types['User']!);
    expect(names.toBuilder, 'toBuilder1');
    expect(names.factory, 'builder');
  });

  test('fields named builder and builder1 skip to builder2', () {
    final g = _parse('type User { builder: String builder1: String } type Query { user: User }');
    expect(g.builderNamesOf(g.types['User']!).factory, 'builder2');
  });

  test('a type named Builder moves the class of every owner to Builder1', () {
    final g = _parse('type Builder { id: ID! } type User { id: ID! } type Query { user: User }');
    expect(g.builderNamesOf(g.types['User']!).className, 'Builder1');
    expect(g.builderNamesOf(g.types['Builder']!).className, 'Builder1');
  });

  test('an input, an enum or a union named Builder moves the class too', () {
    for (final extra in ['input Builder { id: ID }', 'enum Builder { A }', 'type A { id: ID } union Builder = A']) {
      final g = _parse('$extra type User { id: ID! } type Query { user: User }');
      expect(g.builderNamesOf(g.types['User']!).className, 'Builder1', reason: extra);
    }
  });

  test('a type named Builder1 as well skips to Builder2', () {
    final g = _parse('type Builder { id: ID } type Builder1 { id: ID } type Query { b: Builder }');
    expect(g.builderNamesOf(g.types['Builder']!).className, 'Builder2');
  });

  test('a data layer input gets varargs for its lists of plain elements only', () {
    final g = _data();
    expect([for (final f in g.builderVarargFieldsOf(g.inputs['UserPatch']!)) f.name.token], ['scores', 'labels']);
  });

  test('an API input gets no varargs', () {
    final g = _data();
    expect(g.builderVarargFieldsOf(g.inputs['Plain']!), isEmpty);
  });
}
