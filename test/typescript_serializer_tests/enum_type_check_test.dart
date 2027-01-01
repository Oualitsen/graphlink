import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/typescript/typescript_serializer.dart';
import 'package:test/test.dart';

const _schema = '''
enum Status { ACTIVE ARCHIVED }
type Item { status: Status! previous: Status history: [Status!]! }
''';

void main() {
  late String out;

  setUpAll(() {
    final g = GLParser()..parse(_schema);
    out = TypeScriptSerializer(g, importPrefix: '').doSerializeTypeDefinition(g.types['Item']!);
  });

  test('a required enum rejects a missing value before the unknown fallback', () {
    expect(out, contains('status: Status.fromJson(GraphLinkJson.expectString(json["status"], "Item.status"))'));
  });

  test('a nullable enum is only checked when present', () {
    expect(out,
        contains('json["previous"] != null ? Status.fromJson(GraphLinkJson.expectString(json["previous"], "Item.previous")) : null'));
  });

  test('enum list elements are checked', () {
    expect(out, contains('Status.fromJson(GraphLinkJson.expectString(e0, "Item.history"))'));
  });

  test('the unknown value of an enum fails with a plain error and needs no store runtime', () {
    final g = GLParser(tolerantEnums: true)..parse(_schema);
    final status = TypeScriptSerializer(g, importPrefix: '').doSerializeEnumDefinition(g.enums['Status']!);
    expect(status, contains('throw new Error(`Status.unknownValue__ cannot be serialized`);'));
    expect(status, isNot(contains('GLDbException')));
  });
}
