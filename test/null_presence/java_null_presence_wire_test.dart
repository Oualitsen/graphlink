import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/generators/database_generator.dart';
import 'package:graphlink/src/generators/java_client_generator.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/serializers/code_generation_mode.dart';
import 'package:graphlink/src/serializers/java/java_serializer.dart';
import 'package:test/test.dart';

const schema = '''
enum Color { RED GREEN }
type Sub @glJson(toJson: true, fromJson: true) { a: Int }
type User @glJson(toJson: true, fromJson: true) { id: ID! name: String color: Color tags: [String!] sub: Sub limit: Int }
type Plain { id: ID! }
input UserFilter @glJson(toJson: true, fromJson: true) { id: ID! name: String limit: Int = 10 color: Color tags: [String!] sub: UserFilter }
input Pick @oneOf @glJson(toJson: true, fromJson: true) { a: String b: Int }
type Query { user(f: UserFilter, p: Pick): User plain: Plain }
''';

const storeSchema = '''
type User @glEntity(name: "users") {
  id: ID! @glId
  name: String
  tags: [String!]
  address: Address @glField(storage: COLUMNS)
}
type Address { street: String! city: String }
input AddressInput { street: String! city: String }
input UserFilter @glFilter(entity: "User") { id: ID name: String }
input UserInput { name: String address: AddressInput }
extend type Query { findUsers(filter: UserFilter): [User!]! @glData(entity: "User") }
extend type Mutation { createUser(user: UserInput!): ID! @glData(entity: "User") }
''';

Iterable<String> lines(String s) => s.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty);

const helper = r'''
import java.util.*;

public class T {
  public static Map<String, Object> map(Object... kv) {
    Map<String, Object> out = new HashMap<>();
    for (int i = 0; i < kv.length; i += 2) {
      out.put((String) kv[i], kv[i + 1]);
    }
    return out;
  }

  public static String show(Object value) {
    if (value == null) {
      return "null";
    }
    if (value instanceof Map) {
      StringBuilder out = new StringBuilder("{");
      boolean first = true;
      for (Object key : new TreeSet<Object>(((Map<?, ?>) value).keySet())) {
        out.append(first ? "" : ",").append("\"").append(key).append("\":").append(show(((Map<?, ?>) value).get(key)));
        first = false;
      }
      return out.append("}").toString();
    }
    if (value instanceof List) {
      StringBuilder out = new StringBuilder("[");
      boolean first = true;
      for (Object item : (List<?>) value) {
        out.append(first ? "" : ",").append(show(item));
        first = false;
      }
      return out.append("]").toString();
    }
    if (value instanceof Number || value instanceof Boolean) {
      return value.toString();
    }
    return "\"" + value + "\"";
  }

  public static void print(Map<String, Object> out) {
    System.out.println(show(out));
  }
}
''';

