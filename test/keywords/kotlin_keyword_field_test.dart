import 'package:graphlink/src/serializers/kotlin/kotlin_serializer.dart';
import 'package:test/test.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/model/reserved_words.dart';

/// `object` is a hard keyword in Kotlin (unlike `default`, which is fine in
/// Kotlin). A field named `object` must be emitted as `object_`, while the
/// JSON wire key stays the original `object`.
void main() {
  test("keyword field is sanitized in decl/toJson/fromJson, wire preserved", () {
    const schema = '''
      input FilterInput @glJson(toJson: true, fromJson: true) {
        object: String
        name: String
      }
    ''';

    final GLParser g = GLParser(reservedWords: kotlinReservedWords);
    g.parse(schema);

    final input = g.inputs["FilterInput"]!;
    final serializer =
        KotlinSerializer(g, importPrefix: "");
    final out = serializer.doSerializeInputDefinition(input);

    // declared property uses the safe identifier.
    expect(out, contains("object_"));
    expect(out, isNot(contains("val object:")));

    // toJson: wire key stays `object`, value reads the safe identifier.
    expect(out, contains('this.object_?.let { glJson__["object"] = it }'));
    expect(out, contains('this.name?.let { glJson__["name"] = it }'));

    // fromJson: named constructor arg uses safe identifier, wire key original.
    expect(out, contains('object_ = '));
    expect(out, contains('map["object"]'));
  });

  test("sanitized name avoids collision with an existing field", () {
    const schema = '''
      input FilterInput @glJson(toJson: true, fromJson: true) {
        object: String
        object_: String
      }
    ''';

    final GLParser g = GLParser(reservedWords: kotlinReservedWords);
    g.parse(schema);

    final input = g.inputs["FilterInput"]!;
    final serializer =
        KotlinSerializer(g, importPrefix: "");
    final out = serializer.doSerializeInputDefinition(input);

    expect(out, contains('this.object_2?.let { glJson__["object"] = it }'));
    expect(out, contains('this.object_?.let { glJson__["object_"] = it }'));
  });

  test("type (data class) keyword field is sanitized, wire preserved", () {
    const schema = '''
      type Expression @glJson(toJson: true, fromJson: true) {
        object: String
        name: String
      }
    ''';

    final GLParser g = GLParser(reservedWords: kotlinReservedWords);
    g.parse(schema);

    final type = g.types["Expression"]!;
    final serializer =
        KotlinSerializer(g, importPrefix: "");
    final out = serializer.doSerializeTypeDefinition(type);
    print(out);
    expect(out, contains("object_"));
    expect(out, isNot(contains("val object:")));
    expect(out, contains('this.object_?.let { glJson__["object"] = it }'));
    expect(out, contains('object_ = '));
    expect(out, contains('map["object"]'));
  });

  test("interface property for a keyword field is sanitized", () {
    const schema = '''
      interface ExpressionInterface @glJson(toJson: true, fromJson: true) {
        object: String
        name: String
      }

      type Expression implements ExpressionInterface  @glJson(toJson: true, fromJson: true) {
        object: String
        name: String
      }
    ''';

    final GLParser g = GLParser(reservedWords: kotlinReservedWords);
    g.parse(schema);

    final iface = g.interfaces["ExpressionInterface"]!;
    final serializer =
        KotlinSerializer(g, importPrefix: "");
    final out = serializer.doSerializeTypeDefinition(iface);

    expect(out, contains("val object_:"));
    expect(out, isNot(contains("val object:")));
  });

  test("leading underscore: _links -> links_", () {
    const schema = '''
      input ProductInput @glJson(toJson: true, fromJson: true) {
        _links: String
        name: String
      }
    ''';

    final GLParser g = GLParser(reservedWords: kotlinReservedWords);
    g.parse(schema);

    final input = g.inputs["ProductInput"]!;
    final serializer =
        KotlinSerializer(g, importPrefix: "");
    final out = serializer.doSerializeInputDefinition(input);

    // property: leading underscore moved to end.
    expect(out, contains("links_"));
    expect(out, contains("name"));

    // toJson: wire key stays `_links`.
    expect(out, contains('this.links_?.let { glJson__["_links"] = it }'));
    expect(out, contains('this.name?.let { glJson__["name"] = it }'));

    // fromJson: wire key original, safe identifier.
    expect(out, contains('links_ = '));
    expect(out, contains('map["_links"]'));
  });
}
