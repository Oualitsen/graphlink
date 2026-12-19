import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/java/java_serializer.dart';
import 'package:graphlink/src/serializers/json_codec.dart';
import 'package:test/test.dart';

const _schema = '''
enum Status { ON OFF }
type Tag { name: String! }
type Item { status: Status! tag: Tag }
type Query { item: Item! }
''';

void main() {
  final g = GLParser()..parse(_schema);
  final codec = JavaSerializer(g, importPrefix: 'com.ex').codec;
  final item = g.types['Item']!;
  final status = item.fields.firstWhere((f) => f.name.token == 'status');

  test('one codec writes a value in the wire form and in the store form', () {
    expect(codec.toExpr(status.type, 'status'), 'status.toJson()');
    expect(codec.toExpr(status.type, 'status', scope: const GLCodecScope.store()), 'status.toStore()');
  });

  test('one codec reads a value from the wire form and from the store form', () {
    expect(codec.fromExpr(status.type, 'v'), 'Status.fromJson((String)v)');
    expect(codec.fromExpr(status.type, 'v', scope: const GLCodecScope.store()), 'Status.fromStore((String)v)');
  });

  test('a store scope names the method of its form', () {
    final fields = item.getSerializableFields(g.mode);
    expect(codec.toMethod(fields, item), contains('public Map<String, Object> toJson()'));
    expect(codec.fromMethod(fields, 'Item', item, scope: const GLCodecScope.store()),
        contains('public static Item fromStore(Map<String, Object> json)'));
  });

  test('an enum the store does not hold has no store methods', () {
    final methods = codec.enumMethods(g.enums['Status']!).join('\n');
    expect(methods, contains('fromJson'));
    expect(methods, contains('toJson'));
    expect(methods, isNot(contains('toStore')));
  });

  test('the wire form of a type carries no store tag', () {
    final scope = codec.forField(const GLCodecScope(), status);
    expect(scope.tag, isNull);
    expect(scope.storing, isFalse);
  });
}
