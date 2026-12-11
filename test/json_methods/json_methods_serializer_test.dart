import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:graphlink/src/serializers/dart/dart_serializer.dart';
import 'package:graphlink/src/serializers/gl_serializer.dart';
import 'package:graphlink/src/serializers/go/go_serializer.dart';
import 'package:graphlink/src/serializers/java/java_serializer.dart';
import 'package:graphlink/src/serializers/kotlin/kotlin_serializer.dart';
import 'package:graphlink/src/serializers/python/python_serializer.dart';
import 'package:graphlink/src/serializers/swift/swift_serializer.dart';
import 'package:graphlink/src/serializers/typescript/typescript_serializer.dart';
import 'package:test/test.dart';

const schema = '''
type Query { a(i: Item!): Thing }
type Thing { name: String! }
input Item { name: String! }
type Forced @glJson(toJson: true) { name: String! }
''';

class _Lang {
  final GLSerializer Function(GLParser) build;
  final RegExp to;
  final RegExp from;
  const _Lang(this.build, this.to, this.from);
}

final serializers = <String, _Lang>{
  'Java': _Lang((g) => JavaSerializer(g, importPrefix: ''), RegExp(r'\btoJson\('), RegExp(r'\bfromJson\(')),
  'Kotlin': _Lang((g) => KotlinSerializer(g, importPrefix: ''), RegExp(r'fun toJson\('), RegExp(r'fun fromJson\(')),
  'Dart': _Lang((g) => DartSerializer(g, importPrefix: ''), RegExp(r'toJson\('), RegExp(r'fromJson\(')),
  'Swift': _Lang((g) => SwiftSerializer(g, importPrefix: ''), RegExp(r'func toJson\('), RegExp(r'func fromJson\(')),
  'TypeScript': _Lang((g) => TypeScriptSerializer(g, importPrefix: ''), RegExp(r'function toJson\('), RegExp(r'function fromJson\(')),
  'Python': _Lang((g) => PythonSerializer(g, importPrefix: ''), RegExp(r'def to_json\('), RegExp(r'def from_json\(')),
  'Go': _Lang((g) => GoSerializer(g, importPrefix: ''), RegExp(r'\) ToJson\('), RegExp(r'func \w+FromJson\(')),
};

void main() {
  for (final entry in serializers.entries) {
    group(entry.key, () {
      final build = entry.value.build;
      final to = entry.value.to;
      final from = entry.value.from;

      GLParser parse(CodeGenerationMode mode) => GLParser(mode: mode)..parse(schema);

      test('a client reads types and writes inputs', () {
        final g = parse(CodeGenerationMode.client);
        final s = build(g);
        final type = s.serializeTypeDefinition(g.types['Thing']!);
        final input = s.serializeInputDefinition(g.inputs['Item']!);
        expect(to.hasMatch(type), isFalse);
        expect(from.hasMatch(type), isTrue);
        expect(to.hasMatch(input), isTrue);
        expect(from.hasMatch(input), isFalse);
      });

      test('a server writes types and reads inputs', () {
        final g = parse(CodeGenerationMode.server);
        final s = build(g);
        final type = s.serializeTypeDefinition(g.types['Thing']!);
        final input = s.serializeInputDefinition(g.inputs['Item']!);
        expect(to.hasMatch(type), isTrue);
        expect(from.hasMatch(type), isFalse);
        expect(to.hasMatch(input), isFalse);
        expect(from.hasMatch(input), isTrue);
      });

      test('@glJson brings the other method back', () {
        final g = parse(CodeGenerationMode.client);
        final forced = build(g).serializeTypeDefinition(g.types['Forced']!);
        expect(to.hasMatch(forced), isTrue);
        expect(from.hasMatch(forced), isTrue);
      });
    });
  }
}
