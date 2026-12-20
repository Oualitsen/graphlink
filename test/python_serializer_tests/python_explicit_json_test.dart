import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/model/reserved_words.dart';
import 'package:graphlink/src/naming_convention.dart';
import 'package:graphlink/src/serializers/python/python_serializer.dart';
import 'package:test/test.dart';

GLParser _parser(String schema) =>
    GLParser(naming: NamingConvention.python, reservedWords: pythonReservedWords)..parse(schema);

String _input(String schema, String name) {
  final g = _parser(schema);
  return PythonSerializer(g).doSerializeInputDefinition(g.inputs[name]!);
}

String _type(String schema, String name) {
  final g = _parser(schema);
  return PythonSerializer(g).doSerializeTypeDefinition(g.types[name] ?? g.interfaces[name]!);
}

Iterable<String> lines(String s) => s.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty);

void main() {
  group('input', () {
    final out = _input('input UserInput @glJson(toJson: true, fromJson: true) { username: String agen: Int first_name: String! }', 'UserInput');

    test('to_json builds the wire object from the code names', () {
      expect(lines(out), containsAllInOrder([
        'def to_json(self) -> Dict[str, Any]:',
        'return {',
        '**({"username": self.username} if self.username is not None or "username" in self.model_fields_set else {}),',
        '**({"agen": self.agen} if self.agen is not None or "agen" in self.model_fields_set else {}),',
        '"first_name": self.first_name',
        '}',
      ]));
    });

    test('from_json reads the wire keys and builds the model', () {
      expect(lines(out), containsAllInOrder([
        '@classmethod',
        'def from_json(cls, json: Dict[str, Any]) -> "UserInput":',
        'return cls(',
        '**({"username": json["username"]} if "username" in json else {}),',
        '**({"agen": (None if json["agen"] is None else graph_link_json.expect_int(json["agen"], "UserInput.agen"))} if "agen" in json else {}),',
        'first_name=json["first_name"]',
        ')',
      ]));
    });

    test('a missing required key is reported with the type and the field before anything is built', () {
      expect(lines(out), containsAllInOrder([
        'def from_json(cls, json: Dict[str, Any]) -> "UserInput":',
        'if json.get("first_name") is None:',
        "raise ValueError('UserInput.first_name is missing or null in the response')",
        'return cls(',
      ]));
    });

    test('a type with only optional fields has no check', () {
      final optional = _input('input O @glJson(toJson: true, fromJson: true) { a: String b: Int }', 'O');
      expect(optional, isNot(contains('is missing or null')));
    });

    test('a field with a default is not required', () {
      final withDefault = _input('input D @glJson(toJson: true, fromJson: true) { a: Int! = 3 b: String! }', 'D');
      expect(withDefault, contains('D.b is missing or null'));
      expect(withDefault, isNot(contains('D.a is missing or null')));
      expect(lines(withDefault), contains('a=graph_link_json.expect_int(json.get("a", 3), "D.a"),'));
    });

    test('an input has no typename', () {
      expect(out, isNot(contains('__typename')));
    });

    test('nothing is left to pydantic hooks', () {
      expect(out, isNot(contains('model_validator')));
      expect(out, isNot(contains('model_serializer')));
      expect(out, isNot(contains('GL_TYPENAME')));
    });
  });

  group('reserved words', () {
    final out = _input('input I @glJson(toJson: true, fromJson: true) { class: String! return: Int! from: String }', 'I');

    test('the wire key stays and the code name gets the suffix', () {
      expect(lines(out), containsAll([
        '"class": self.class_,',
        '"return": self.return_,',
        '**({"from": self.from_} if self.from_ is not None or "from_" in self.model_fields_set else {})',
        'class_=json["class"],',
        'return_=graph_link_json.expect_int(json["return"], "I.return"),',
        '**({"from_": json["from"]} if "from" in json else {})',
      ]));
    });
  });

  group('type', () {
    const schema = '''
      enum Role { ADMIN USER }
      interface Node @glJson(toJson: true, fromJson: true) { id: ID! }
      type Address @glJson(toJson: true, fromJson: true) { zip: String }
      type User implements Node  @glJson(toJson: true, fromJson: true) {
        id: ID!
        role: Role!
        maybeRole: Role
        score: Float!
        address: Address
        addresses: [Address!]!
        grid: [[Role]]
        names: [String!]
      }
      type Query { user: User }
    ''';
    final out = _type(schema, 'User');

    test('to_json starts with the typename', () {
      expect(lines(out), containsAllInOrder([
        'def to_json(self) -> Dict[str, Any]:',
        'return {',
        '"__typename": "User",',
        '"id": self.id,',
      ]));
    });

    test('enums and nested types are converted by their own methods', () {
      expect(lines(out), containsAll([
        '"role": self.role.to_json(),',
        '**({"maybeRole": (None if self.maybe_role is None else self.maybe_role.to_json())} if self.maybe_role is not None or "maybe_role" in self.model_fields_set else {}),',
        '**({"address": (None if self.address is None else self.address.to_json())} if self.address is not None or "address" in self.model_fields_set else {}),',
        '"addresses": [e0.to_json() for e0 in self.addresses],',
      ]));
    });

    test('lists of lists are converted element by element', () {
      expect(out, contains('[(None if e1 is None else e1.to_json()) for e1 in e0]'));
    });

    test('plain lists are passed through', () {
      expect(lines(out), contains('**({"names": self.names} if self.names is not None or "names" in self.model_fields_set else {})'));
    });

    test('from_json converts enums, nested types and floats', () {
      expect(lines(out), containsAll([
        'role=Role.from_json(graph_link_json.expect_str(json["role"], "User.role")),',
        '**({"maybe_role": (None if json["maybeRole"] is None else Role.from_json(graph_link_json.expect_str(json["maybeRole"], "User.maybeRole")))} if "maybeRole" in json else {}),',
        'score=graph_link_json.expect_float(json["score"], "User.score"),',
        '**({"address": (None if json["address"] is None else Address.from_json(json["address"]))} if "address" in json else {}),',
        'addresses=[Address.from_json(e0) for e0 in json["addresses"]],',
        '**({"names": json["names"]} if "names" in json else {})',
      ]));
    });

    test('nested types are imported where from_json runs, because the module only imports them for type checking', () {
      expect(lines(out), containsAllInOrder([
        'def from_json(cls, json: Dict[str, Any]) -> "User":',
        'from ..types.address import Address',
        'return cls(',
      ]));
    });

    test('a self reference needs no import', () {
      final tree = _type('type Tree @glJson(toJson: true, fromJson: true) { id: ID! child: Tree } type Query { t: Tree }', 'Tree');
      expect(tree, isNot(contains('import Tree')));
      expect(lines(tree), contains('**({"child": (None if json["child"] is None else Tree.from_json(json["child"]))} if "child" in json else {})'));
    });
  });

  group('@oneOf', () {
    test('to_json leaves out the members that are not set', () {
      final out = _input('input Pet @oneOf { cat: String dog: String }', 'Pet');
      expect(lines(out), containsAllInOrder([
        'def to_json(self) -> Dict[str, Any]:',
        'return {k: v for k, v in {',
        '"cat": self.cat,',
        '"dog": self.dog',
        '}.items() if v is not None}',
      ]));
    });
  });

  group('interface', () {
    const schema = 'interface Node @glJson(toJson: true, fromJson: true) { id: ID! } type User implements Node @glJson(toJson: true, fromJson: true) { id: ID! } type Post implements Node @glJson(toJson: true, fromJson: true) { id: ID! }';

    test('from_json dispatches on __typename and rejects unknown ones', () {
      final out = _type(schema, 'Node');
      expect(lines(out), containsAllInOrder([
        'def from_json(cls, json: Dict[str, Any]) -> "Node":',
        'if cls is Node and "__typename" in json:',
        'typename = json["__typename"]',
        'target = _node_implementations().get(typename)',
        'if target is None:',
        'raise ValueError(f"Invalid type {typename}. {typename} does not implement Node or not defined")',
        'return target.from_json(json)',
        'return cls(',
        'id=json["id"]',
        ')',
      ]));
    });

    test('an interface has its own to_json, without a typename', () {
      final out = _type(schema, 'Node');
      expect(lines(out), containsAllInOrder([
        'def to_json(self) -> Dict[str, Any]:',
        'return {',
        '"id": self.id',
        '}',
      ]));
    });

    test('a synthetic implementation is returned directly', () {
      final g = GLParser(naming: NamingConvention.python, reservedWords: pythonReservedWords, generateAllFieldsFragments: true)
        ..parse(r'''
          type Query { node(id: ID!): Node }
          interface Node @glJson(toJson: true, fromJson: true) { id: ID! }
          type Article implements Node  @glJson(toJson: true, fromJson: true) { id: ID! title: String! }
          query q($id: ID!) { node(id: $id) { id } }
        ''');
      final synthetic = g.projectedInterfaces.values.firstWhere((i) => i.syntheticImplementation != null);
      final out = PythonSerializer(g).codec.syntheticInterfaceFromJson(synthetic);
      expect(lines(out), containsAllInOrder([
        '@classmethod',
        'if cls is ${synthetic.codeName}:',
        'return ${synthetic.syntheticImplementation!.codeName}.from_json(json)',
      ]));
    });
  });
}