const immutableScript = r'''
import java.util.*;
import t.types.*;
import t.inputs.*;
import t.enums.*;

public class Main {
  public static void main(String[] args) {
    Map<String, Object> out = new LinkedHashMap<>();
    out.put("omitted", UserFilter.builder().id("1").build().toJson());
    out.put("null", UserFilter.builder().id("1").name(null).build().toJson());
    out.put("value", UserFilter.builder().id("1").name("a").build().toJson());
    out.put("valueThenNull", UserFilter.builder().id("1").name("a").name(null).build().toJson());
    out.put("nullThenValue", UserFilter.builder().id("1").name(null).name("a").build().toJson());
    out.put("enumNull", UserFilter.builder().id("1").color(null).build().toJson());
    out.put("listNull", UserFilter.builder().id("1").tags(null).build().toJson());
    out.put("nestedNull", UserFilter.builder().id("1").sub(null).build().toJson());
    out.put("nestedOmitted", UserFilter.builder().id("1").sub(UserFilter.builder().id("2").build()).build().toJson());
    out.put("ctor", new UserFilter("1", null, 5, null, null, null).toJson());
    out.put("defaultOmitted", UserFilter.builder().id("1").build().getLimit());
    out.put("defaultNull", UserFilter.builder().id("1").limit(null).build().getLimit());
    out.put("defaultCtorNull", new UserFilter("1", null, null, null, null, null).getLimit());
    out.put("fromEmpty", UserFilter.fromJson(T.map("id", "1")).toJson());
    out.put("fromNull", UserFilter.fromJson(T.map("id", "1", "name", null, "limit", null, "tags", null)).toJson());
    out.put("fromDefault", UserFilter.fromJson(T.map("id", "1")).getLimit());
    out.put("fromDefaultNull", UserFilter.fromJson(T.map("id", "1", "limit", null)).getLimit());
    out.put("toBuilderOmitted", UserFilter.builder().id("1").build().toBuilder().build().toJson());
    out.put("toBuilderNull", UserFilter.builder().id("1").name(null).build().toBuilder().build().toJson());
    out.put("toBuilderChange", UserFilter.builder().id("1").name(null).build().toBuilder().name("b").build().toJson());
    out.put("userFromEmpty", User.fromJson(T.map("id", "1")).toJson());
    out.put("userFromNull", User.fromJson(T.map("id", "1", "name", null, "sub", null, "tags", null, "color", null)).toJson());
    out.put("userFromValues", User.fromJson(T.map("id", "1", "name", "n", "sub", T.map("a", 1), "tags", Arrays.asList("x"), "color", "RED")).toJson());
    out.put("userToBuilder", User.fromJson(T.map("id", "1", "name", null)).toBuilder().build().toJson());
    out.put("oneOf", Pick.builder().a("x").build().toJson());
    T.print(out);
  }
}
''';

const mutableScript = r'''
import java.util.*;
import t.types.*;
import t.inputs.*;

public class Main {
  public static void main(String[] args) {
    Map<String, Object> out = new LinkedHashMap<>();
    User omitted = new User();
    omitted.setId("1");
    out.put("typeOmitted", omitted.toJson());
    User nulled = new User();
    nulled.setId("1");
    nulled.setName(null);
    out.put("typeNull", nulled.toJson());
    User reset = new User();
    reset.setId("1");
    reset.setName(null);
    reset.setName("a");
    out.put("typeNullThenValue", reset.toJson());
    User valueThenNull = new User();
    valueThenNull.setId("1");
    valueThenNull.setName("a");
    valueThenNull.setName(null);
    out.put("typeValueThenNull", valueThenNull.toJson());
    UserFilter filter = new UserFilter();
    filter.setId("1");
    out.put("inputOmitted", filter.toJson());
    out.put("inputDefault", filter.getLimit());
    filter.setLimit(null);
    out.put("inputLimitNull", filter.toJson());
    out.put("builder", UserFilter.builder().id("1").name(null).build().toJson());
    out.put("fromEmpty", UserFilter.fromJson(T.map("id", "1")).toJson());
    out.put("fromNull", UserFilter.fromJson(T.map("id", "1", "name", null)).toJson());
    T.print(out);
  }
}
''';

