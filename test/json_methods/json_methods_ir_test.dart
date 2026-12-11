import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_json_extension.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:test/test.dart';

const schema = '''
enum Color { RED GREEN }
interface Animal { name: String! }
type Dog implements Animal { name: String! color: Color! owner: Owner }
type Cat implements Animal { name: String! }
type Owner { name: String! }
union Pet = Dog | Cat
input DogInput { name: String! owner: OwnerInput color: Color }
input OwnerInput { name: String! }
type Query { dog(input: DogInput!): Dog  pet: Pet }
''';

GLParser parse(CodeGenerationMode mode, [String extra = '', bool store = false]) {
  final g = GLParser(mode: mode)..storeSerialization = store;
  g.parse(schema + extra);
  return g;
}

String methods(GLParser g, String name) {
  final token = g.types[name] ?? g.inputs[name] ?? g.interfaces[name]!;
  final m = g.jsonMethodsOf(token);
  return 'to=${m.to} from=${m.from}';
}

void main() {
  group('client defaults', () {
    final g = parse(CodeGenerationMode.client);

    test('types are read, never written', () {
      expect(methods(g, 'Dog'), 'to=false from=true');
      expect(methods(g, 'Owner'), 'to=false from=true');
    });

    test('inputs are written, never read', () {
      expect(methods(g, 'DogInput'), 'to=true from=false');
      expect(methods(g, 'OwnerInput'), 'to=true from=false');
    });

    test('interfaces and unions follow the types', () {
      expect(methods(g, 'Animal'), 'to=false from=true');
      expect(methods(g, 'Pet'), 'to=false from=true');
    });

    test('enums keep both', () {
      expect(g.jsonMethodsOf(g.enums['Color']!).to, isTrue);
      expect(g.jsonMethodsOf(g.enums['Color']!).from, isTrue);
    });
  });

  group('server defaults', () {
    final g = parse(CodeGenerationMode.server);

    test('types are written, inputs are read', () {
      expect(methods(g, 'Dog'), 'to=true from=false');
      expect(methods(g, 'DogInput'), 'to=false from=true');
      expect(methods(g, 'Animal'), 'to=true from=false');
    });
  });

  group('data layer', () {
    test('has neither by default', () {
      final g = parse(CodeGenerationMode.client, '', true);
      expect(methods(g, 'Dog'), 'to=false from=false');
      expect(methods(g, 'DogInput'), 'to=false from=false');
    });

    test('@glJson asks for them back', () {
      final g = GLParser(mode: CodeGenerationMode.client)..storeSerialization = true;
      g.parse('type Dog @glJson(toJson: true, fromJson: true) { name: String! }');
      expect(methods(g, 'Dog'), 'to=true from=true');
    });
  });

  group('@glJson', () {
    test('forces a method the default leaves out', () {
      final g = GLParser(mode: CodeGenerationMode.client);
      g.parse('type Owner @glJson(toJson: true) { name: String! }');
      expect(methods(g, 'Owner'), 'to=true from=true');
    });

    test('drops a method the default has', () {
      final g = GLParser(mode: CodeGenerationMode.client);
      g.parse('type Owner @glJson(fromJson: false) { name: String! }');
      expect(methods(g, 'Owner'), 'to=false from=false');
    });

    test('a forced method reaches what the class reads', () {
      final g = GLParser(mode: CodeGenerationMode.client);
      g.parse('''
type Dog @glJson(toJson: true) { name: String! owner: Owner }
type Owner { name: String! }
''');
      expect(methods(g, 'Owner'), contains('to=true'));
    });

    test('a forced method reaches the interface and its implementations', () {
      final g = GLParser(mode: CodeGenerationMode.client);
      g.parse('''
interface Animal { name: String! }
type Dog implements Animal @glJson(toJson: true) { name: String! }
type Cat implements Animal { name: String! }
''');
      expect(methods(g, 'Animal'), contains('to=true'));
      expect(methods(g, 'Cat'), contains('to=true'));
    });

    test('dropping what another class needs is an error', () {
      final g = GLParser(mode: CodeGenerationMode.client);
      expect(
          () => g.parse('''
type Dog { name: String! owner: Owner }
type Owner @glJson(fromJson: false) { name: String! }
type Query { dog: Dog }
'''),
          throwsA(isA<ParseException>()));
    });
  });
}
