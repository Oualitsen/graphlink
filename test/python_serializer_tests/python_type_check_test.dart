import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:graphlink/src/serializers/python/python_serializer.dart';
import 'package:test/test.dart';

const _schema = '''
scalar Long
enum Status { ACTIVE ARCHIVED }
type Item {
  count: Int!
  total: Long
  ratio: Float!
  done: Boolean
  grid: [[Int!]!]!
  status: Status!
  history: [Status!]!
  previous: Status
}
''';

String _serialize(CodeGenerationMode mode) {
  final g = GLParser(mode: mode)..parse(_schema);
  return PythonSerializer(g, typeMapOverrides: {'Long': 'int'}).doSerializeTypeDefinition(g.types['Item']!);
}

void main() {
  group('client', () {
    late String out;
    setUpAll(() => out = _serialize(CodeGenerationMode.client));

    test('numbers and booleans are not coerced by pydantic', () {
      expect(out, contains('graph_link_json.expect_int(json["count"], "Item.count")'));
      expect(out, contains('graph_link_json.expect_int(json.get("total"), "Item.total")'));
      expect(out, contains('graph_link_json.expect_float(json["ratio"], "Item.ratio")'));
      expect(out, contains('graph_link_json.expect_bool(json.get("done"), "Item.done")'));
    });

    test('nested list elements are checked', () {
      expect(out, contains('graph_link_json.expect_int(e1, "Item.grid")'));
    });

    test('a required enum and enum list elements reject null before the unknown fallback', () {
      expect(out, contains('Status.from_json(graph_link_json.expect_str(json["status"], "Item.status"))'));
      expect(out, contains('Status.from_json(graph_link_json.expect_str(e0, "Item.history"))'));
    });

    test('a nullable enum is only checked when present', () {
      expect(out,
          contains('(None if json.get("previous") is None else Status.from_json(graph_link_json.expect_str(json.get("previous"), "Item.previous")))'));
    });
  });

  test('server output is not checked', () {
    expect(_serialize(CodeGenerationMode.server), isNot(contains('graph_link_json.')));
  });
}
