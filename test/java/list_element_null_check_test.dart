import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:graphlink/src/serializers/java/java_serializer.dart';
import 'package:test/test.dart';

const _schema = '''
enum Status { ON }
type Tag { name: String! }
type Item {
  names: [String!]!
  states: [Status!]
  tags: [Tag!]!
  grid: [[Int!]!]!
  loose: [String]!
  rows: [[Boolean]!]!
}
type Query { item: Item! }
''';

String _item({CodeGenerationMode mode = CodeGenerationMode.client, bool checks = true}) {
  final g = GLParser(mode: mode)..parse(_schema);
  return JavaSerializer(g, importPrefix: 'com.ex', typesCheckForNulls: checks).doSerializeTypeDefinition(g.types['Item']!);
}

String _check(String element, String field) => 'Objects.requireNonNull($element, "Item.$field")';

void main() {
  test('a client refuses a null element of a non-null list', () {
    final out = _item();
    expect(out, contains('(String)${_check('e0', 'names')}'));
    expect(out, contains('Status.fromJson((String)${_check('e0', 'states')})'));
    expect(out, contains('Tag.fromJson((Map<String, Object>)${_check('e0', 'tags')})'));
  });

  test('Objects is imported, not written in full', () {
    final out = _item();
    expect(out, isNot(contains('java.util.Objects.requireNonNull')));
    final g = GLParser(mode: CodeGenerationMode.client)..parse(_schema);
    final type = g.types['Item']!;
    JavaSerializer(g, importPrefix: 'com.ex').generateFromJson(type.getSerializableFields(g.mode), 'Item', type);
    expect(type.staticImports, contains('java.util.Objects'));
  });

  test('every non-null level of a nested list is checked', () {
    final out = _item();
    expect(out, contains('(List<?>)${_check('e0', 'grid')}'));
    expect(out, contains(_check('e1', 'grid')));
  });

  test('nullable elements are left alone', () {
    final out = _item();
    expect(out, isNot(contains(_check('e0', 'loose'))));
    expect(out, contains(_check('e0', 'rows')));
    expect(out, isNot(contains(_check('e1', 'rows'))));
  });

  test('a server does not check elements', () {
    expect(_item(mode: CodeGenerationMode.server), isNot(contains('"Item.names"')));
  });

  test('turning type null checks off turns this one off too', () {
    expect(_item(checks: false), isNot(contains('"Item.names"')));
  });
}