const storeScript = r'''
import java.util.*;
import t.types.*;
import t.inputs.*;
import t.client.GLStore;

public class Main {
  static Map<String, Object> oid() {
    return T.map("$glOid", "5f1d7f3e8f1b2c3d4e5f6a7b");
  }

  static Map<String, Object> stored(Object... kv) {
    Map<String, Object> out = T.map("_id", oid());
    out.putAll(T.map(kv));
    return out;
  }

  public static void main(String[] args) {
    String id = "5f1d7f3e8f1b2c3d4e5f6a7b";
    Map<String, Object> out = new LinkedHashMap<>();
    out.put("entityOmitted", User.builder().id(id).build().toStore());
    out.put("entityNull", User.builder().id(id).name(null).build().toStore());
    out.put("entityValue", User.builder().id(id).name("n").build().toStore());
    out.put("entityListNull", User.builder().id(id).tags(null).build().toStore());
    out.put("entityFromMissing", User.fromStore(stored()).toStore());
    out.put("entityFromNull", User.fromStore(stored("name", null)).toStore());
    out.put("entityFromValue", User.fromStore(stored("name", "n")).toStore());
    out.put("entityToBuilderNull", User.builder().id(id).name(null).build().toBuilder().build().toStore());
    out.put("entityToBuilderOmitted", User.builder().id(id).build().toBuilder().build().toStore());
    out.put("columnsOmitted", User.builder().id(id).build().toStore());
    out.put("columnsNull", User.builder().id(id).address(null).build().toStore());
    out.put("columnsValue", User.builder().id(id).address(Address.builder().street("s").city("c").build()).build().toStore());
    out.put("columnsFromMissing", User.fromStore(stored()).toStore());
    out.put("columnsFromNull", User.fromStore(stored("address_street", null, "address_city", null)).toStore());
    out.put("columnsFromValue", User.fromStore(stored("address_street", "s", "address_city", "c")).toStore());
    out.put("columnsToBuilderNull", User.builder().id(id).address(null).build().toBuilder().build().toStore());
    out.put("inputOmitted", UserInput.builder().build().toStore());
    out.put("inputNull", UserInput.builder().name(null).build().toStore());
    out.put("inputValue", UserInput.builder().name("n").build().toStore());
    out.put("inputColumnsOmitted", UserInput.builder().build().toStore());
    out.put("inputColumnsNull", UserInput.builder().address(null).build().toStore());
    out.put("inputColumnsValue", UserInput.builder().address(AddressInput.builder().street("s").build()).build().toStore());
    out.put("hasPrefix", GLStore.hasPrefix(T.map("address_x", 1), "address_"));
    out.put("hasNoPrefix", GLStore.hasPrefix(T.map("name", 1), "address_"));
    T.print(out);
  }
}
''';

Map<String, dynamic> compileAndRun(Directory directory, List<String> sources, String main) {
  File('${directory.path}/T.java').writeAsStringSync(helper);
  File('${directory.path}/Main.java').writeAsStringSync(main);
  final classes = Directory('${directory.path}/classes')..createSync();
  final compile = Process.runSync(
      'javac', ['--release', '8', '-nowarn', '-d', classes.path, ...sources, '${directory.path}/T.java', '${directory.path}/Main.java'],
      workingDirectory: directory.path);
  expect(compile.exitCode, 0, reason: '${compile.stderr}${compile.stdout}');
  final run = Process.runSync('java', ['-cp', classes.path, 'Main']);
  expect(run.exitCode, 0, reason: '${run.stderr}${run.stdout}');
  return jsonDecode((run.stdout as String).trim().split('\n').last) as Map<String, dynamic>;
}

List<String> javaFiles(Directory root, List<String> folders) => [
      for (final folder in folders)
        if (Directory('${root.path}/$folder').existsSync())
          for (final file in Directory('${root.path}/$folder').listSync().whereType<File>())
          if (file.path.endsWith('.java')) file.path,
    ];

Future<Directory> generate(Map<String, dynamic> config, String source, {required bool database}) async {
  final directory = Directory.systemTemp.createTempSync('java_null_presence');
  await Isolate.run(() async {
    final generator = GeneratorConfig.fromJson({'outputDir': 'generated', ...config});
    final parser = createGrammar(generator)..parse(source, validate: false);
    final extra = buildExtraGql(parser, generator);
    if (extra != null) parser.parse(extra);
    Directory.current = directory;
    if (database) {
      await generateDatabaseClasses(parser, generator, DateTime.now());
    } else {
      await generateJavaClientClasses(parser, 't', generator, DateTime.now());
    }
  });
  return directory;
}

