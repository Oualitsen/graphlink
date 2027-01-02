import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:graphlink/src/serializers/java/java_serializer.dart';
import 'package:graphlink/src/serializers/kotlin/kotlin_serializer.dart';
import 'package:graphlink/src/serializers/python/python_serializer.dart';
import 'package:graphlink/src/serializers/typescript/typescript_serializer.dart';
import 'package:test/test.dart';

const _schema = '''
type OutOfStock @glError { code: String! sku: String left: Int @glIncludeNulls }
type Query { buy: String @glThrows(errors: ["OutOfStock"]) }
''';

void main() {
  final g = GLParser(mode: CodeGenerationMode.server)..parse(_schema);
  final error = g.errors['OutOfStock']!;

  test('the error a server writes leaves a null out unless the field carries the directive', () {
    final java = JavaSerializer(g, importPrefix: 'x').serializeErrorDefinition(error);
    expect(java, contains('if (sku != null)'));
    expect(java, isNot(contains('if (left != null)')));

    final kotlin = KotlinSerializer(g, importPrefix: 'x').serializeErrorDefinition(error);
    expect(kotlin, contains('this.sku?.let {'));
    expect(kotlin, isNot(contains('this.left?.let {')));

    final python = PythonSerializer(g).serializeErrorDefinition(error);
    expect(python, contains('if self.sku is not None else {}'));
    expect(python, isNot(contains('self.left is not None')));

    final typescript = TypeScriptSerializer(g, importPrefix: '').serializeErrorDefinition(error);
    expect(typescript, contains('this.sku != null'));
    expect(typescript, contains('this.left ?? null'));
  });
}
