import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_mongo_dialect.dart';
import 'package:graphlink/src/model/gl_mongo_writes.dart';
import 'package:graphlink/src/model/gl_store.dart';
import 'package:graphlink/src/model/gl_store_write.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';
import 'package:test/test.dart';

const schema = '''
type Point @glGeo(type: POINT) { coordinates: [Float!]! }
type Home { street: String!  floor: Int }
type Part { code: String!  qty: Int! }
type Line { sku: String!  qty: Int!  parts: [Part!] }
type Order @glEntity(name: "orders") {
  id: ID! @glId
  state: String!
  note: String
  qty: Int
  tags: [String!]
  home: Home
  ward: Home @glField(storage: COLUMNS, prefix: "w_")
  lines: [Line!]!
  returns: [Line!]
  spot: Point
}
input PartInput { code: String!  qty: Int! }
input LineInput { sku: String!  qty: Int!  parts: [PartInput!] }
input HomeInput { street: String!  floor: Int }
input PartFilter @glFilter(entity: "Part") { code: String }
input PartPatch @glPatch(entity: "Part") { qty: Int }
input HomeFilter @glFilter(entity: "Home") { street: String  floor: Int }
input LineFilter @glFilter(entity: "Line") { sku: String  qty: Int }
input LinePatch @glPatch(entity: "Line") { qty: Int  parts: [PartInput!] }
input HomePatch @glPatch(entity: "Home") { street: String!  floor: Int }
input OrderFilter @glFilter(entity: "Order") {
  id: ID
  state: String
  note: String
  qty: Int
  tags: String
  home: HomeFilter
  ward: HomeFilter
  lines: LineFilter
  spot: Point
}
input OrderPatch @glPatch(entity: "Order") {
  state: String
  qty: Int
  tags: [String!]
  home: HomePatch
  ward: HomeInput
  lines: [LineInput!]
}
type Query { a: String }
extend type Mutation @glData(entity: "Order") {
  updateOrders(filter: OrderFilter!, patch: OrderPatch!): GLUpdateResult!
}
''';

const legacyGeo = '''
type Car @glEntity(name: "cars") { id: ID! @glId  loc: [Float!]! @glGeo }
input CarFilter @glFilter(entity: "Car") { loc: [Float!] }
type Mutation { a: String }
extend type Query @glData(entity: "Car") { cars(filter: CarFilter!): [Car!]! }
''';

GLParser parse(String text) {
  final config = GeneratorConfig.fromJson({
    'mongodbConfig': {
      'java': {'packageName': 'com.example.db'}
    },
  });
  final parser = createGrammar(config);
  parser.parse(text, validate: false);
  parser.parse(buildExtraGql(parser, config)!);
  return parser;
}


List<GLStoreWrite> writes(GLParser parser, String input) => parser.storeWrites.writesOf(parser.inputs[input]!);

GLStoreWrite member(List<GLStoreWrite> all, String name, {GLWriteCondition? condition}) =>
    all.singleWhere((w) => w.member?.name.token == name && (condition == null || w.condition == condition));

String templateOf(GLStoreWrite write) => write.template!.text;

Iterable<GLStoreWrite> everyWrite(GLStoreWrite write, Set<GLStoreWrite> seen) sync* {
  if (!seen.add(write)) return;
  yield write;
  final recursive = const [GLWriteKind.and, GLWriteKind.or, GLWriteKind.not].contains(write.kind);
  if (recursive) return;
  for (final child in write.children) {
    yield* everyWrite(child, seen);
  }
}

class _RefusesElementMatch extends GLMongoWrites {
  _RefusesElementMatch(super.grammar);

  @override
  GLWriteTemplate elementMatch(GLField member) => unsupported(member, 'a match on one element of a list');
}