Map<String, dynamic> clientConfig({required bool immutable}) => {
      'mode': 'client',
      'typeMappings': {'ID': 'String', 'String': 'String', 'Float': 'Double', 'Int': 'Integer', 'Boolean': 'Boolean', 'Null': 'null'},
      'clientConfig': {
        'java': {
          'packageName': 't',
          'immutableInputFields': immutable,
          'immutableTypeFields': immutable,
          'nullableFieldsRequired': false,
        }
      },
    };

void main() {
  late GLParser g;
  late JavaSerializer serializer;
  late String input;
  late String type;

  setUp(() {
    g = GLParser()..parse(schema);
    serializer = JavaSerializer(g, importPrefix: 't');
    input = serializer.doSerializeInputDefinition(g.inputs['UserFilter']!);
    type = serializer.doSerializeTypeDefinition(g.types['User']!);
  });

  group('generated source of a client input', () {
    test('the class holds the set of nullable fields given as null', () {
      expect(lines(input), contains('private final Set<String> glNullSet_;'));
      expect(lines(type), contains('private final Set<String> glNullSet_;'));
    });

    test('the public constructor records every nullable argument given as null', () {
      expect(lines(input), containsAllInOrder([
        'public UserFilter(String id, String name, Integer limit, Color color, List<String> tags, UserFilter sub) {',
        'this(id, name, limit, color, tags, sub, new HashSet<>());',
        'if (name == null) {',
        'this.glNullSet_.add("name");',
        '}',
        'if (limit == null) {',
        'this.glNullSet_.add("limit");',
      ]));
      expect(lines(input), isNot(contains('if (id == null) {')));
    });

    test('the private constructor takes the set and applies a default only to an omitted value', () {
      expect(lines(input), containsAllInOrder([
        'private UserFilter(String id, String name, Integer limit, Color color, List<String> tags, UserFilter sub, Set<String> glNullSet_) {',
        'Objects.requireNonNull(id);',
        'this.id = id;',
        'this.name = name;',
        'if (limit == null && !glNullSet_.contains("limit")) {',
        'this.limit = 10;',
        '} else {',
        'this.limit = limit;',
        '}',
        'this.glNullSet_ = glNullSet_;',
      ]));
    });

    test('a builder setter adds the name for null and removes it otherwise', () {
      expect(lines(input), containsAllInOrder([
        'public static class Builder {',
        'private final Set<String> glNullSet_ = new HashSet<>();',
        'public Builder name(String name) {',
        'this.name = name;',
        'if (name == null) {',
        'this.glNullSet_.add("name");',
        '} else {',
        'this.glNullSet_.remove("name");',
        '}',
        'return this;',
      ]));
    });

    test('build() hands a copy of its set to the private constructor', () {
      expect(lines(input), contains('return new UserFilter(id, name, limit, color, tags, sub, new HashSet<>(glNullSet_));'));
    });

    test('toBuilder() copies the values and the set', () {
      expect(lines(input), containsAllInOrder([
        'public Builder toBuilder() {',
        'Builder glBuilder_ = builder()',
        '.name(name)',
        'glBuilder_.glNullSet_.clear();',
        'glBuilder_.glNullSet_.addAll(glNullSet_);',
        'return glBuilder_;',
      ]));
    });

    test('toJson writes a nullable field when it has a value or was given as null', () {
      expect(lines(input), containsAllInOrder([
        'if (name != null || glNullSet_.contains("name")) {',
        'glMap__.put("name", name);',
      ]));
      expect(lines(input), contains('glMap__.put("id", id);'));
    });

    test('fromJson builds the set from the keys and calls the private constructor', () {
      final from = lines(type).toList();
      expect(from, containsAllInOrder([
        'public static User fromJson(Map<String, Object> json) {',
        'Set<String> glNullSet_ = new HashSet<>();',
        'if (json.containsKey("name") && json.get("name") == null) {',
        'glNullSet_.add("name");',
        'return new User(',
      ]));
      expect(from, contains('glNullSet_'));
      expect(from.indexOf('glNullSet_'), greaterThan(from.indexOf('return new User(')));
    });

    test('the imports of the set are added', () {
      final full = serializer.serializeInputDefinition(g.inputs['UserFilter']!);
      expect(full, contains('import java.util.Set;'));
      expect(full, contains('import java.util.HashSet;'));
    });
  });

  group('classes that keep their output', () {
    test('a class without nullable fields has no set', () {
      final plain = serializer.doSerializeTypeDefinition(g.types['Plain']!);
      expect(plain, isNot(contains('glNullSet_')));
    });

    test('a oneOf input has no set', () {
      final pick = serializer.doSerializeInputDefinition(g.inputs['Pick']!);
      expect(pick, isNot(contains('glNullSet_')));
      expect(pick, contains('if (a != null) {'));
    });

    test('records have no set', () {
      final records = JavaSerializer(g, importPrefix: 't', inputsAsRecords: true, typesAsRecords: true);
      expect(records.doSerializeInputDefinition(g.inputs['UserFilter']!), isNot(contains('glNullSet_')));
      expect(records.doSerializeTypeDefinition(g.types['User']!), isNot(contains('glNullSet_')));
    });

    test('a server has no set', () {
      final server = GLParser(mode: CodeGenerationMode.server)..parse(schema);
      final out = JavaSerializer(server, importPrefix: 't');
      expect(out.doSerializeInputDefinition(server.inputs['UserFilter']!), isNot(contains('glNullSet_')));
      expect(out.doSerializeTypeDefinition(server.types['User']!), isNot(contains('glNullSet_')));
    });
  });

  group('generated source of mutable classes', () {
    late String mutableInput;
    late String mutableType;

    setUp(() {
      final mutable = JavaSerializer(g, importPrefix: 't', immutableInputFields: false, immutableTypeFields: false);
      mutableInput = mutable.doSerializeInputDefinition(g.inputs['UserFilter']!);
      mutableType = mutable.doSerializeTypeDefinition(g.types['User']!);
    });

    test('the no-argument constructor creates the set', () {
      expect(lines(mutableType), containsAllInOrder(['public User() {', 'this.glNullSet_ = new HashSet<>();']));
    });

    test('the all-arguments constructor keeps its visibility', () {
      expect(lines(mutableType), contains('private User(String id, String name, Color color, List<String> tags, Sub sub, Integer limit) {'));
      expect(lines(mutableType), contains('private User(String id, String name, Color color, List<String> tags, Sub sub, Integer limit, Set<String> glNullSet_) {'));
    });

    test('a setter of a nullable field adds or removes the name', () {
      expect(lines(mutableInput), containsAllInOrder([
        'public void setName(String name) {',
        'this.name = name;',
        'if (name == null) {',
        'this.glNullSet_.add("name");',
        '} else {',
        'this.glNullSet_.remove("name");',
        '}',
      ]));
    });

    test('the setter of a required field is unchanged', () {
      expect(lines(mutableInput), containsAllInOrder(['public void setId(String id) {', 'Objects.requireNonNull(id);', 'this.id = id;', '}']));
    });
  });

  group('generated behaviour of client classes', () {
    late Directory immutable;
    late Directory mutable;
    late Map<String, dynamic> out;
    late Map<String, dynamic> beans;

    setUpAll(() async {
      immutable = await generate(clientConfig(immutable: true), schema, database: false);
      out = compileAndRun(immutable, javaFiles(immutable, ['generated/types', 'generated/inputs', 'generated/enums', 'generated/interfaces']), immutableScript);
      mutable = await generate(clientConfig(immutable: false), schema, database: false);
      beans = compileAndRun(mutable, javaFiles(mutable, ['generated/types', 'generated/inputs', 'generated/enums', 'generated/interfaces']), mutableScript);
    });

    tearDownAll(() {
      immutable.deleteSync(recursive: true);
      mutable.deleteSync(recursive: true);
    });

    test('toJson leaves out an omitted field and writes an explicit null', () {
      expect(out['omitted'], {'id': '1', 'limit': 10});
      expect(out['null'], {'id': '1', 'limit': 10, 'name': null});
      expect(out['value'], {'id': '1', 'limit': 10, 'name': 'a'});
    });

    test('the last builder call wins', () {
      expect(out['valueThenNull'], {'id': '1', 'limit': 10, 'name': null});
      expect(out['nullThenValue'], {'id': '1', 'limit': 10, 'name': 'a'});
    });

    test('enum, list and nested input fields follow the same rule', () {
      expect(out['enumNull'], {'id': '1', 'limit': 10, 'color': null});
      expect(out['listNull'], {'id': '1', 'limit': 10, 'tags': null});
      expect(out['nestedNull'], {'id': '1', 'limit': 10, 'sub': null});
      expect(out['nestedOmitted'], {'id': '1', 'limit': 10, 'sub': {'id': '2', 'limit': 10}});
    });

    test('the public constructor writes every null argument', () {
      expect(out['ctor'], {'id': '1', 'limit': 5, 'name': null, 'color': null, 'tags': null, 'sub': null});
    });

    test('a default applies when omitted and not when null', () {
      expect(out['defaultOmitted'], 10);
      expect(out['defaultNull'], isNull);
      expect(out['fromDefault'], 10);
      expect(out['fromDefaultNull'], isNull);
    });

    test('the public constructor keeps applying a default to a null argument', () {
      expect(out['defaultCtorNull'], 10);
    });

    test('fromJson keeps the difference between a missing key and a null value', () {
      expect(out['fromEmpty'], {'id': '1', 'limit': 10});
      expect(out['fromNull'], {'id': '1', 'name': null, 'limit': null, 'tags': null});
      expect(out['userFromEmpty'], {'id': '1'});
      expect(out['userFromNull'], {'id': '1', 'name': null, 'sub': null, 'tags': null, 'color': null});
      expect(out['userFromValues'], {'id': '1', 'name': 'n', 'sub': {'a': 1}, 'tags': ['x'], 'color': 'RED'});
    });

    test('toBuilder keeps the difference', () {
      expect(out['toBuilderOmitted'], {'id': '1', 'limit': 10});
      expect(out['toBuilderNull'], {'id': '1', 'limit': 10, 'name': null});
      expect(out['toBuilderChange'], {'id': '1', 'limit': 10, 'name': 'b'});
      expect(out['userToBuilder'], {'id': '1', 'name': null});
    });

    test('a oneOf input still omits its unset members', () {
      expect(out['oneOf'], {'a': 'x'});
    });

    test('JavaBean setters record the explicit null', () {
      expect(beans['typeOmitted'], {'id': '1'});
      expect(beans['typeNull'], {'id': '1', 'name': null});
      expect(beans['typeNullThenValue'], {'id': '1', 'name': 'a'});
      expect(beans['typeValueThenNull'], {'id': '1', 'name': null});
    });

    test('a mutable input keeps its default until the setter gets null', () {
      expect(beans['inputOmitted'], {'id': '1', 'limit': 10});
      expect(beans['inputDefault'], 10);
      expect(beans['inputLimitNull'], {'id': '1', 'limit': null});
    });

    test('the builder and fromJson of a mutable class follow the same rule', () {
      expect(beans['builder'], {'id': '1', 'limit': 10, 'name': null});
      expect(beans['fromEmpty'], {'id': '1', 'limit': 10});
      expect(beans['fromNull'], {'id': '1', 'limit': 10, 'name': null});
    });
  });

  group('generated behaviour of entities', () {
    late Directory directory;
    late Map<String, dynamic> out;
    late String user;
    late String input;

    setUpAll(() async {
      directory = await generate({
        'mongodbConfig': {
          'java': {'packageName': 't'}
        },
      }, storeSchema, database: true);
      user = File('${directory.path}/generated/types/User.java').readAsStringSync();
      input = File('${directory.path}/generated/inputs/UserInput.java').readAsStringSync();
      out = compileAndRun(directory, javaFiles(directory, ['generated/types', 'generated/inputs', 'generated/enums', 'generated/interfaces']) + [
        for (final name in ['GLStore', 'GLDbException', 'GLDbErrorKind', 'GLQuery', 'GLUpdate', 'GLDoc']) '${directory.path}/generated/client/$name.java',
      ], storeScript);
    });

    tearDownAll(() => directory.deleteSync(recursive: true));

    const id = {r'$glOid': '5f1d7f3e8f1b2c3d4e5f6a7b'};

    test('toStore leaves out an omitted field and writes an explicit null', () {
      expect(out['entityOmitted'], {'_id': id});
      expect(out['entityNull'], {'_id': id, 'name': null});
      expect(out['entityValue'], {'_id': id, 'name': 'n'});
      expect(out['entityListNull'], {'_id': id, 'tags': null});
    });

    test('fromStore keeps the difference between a missing key and a null value', () {
      expect(out['entityFromMissing'], {'_id': id});
      expect(out['entityFromNull'], {'_id': id, 'name': null});
      expect(out['entityFromValue'], {'_id': id, 'name': 'n'});
    });

    test('toBuilder keeps the difference', () {
      expect(out['entityToBuilderNull'], {'_id': id, 'name': null});
      expect(out['entityToBuilderOmitted'], {'_id': id});
      expect(out['columnsToBuilderNull'], {'_id': id, 'address_street': null, 'address_city': null});
    });

    test('a columns field writes no key when omitted and every column key for an explicit null', () {
      expect(out['columnsOmitted'], {'_id': id});
      expect(out['columnsNull'], {'_id': id, 'address_street': null, 'address_city': null});
      expect(out['columnsValue'], {'_id': id, 'address_street': 's', 'address_city': 'c'});
    });

    test('fromStore of a columns field tells omitted, null and value apart', () {
      expect(out['columnsFromMissing'], {'_id': id});
      expect(out['columnsFromNull'], {'_id': id, 'address_street': null, 'address_city': null});
      expect(out['columnsFromValue'], {'_id': id, 'address_street': 's', 'address_city': 'c'});
    });

    test('a document input follows the same rule', () {
      expect(out['inputOmitted'], <String, dynamic>{});
      expect(out['inputNull'], {'name': null});
      expect(out['inputValue'], {'name': 'n'});
      expect(out['inputColumnsOmitted'], <String, dynamic>{});
      expect(out['inputColumnsNull'], {'address_street': null, 'address_city': null});
      expect(out['inputColumnsValue'], {'address_street': 's'});
    });

    test('hasPrefix looks for a key with the prefix', () {
      expect(out['hasPrefix'], isTrue);
      expect(out['hasNoPrefix'], isFalse);
    });

    test('the generated source puts the column keys itself', () {
      expect(lines(user), containsAllInOrder([
        'if (address != null) {',
        'glMap__.put(".columns.address_", address == null ? null : address.toStore());',
        '}',
        'if (address == null && glNullSet_.contains("address")) {',
        'glMap__.put("address_street", null);',
        'glMap__.put("address_city", null);',
      ]));
      expect(lines(user), containsAllInOrder([
        'Set<String> glNullSet_ = new HashSet<>();',
        'if (GLStore.hasPrefix(json, "address_") && GLStore.columnsOrNull(json, "address_") == null) {',
        'glNullSet_.add("address");',
      ]));
      expect(lines(input), containsAllInOrder([
        'if (this.name == null && glNullSet_.contains("name")) {',
        'document.put("name", null);',
      ]));
    });
  });
}
