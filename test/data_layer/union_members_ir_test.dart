import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';
import 'package:test/test.dart';

const schema = '''
scalar DateTime
scalar Instant
enum Status { ON OFF }
type User @glEntity {
  id: ID! @glId
  age: Int
  status: Status
  created: DateTime
  seen: Instant
  tags: [String!]
  address: Address
  previous: [Address!]
}
type Address { city: String }
input AddressInput { city: String }
input UserFilter @glFilter(entity: "User") {
  age: Int
  status: Status
  created: DateTime
  seen: Instant
  tags: String
  address: AddressFilter
}
input AddressFilter @glFilter(entity: "Address") { city: String }
input UserPatch @glPatch(entity: "User") {
  age: Int
  created: DateTime
  seen: Instant
  tags: [String!]
  address: AddressInput
  previous: [AddressInput!]
}
type Query { a: String }
''';

GLParser parse(String language) {
  final config = GeneratorConfig.fromJson({
    'typeMappings': {'DateTime': 'string', 'Instant': 'Date'},
    'mongodbConfig': {
      language: {'packageName': 'com.example.db', 'moduleName': 'app'}
    },
  });
  return createGrammar(config)..parse(schema);
}

List<String> membersOf(GLParser parser, String input) => parser.inputs[input]!.fields.map((f) {
      final other = parser.unionTypeOf(f);
      return other == null ? f.name.token : '${f.name.token}|${other.token}';
    }).toList();

void main() {
  group('a target without unions', () {
    late GLParser parser;
    setUpAll(() => parser = parse('java'));

    test('keeps two filter members', () {
      expect(membersOf(parser, 'UserFilter'), containsAllInOrder(['age', 'ageFilter', 'status', 'statusFilter']));
    });

    test('keeps two patch members', () {
      expect(membersOf(parser, 'UserPatch'), containsAllInOrder(['age', 'ageUpdate']));
    });
  });

  group('TypeScript merges what it can tell apart at runtime', () {
    late GLParser parser;
    setUpAll(() => parser = parse('typescript'));

    test('in filters: plain scalars and enums, not a scalar mapped to an object', () {
      expect(membersOf(parser, 'UserFilter'), [
        'age|GLIntFilter',
        'status|GLStatusFilter',
        'created|GLDateTimeFilter',
        'seen',
        'seenFilter',
        'tags|GLStringListFilter',
        'address',
        'and',
        'or',
        'not',
      ]);
    });

    test('in patches: plain scalars and lists, not objects', () {
      expect(membersOf(parser, 'UserPatch'), [
        'age|GLIntUpdate',
        'created|GLDateTimeUpdate',
        'seen',
        'seenUpdate',
        'tags|GLStringListUpdate',
        'address',
        'addressUpdate',
        'previous|GLAddressInputListUpdate',
      ]);
    });

    test('the other type of a merged member is an import dependency', () {
      final filterDeps = parser.inputs['UserFilter']!.getImportDependecies(parser).map((d) => d.token);
      expect(filterDeps, containsAll(['GLIntFilter', 'GLStatusFilter', 'GLDateTimeFilter', 'GLStringListFilter']));
      final patchDeps = parser.inputs['UserPatch']!.getImportDependecies(parser).map((d) => d.token);
      expect(patchDeps, containsAll(['GLIntUpdate', 'GLDateTimeUpdate', 'GLStringListUpdate', 'GLAddressInputListUpdate']));
    });

    test('a merged member keeps its kind and value type', () {
      final age = parser.inputs['UserFilter']!.getFieldByName('age')!;
      expect(parser.filterMemberOf(age)!.kind, GLFilterMemberKind.equality);
      expect(age.type.token, 'Int');
      final patched = parser.inputs['UserPatch']!.getFieldByName('age')!;
      final member = parser.patchMemberOf(patched)!;
      expect(member.kind, GLPatchMemberKind.set);
      expect(member.alternative!.kind, GLPatchMemberKind.update);
    });
  });

  group('Python merges everything', () {
    late GLParser parser;
    setUpAll(() => parser = parse('python'));

    test('in filters', () {
      expect(membersOf(parser, 'UserFilter'), contains('seen|GLInstantFilter'));
      expect(membersOf(parser, 'UserFilter'), isNot(contains('seenFilter')));
    });

    test('in patches, embedded objects included', () {
      expect(membersOf(parser, 'UserPatch'), [
        'age|GLIntUpdate',
        'created|GLDateTimeUpdate',
        'seen|GLInstantUpdate',
        'tags|GLStringListUpdate',
        'address|GLAddressUpdate',
        'previous|GLAddressInputListUpdate',
      ]);
      final address = parser.inputs['UserPatch']!.getFieldByName('address')!;
      expect(parser.patchMemberOf(address)!.kind, GLPatchMemberKind.replace);
      expect(parser.patchMemberOf(address)!.alternative!.kind, GLPatchMemberKind.unset);
    });
  });
}