void main() {
  late GLParser parser;
  late GLParser legacy;
  setUpAll(() {
    parser = parse(schema);
    legacy = parse(legacyGeo);
  });

  group('one per kind', () {
    test('filter', () {
      final all = writes(parser, 'OrderFilter');
      final state = member(all, 'state');
      expect(state.kind, GLWriteKind.equality);
      expect(state.path, 'state');
      expect(templateOf(state), '{"◆":●}');
      expect(state.condition, GLWriteCondition.notNull);
      expect(all.map((w) => w.kind).toSet(), {
        GLWriteKind.equality,
        GLWriteKind.nested,
        GLWriteKind.elementMatch,
        GLWriteKind.and,
        GLWriteKind.or,
        GLWriteKind.not,
      });
    });

    test('comparison', () {
      final all = writes(parser, 'GLIntFilter');
      final gt = member(all, 'gt');
      expect(gt.kind, GLWriteKind.operator);
      expect(gt.filterOperator, GLFilterOperator.gt);
      expect(templateOf(gt), '{"◆":{"\$gt":●}}');
      expect(gt.tagged, isTrue);
      expect(gt.value, GLWriteValue.stored);
    });

    test('geo comparison', () {
      final all = writes(parser, 'GLPointFilter');
      expect(all.map((w) => w.kind).toSet(), {GLWriteKind.geoMember});
      final near = member(all, 'near');
      expect(near.geoOperator, GLGeoFilterOperator.near);
      expect(near.template, isNull);
      expect(near.children.single.kind, GLWriteKind.geo);
    });

    test('geo companion', () {
      final all = writes(parser, 'GLWithin');
      expect(all, hasLength(1));
      expect(all.single.kind, GLWriteKind.geo);
      expect(all.single.geoOperator, GLGeoFilterOperator.within);
      expect(templateOf(all.single), '{"◆":{"\$geoWithin":{"\$geometry":●}}}');
    });

    test('patch', () {
      final all = writes(parser, 'OrderPatch');
      final state = member(all, 'state');
      expect(state.kind, GLWriteKind.set);
      expect(state.path, 'state');
      expect(templateOf(state), '{"\$set":{"◆":●}}');
    });

    test('update', () {
      final all = writes(parser, 'GLIntRequiredUpdate');
      expect(all.map((w) => w.kind).toSet(), {GLWriteKind.updateOperator});
      expect(templateOf(member(all, 'inc')), '{"\$inc":{"◆":●}}');
      expect(templateOf(member(all, 'setOnInsert')), '{"\$setOnInsert":{"◆":●}}');
    });

    test('edit', () {
      final all = writes(parser, 'GLPartEdit');
      expect(all.map((w) => w.kind), [GLWriteKind.elementSelect, GLWriteKind.elementPatch]);
      expect(all.first.target!.token, 'PartFilter');
      expect(all.last.target!.token, 'PartPatch');
      expect(templateOf(all.last), '◆.\$[●].');
    });

    test('every kind is covered, and an input that is none has no writes', () {
      final kinds = {
        for (final p in [parser, legacy])
          for (final input in p.inputs.values)
            if (p.dataInputKindOf(input) != null) p.dataInputKindOf(input)!,
      };
      expect(kinds, GLDataInputKind.values.toSet());
      expect(() => writes(parser, 'PartInput'), throwsArgumentError);
    });
  });

  group('filters', () {
    test('an equality and its operators are written together', () {
      final all = writes(parser, 'OrderFilter');
      final state = member(all, 'state');
      expect(state.merge, GLWriteMerge.withOperators);
      expect(state.operatorsMember!.name.token, 'stateFilter');
      expect(state.operatorsInput, isNull);
      expect(state.tag, isNull);
      expect(member(all, 'qty').tag, isNotNull);
      expect(member(all, 'id').path, '_id');
    });

    test('a geometry equality is replaced by its operators', () {
      expect(member(writes(parser, 'OrderFilter'), 'spot').merge, GLWriteMerge.replacedByOperators);
      expect(member(writes(legacy, 'CarFilter'), 'loc').merge, GLWriteMerge.replacedByOperators);
    });

    test('a member without operators has none to merge', () {
      final all = writes(parser, 'PartFilter');
      expect(member(all, 'code').operatorsMember, isNotNull);
      final nested = writes(parser, 'OrderFilter');
      expect(member(nested, 'home').merge, GLWriteMerge.none);
    });

    test('regexOptions is required with regex', () {
      final all = writes(parser, 'GLStringFilter');
      expect(member(all, 'regexOptions').requiredWith!.name.token, 'regex');
      expect(templateOf(member(all, 'regexOptions')), '{"◆":{"\$options":●}}');
      expect(member(all, 'regex').requiredWith, isNull);
      expect(all.where((w) => w.requiredWith != null), hasLength(1));
    });

    test('size and regex are left as given, the others are tagged', () {
      final all = writes(parser, 'GLStringListFilter');
      expect(member(all, 'size').value, GLWriteValue.plain);
      expect(member(all, 'size').tagged, isFalse);
      expect(member(all, 'regex').value, GLWriteValue.plain);
      expect(member(all, 'all').tagged, isTrue);
      expect(templateOf(member(all, 'all')), '{"◆":{"\$all":●}}');
    });

    test('isNull is two writes, by the value of the member', () {
      final all = writes(parser, 'GLIntFilter').where((w) => w.filterOperator == GLFilterOperator.isNull).toList();
      expect(all.map((w) => w.condition), [GLWriteCondition.isTrue, GLWriteCondition.isFalse]);
      expect(all.map(templateOf), ['{"◆":{"\$not":{"\$ne":null}}}', '{"◆":{"\$not":{"\$eq":null}}}']);
      expect(all.every((w) => !w.template!.hasValue && w.value == GLWriteValue.none), isTrue);
    });

    test('a nested filter writes under the prefix of its field', () {
      final all = writes(parser, 'OrderFilter');
      final home = member(all, 'home');
      expect(home.kind, GLWriteKind.nested);
      expect(home.path, 'home.');
      expect(home.template, isNull);
      expect(home.target!.token, 'HomeFilter');
      expect(home.children.map((w) => w.path).whereType<String>(), ['street', 'floor']);
    });

    test('an object kept as columns writes under the prefix of its columns', () {
      expect(member(writes(parser, 'OrderFilter'), 'ward').path, 'w_');
    });

    test('a nested filter on a list matches one element', () {
      final lines = member(writes(parser, 'OrderFilter'), 'lines');
      expect(lines.kind, GLWriteKind.elementMatch);
      expect(lines.path, 'lines');
      expect(templateOf(lines), '{"◆":{"\$elemMatch":●}}');
      expect(lines.children.map((w) => w.path).whereType<String>(), ['sku', 'qty']);
    });

    test('and, or and not hold the filters of the same input', () {
      final all = writes(parser, 'OrderFilter');
      expect(templateOf(member(all, 'and')), '{"\$and":●}');
      expect(templateOf(member(all, 'or')), '{"\$or":●}');
      expect(templateOf(member(all, 'not')), '{"\$nor":[●]}');
      for (final name in ['and', 'or', 'not']) {
        expect(member(all, name).target, parser.inputs['OrderFilter']);
        expect(member(all, name).children, same(all));
      }
    });
  });

  group('geo', () {
    GLStoreWrite companion(GLParser p, String name) => writes(p, name).single;

    test('GeoJSON near wraps its operands in the operator', () {
      final near = companion(parser, 'GLNear');
      expect(templateOf(near), '{"◆":{"\$near":●}}');
      expect(near.combine, GLWriteCombine.merge);
      expect(near.children.map(templateOf), ['{"\$geometry":●}', '{"\$maxDistance":●}', '{"\$minDistance":●}']);
      expect(near.children.map((w) => w.condition),
          [GLWriteCondition.always, GLWriteCondition.notNull, GLWriteCondition.notNull]);
    });

    test('legacy near is flat siblings', () {
      final near = companion(legacy, 'GLNear');
      expect(templateOf(near), '{"◆":●}');
      expect(near.combine, GLWriteCombine.merge);
      expect(near.children.map(templateOf), ['{"\$near":●}', '{"\$maxDistance":●}', '{"\$minDistance":●}']);
    });

    test('a shape holds its operands as a list, a single one as itself', () {
      final box = companion(legacy, 'GLWithinBox');
      expect(templateOf(box), '{"◆":{"\$geoWithin":{"\$box":●}}}');
      expect(box.combine, GLWriteCombine.list);
      expect(box.children.map((w) => w.member!.name.token), ['southWest', 'northEast']);
      expect(box.children.every((w) => templateOf(w) == '●' && w.condition == GLWriteCondition.always), isTrue);
      expect(templateOf(companion(legacy, 'GLWithinCircle')), '{"◆":{"\$geoWithin":{"\$center":●}}}');
      expect(templateOf(companion(legacy, 'GLWithinPolygon')), '{"◆":{"\$geoWithin":{"\$polygon":●}}}');
    });

    test('GeoJSON has within and intersects, legacy has the shapes', () {
      expect(templateOf(companion(parser, 'GLIntersects')), '{"◆":{"\$geoIntersects":{"\$geometry":●}}}');
      expect(templateOf(companion(parser, 'GLNearSphere')), '{"◆":{"\$nearSphere":●}}');
      expect(writes(parser, 'GLPointFilter').map((w) => w.member!.name.token),
          ['near', 'nearSphere', 'within', 'intersects']);
      expect(writes(legacy, 'GLPointFilter').map((w) => w.member!.name.token),
          ['near', 'withinBox', 'withinPolygon', 'withinCircle']);
    });
  });

  group('patches', () {
    test('a set writes under the stored name, tagged by its field', () {
      final all = writes(parser, 'OrderPatch');
      expect(member(all, 'qty').tag, isNotNull);
      expect(member(all, 'state').tag, isNull);
    });

    test('a member with an update type delegates to it', () {
      final update = member(writes(parser, 'OrderPatch'), 'qtyUpdate');
      expect(update.kind, GLWriteKind.update);
      expect(update.path, 'qty');
      expect(update.template, isNull);
      expect(update.target!.token, 'GLIntUpdate');
      expect(update.children.map((w) => w.patchOperator!.name), ['inc', 'mul', 'min', 'max', 'unset', 'setOnInsert']);
      expect(templateOf(update.children.first), '{"\$inc":{"◆":●}}');
    });

    test('a nested patch writes under the prefix of its field', () {
      final home = member(writes(parser, 'OrderPatch'), 'home');
      expect(home.kind, GLWriteKind.nested);
      expect(home.path, 'home.');
      expect(home.children.map((w) => w.member!.name.token), ['street', 'floor', 'floorUpdate']);
    });

    test('an object kept as columns is replaced column by column', () {
      final ward = member(writes(parser, 'OrderPatch'), 'ward');
      expect(ward.kind, GLWriteKind.replaceColumns);
      expect(ward.path, 'w_');
      expect(ward.columnKeys, ['street', 'floor']);
      expect(templateOf(ward), '{"\$set":{"◆":●}}');
      expect(ward.absentTemplate!.text, '{"\$unset":{"◆":""}}');
      expect(ward.value, GLWriteValue.document);
    });

    test('an object kept as columns is unset column by column', () {
      final unset = member(writes(parser, 'OrderPatch'), 'wardUpdate');
      expect(unset.kind, GLWriteKind.update);
      expect(unset.path, 'w_');
      expect(unset.columnKeys, ['street', 'floor']);
      expect(unset.children.map(templateOf), ['{"\$unset":{"◆":""}}']);
    });

    test('an object kept whole is replaced by one set and unset at its own path', () {
      final all = writes(parser, 'OrderPatch');
      expect(member(all, 'homeUpdate').columnKeys, isEmpty);
      expect(member(all, 'homeUpdate').path, 'home');
    });

    test('list operators', () {
      final tags = writes(parser, 'GLStringListUpdate');
      expect(templateOf(member(tags, 'pushAll')), '{"\$push":{"◆":{"\$each":●}}}');
      expect(templateOf(member(tags, 'pullAll')), '{"\$pullAll":{"◆":●}}');
      expect(member(tags, 'pop').value, GLWriteValue.popPosition);
      expect(member(tags, 'pop').tagged, isFalse);
      expect(templateOf(member(tags, 'pop')), '{"\$pop":{"◆":●}}');
    });

    test('unset needs a true member and has no value', () {
      final unset = member(writes(parser, 'GLStringListUpdate'), 'unset');
      expect(unset.condition, GLWriteCondition.isTrue);
      expect(unset.value, GLWriteValue.none);
      expect(unset.template!.hasValue, isFalse);
    });

    test('a list of documents pushes documents', () {
      final lines = member(writes(parser, 'OrderPatch'), 'linesUpdate');
      expect(member(lines.children, 'push').value, GLWriteValue.document);
      expect(member(lines.children, 'pushAll').value, GLWriteValue.document);
    });
  });

  group('element edits', () {
    GLStoreWrite linesUpdate() => member(writes(parser, 'OrderPatch'), 'linesUpdate');

    test('update edits the elements a filter selects', () {
      final edit = member(linesUpdate().children, 'update');
      expect(edit.kind, GLWriteKind.elementEdit);
      expect(edit.target!.token, 'GLLineEdit');
      expect(edit.template, isNull);
      final parts = edit.children;
      expect(parts.map((w) => w.kind), [GLWriteKind.elementSelect, GLWriteKind.elementPatch]);
      expect(parts.first.children.map((w) => w.path).whereType<String>(), ['sku', 'qty']);
      expect(templateOf(parts.last), '◆.\$[●].');
      expect(parts.last.children.map((w) => w.member!.name.token), ['qty', 'qtyUpdate', 'parts', 'partsUpdate']);
    });

    test('updateAll edits every element and says how to reach them', () {
      final all = member(linesUpdate().children, 'updateAll');
      expect(all.kind, GLWriteKind.elementEditAll);
      expect(templateOf(all), '◆.\$[●].');
      expect(all.elementFilter!.text, '{"●":{"\$type":"object"}}');
      expect(all.target!.token, 'LinePatch');
    });

    test('an optional list needs a guard, a required one does not', () {
      expect(member(linesUpdate().children, 'update').guard, isNull);
      final parts = member(member(linesUpdate().children, 'update').children.last.children, 'partsUpdate');
      final edit = member(parts.children, 'update');
      expect(edit.guard!.text, '{"◆":{"\$type":"array"}}');
      expect(member(parts.children, 'updateAll').guard, isNotNull);
    });
  });

  group('the store', () {
    test('no path or column of a write is a store key', () {
      for (final p in [parser, legacy]) {
        for (final input in p.inputs.values) {
          if (p.dataInputKindOf(input) == null) continue;
          for (final root in p.storeWrites.writesOf(input)) {
            for (final write in everyWrite(root, {})) {
              expect(write.path ?? '', isNot(contains(r'$')), reason: input.token);
              expect(write.columnKeys.where((k) => k.contains(r'$')), isEmpty, reason: input.token);
            }
          }
        }
      }
    });

    test('a write the store cannot express fails generation', () {
      final other = parse(schema);
      other.store = const GLStore('Other',
          supportsSubscriptions: false, dialect: GLMongoDialect(), writesFor: _RefusesElementMatch.new);
      expect(
          () => writes(other, 'OrderFilter'),
          throwsA(isA<ParseException>()
              .having((e) => e.toString(), 'message', contains('cannot write a match on one element'))));
    });

    test('writes are the same instances on every call', () {
      expect(parser.storeWrites.writesOf(parser.inputs['OrderFilter']!), same(writes(parser, 'OrderFilter')));
    });

    test('a template fills its path and its value', () {
      final template = member(writes(parser, 'GLIntFilter'), 'gt').template!;
      expect(template.hasPath, isTrue);
      expect(template.hasValue, isTrue);
      expect(template.fill(path: 'age', value: '18'), '{"age":{"\$gt":18}}');
    });
  });
}
