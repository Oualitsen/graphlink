import 'package:graphlink/src/code_gen_utils.dart';
import 'package:graphlink/src/dart_code_gen_utils.dart';
import 'package:graphlink/src/go_code_gen_utils.dart';
import 'package:graphlink/src/java_code_gen_utils.dart';
import 'package:graphlink/src/kotlin_code_gen_utils.dart';
import 'package:graphlink/src/python_code_gen_utils.dart';
import 'package:graphlink/src/swift_code_gen_utils.dart';
import 'package:graphlink/src/typescript_code_gen_utils.dart';
import 'package:test/test.dart';

void main() {
  const prefix = Interpolation('prefix');
  const column = Interpolation('column');

  final expected = <String, CodeGenUtilsBase>{
    r"'${prefix}bed_$column'": DartCodeGenUtils(),
    r'"${prefix}bed_$column"': KotlinCodeGenUtils(),
    r'`${prefix}bed_${column}`': TypeScriptCodeGenUtils(),
    r'"\(prefix)bed_\(column)"': SwiftCodeGenUtils(),
    'f"{prefix}bed_{column}"': PythonCodeGenUtils(),
    'prefix + "bed_" + column': GoCodeGenUtils(),
    '"" + prefix + "bed_" + column': JavaCodeGenUtils(),
  };

  expected.forEach((text, utils) {
    test('${utils.runtimeType} interpolates', () {
      expect(utils.interpolate([prefix, 'bed_', column]), text);
    });
  });

  test('an identifier is bare unless the text after it continues it', () {
    expect(DartCodeGenUtils().interpolate([prefix, 'floor']), r"'${prefix}floor'");
    expect(DartCodeGenUtils().interpolate([prefix, '.floor']), r"'$prefix.floor'");
  });

  test('a text expression needs no leading empty string when the concatenation starts with it', () {
    const text = Interpolation('prefix', isText: true);
    expect(JavaCodeGenUtils().interpolate([text, 'bed_', column]), 'prefix + "bed_" + column');
  });
}
