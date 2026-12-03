import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/typescript/typescript_serializer.dart';
import 'package:test/test.dart';

const _schema = '''
scalar Long
type Counter { visits: Long! total: Long history: [Long!]! count: Int! }
''';

void main() {
  late String out;

  setUpAll(() {
    final g = GLParser()..parse(_schema);
    final serializer = TypeScriptSerializer(g, importPrefix: '', typeMapOverrides: {'Long': 'number'});
    out = serializer.doSerializeTypeDefinition(g.types['Counter']!);
  });

  test('a Long rejects a fraction but allows values beyond 2^53', () {
    expect(out, contains('visits: GraphLinkJson.expectWholeNumber(json["visits"], "Counter.visits")'));
    expect(out, contains('GraphLinkJson.expectWholeNumber(json["total"], "Counter.total")'));
  });

  test('Long list elements get the same check as scalar fields', () {
    expect(out, matches(RegExp(r'history: .*expectWholeNumber')));
  });

  test('an Int still requires a safe integer', () {
    expect(out, contains('count: GraphLinkJson.expectInteger(json["count"], "Counter.count")'));
  });
}
