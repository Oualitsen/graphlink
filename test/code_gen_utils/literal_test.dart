import 'package:graphlink/src/dart_code_gen_utils.dart';
import 'package:graphlink/src/go_code_gen_utils.dart';
import 'package:graphlink/src/java_code_gen_utils.dart';
import 'package:graphlink/src/kotlin_code_gen_utils.dart';
import 'package:graphlink/src/python_code_gen_utils.dart';
import 'package:test/test.dart';

void main() {
  const nested = {
    'a': [1, 'x"y', null],
    'b': {'c': true},
  };

  test('dart', () {
    final utils = DartCodeGenUtils();
    expect(utils.literal(null), 'null');
    expect(utils.literal(r'a$b'), r"'a\$b'");
    expect(utils.literal(nested), "<String, dynamic>{'a': <dynamic>[1, 'x\"y', null], 'b': <String, dynamic>{'c': true}}");
  });

  test('java', () {
    final utils = JavaCodeGenUtils();
    expect(utils.literal(null), 'null');
    expect(utils.literal('x"y'), r'"x\"y"');
    expect(utils.literal(3000000000), '3000000000L');
    expect(utils.literal(nested), 'GLDoc.of("a", Arrays.<Object>asList(1, "x\\"y", null), "b", GLDoc.of("c", true))');
  });

  test('kotlin', () {
    final utils = KotlinCodeGenUtils();
    expect(utils.literal(null), 'null');
    expect(utils.literal(r'a$b'), r'"a\$b"');
    expect(utils.literal(nested), 'mapOf<String, Any?>("a" to listOf<Any?>(1, "x\\"y", null), "b" to mapOf<String, Any?>("c" to true))');
  });

  test('python', () {
    final utils = PythonCodeGenUtils();
    expect(utils.literal(null), 'None');
    expect(utils.literal('x"y'), r'"x\"y"');
    expect(utils.literal(nested), '{"a": [1, "x\\"y", None], "b": {"c": True}}');
  });

  test('go', () {
    final utils = GoCodeGenUtils();
    expect(utils.literal(null), 'nil');
    expect(utils.literal('x"y'), r'"x\"y"');
    expect(utils.literal(nested), 'map[string]any{"a": []any{1, "x\\"y", nil}, "b": map[string]any{"c": true}}');
  });
}
