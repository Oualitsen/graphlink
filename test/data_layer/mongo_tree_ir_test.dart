import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/gl_mongo_dialect.dart';
import 'package:graphlink/src/model/gl_store_tree.dart';
import 'package:graphlink/src/model/mongo/gl_mongo_tree.dart';
import 'package:graphlink/src/model/gl_union_support.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';
import 'dart:convert';
import 'dart:io';

import 'package:graphlink/src/serializers/dart/dart_data_runtime_constants.dart';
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
  returns: [LineInput!]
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

GLParser parse(String text, {GLUnionSupport? unions}) {
  final config = GeneratorConfig.fromJson({
    'mongodbConfig': {
      'java': {'packageName': 'com.example.db'}
    },
  });
  final parser = createGrammar(config);
  if (unions != null) parser.unionSupport = unions;
  parser.parse(text, validate: false);
  parser.parse(buildExtraGql(parser, config)!);
  return parser;
}

String show(GLMongoNode? n) {
  if (n == null) return '-';
  if (n is GLMongoDocument) return '{${n.entries.entries.map((e) => '${e.key}: ${show(e.value)}').join(', ')}}';
  if (n is GLMongoArray) return '[${n.items.map(show).join(', ')}]';
  if (n is GLMongoValue) return '●${n.name}${n.column == null ? '' : '#${n.column}'}${n.entityField == null ? '' : '@${n.entityField!.name.token}'}';
  if (n is GLMongoConstant) return n.explicitNull ? 'null!' : n.whole ? 'whole${n.value}' : n.value == null ? 'absent' : '"${n.value}"';
  if (n is GLMongoChoice) return '(${show(n.on)} ${n.test.name} ? ${show(n.whenTrue)} : ${show(n.whenFalse)})';
  if (n is GLMongoNonEmpty) return 'nonEmpty(${show(n.child)} ; "${n.message}")';
  if (n is GLMongoEach) return 'each(${n.on.map((f) => f.name.token).join('.')} of ${n.input.token} @"${n.prefix}"${n.single ? ' single' : ''} ${n.ifEmptyItem.name})';
  return '?';
}

GLMongoTree tree(GLParser p, String input) => p.treeBuilder.treeOf(p.inputs[input]!) as GLMongoTree;

String dump(GLParser p, String input) {
  final t = tree(p, input);
  return '${show(t.root)}\n  af=${show(t.arrayFilters)}\n  guard=${show(t.guard)}\n  checks=${t.checks.map((c) => c.message).toList()}';
}


const logic = '''
type Person @glEntity(name: "people") { id: ID! @glId  age: Int }
input PersonFilter @glFilter(entity: "Person") { age: Int }
type Query { a: String }
type Mutation { b: String }
''';

const recursive = '''
type Node { name: String  parent: Node }
type Tree @glEntity(name: "trees") { id: ID! @glId  root: Node }
input NodeFilter @glFilter(entity: "Node") { parent: NodeFilter }
input NodePatch @glPatch(entity: "Node") { parent: NodePatch }
type Query { a: String }
type Mutation { b: String }
''';

final _explicitNull = Object();

class _Kept {
  final Object? value;

  _Kept(this.value);
}

class _Items {
  final List<Object?> items;
  final bool dropNode;

  _Items(this.items, this.dropNode);
}

late GLParser evalFrom;

class GLTreeFailure implements Exception {
  final String message;

  GLTreeFailure(this.message);
}

GLMongoNonEmpty nonEmpty(GLMongoTree t, String message) => t.checked!.items
    .map((n) => n is GLMongoChoice ? n.whenTrue : n)
    .whereType<GLMongoNonEmpty>()
    .firstWhere((n) => n.message == message);

String? failure(GLMongoTree t, Map<String, Object?> v) {
  try {
    for (final n in t.checked?.items ?? const <GLMongoNode>[]) {
      eval(n, v);
    }
  } on GLTreeFailure catch (e) {
    return e.message;
  }
  return null;
}

Map<String, Object?> runToday(String body) {
  const runtime = dartDataRuntime;
  final script = "import 'dart:convert';\n\nclass GLDbException implements Exception {\n  final String message;\n  const GLDbException(this.message);\n}\n\n${runtime.substring(runtime.indexOf('class GLQuery {'))}\n\nMap<String, dynamic> attempt(Object? Function() run) {\n  try {\n    return {'result': run()};\n  } on GLDbException catch (e) {\n    return {'error': e.message};\n  }\n}\n\nvoid main() {\n$body\n}\n";
  final directory = Directory.systemTemp.createTempSync('gltoday');
  try {
    final file = File('${directory.path}/today.dart')..writeAsStringSync(script);
    final result = Process.runSync(Platform.resolvedExecutable, ['run', file.path]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    return (jsonDecode((result.stdout as String).trim()) as Map).cast<String, Object?>();
  } finally {
    directory.deleteSync(recursive: true);
  }
}

Object? eval(GLMongoNode n, Map<String, Object?> v) {
  if (n is GLMongoDocument) return {for (final e in n.entries.entries) e.key: eval(e.value, v)};
  if (n is GLMongoArray) {
    final out = <Object?>[];
    for (final i in n.items) {
      final x = eval(i, v);
      if (x is _Items) {
        if (x.dropNode) return null;
        out.addAll(x.items);
      } else {
        out.add(x);
      }
    }
    return out;
  }
  if (n is GLMongoValue) {
    final x = v[n.name];
    return n.column == null ? x : (x as Map?)?[n.column];
  }
  if (n is GLMongoConstant) return n.explicitNull ? _explicitNull : n.whole ? _Kept(n.value) : n.value;
  if (n is GLMongoChoice) {
    final x = eval(n.on, v);
    switch (n.test) {
      case GLMongoChoiceTest.isTrue:
        return x == null ? null : eval(x == true ? n.whenTrue : n.whenFalse, v);
      case GLMongoChoiceTest.isGiven:
        return eval(x != null ? n.whenTrue : n.whenFalse, v);
      case GLMongoChoiceTest.holdsObject:
        return eval(x is Map ? n.whenTrue : n.whenFalse, v);
      case GLMongoChoiceTest.holdsList:
        return eval(x is List ? n.whenTrue : n.whenFalse, v);
      case GLMongoChoiceTest.isEmpty:
        return x == null ? null : eval(x is List && x.isEmpty ? n.whenTrue : n.whenFalse, v);
    }
  }
  if (n is GLMongoNonEmpty) {
    final pruned = prune(eval(n.child, v));
    if (pruned == null) throw GLTreeFailure(n.message);
    return pruned;
  }
  if (n is GLMongoEach) {
    final raw = v[n.on.map((f) => f.name.token).join('.')];
    final elements = raw == null ? [] : (n.single ? [raw] : raw as List);
    final items = <Object?>[];
    var dropNode = false;
    for (final element in elements) {
      final child = prune(eval(tree(evalFrom, n.input.token).root, (element as Map).cast<String, Object?>()));
      if (child != null) {
        items.add(child);
      } else if (n.ifEmptyItem == GLEmptyItem.keep) {
        items.add(_Kept(<String, Object?>{}));
      } else if (n.ifEmptyItem == GLEmptyItem.dropNode) {
        dropNode = true;
      }
    }
    return _Items(items, dropNode);
  }
  throw StateError('not evaluated here');
}

Object? prune(Object? x) {
  if (x is Map) {
    final kept = {for (final e in x.entries) e.key: prune(e.value)}..removeWhere((k, v) => v == null);
    return kept.isEmpty ? null : kept;
  }
  if (x is List) {
    final kept = x.map(prune).where((e) => e != null).toList();
    return kept.isEmpty ? null : kept;
  }
  return x;
}

Object? finish(Object? x) {
  if (identical(x, _explicitNull)) return null;
  if (x is _Kept) return finish(x.value);
  if (x is Map) return {for (final e in x.entries) e.key: finish(e.value)};
  if (x is List) return x.map(finish).toList();
  return x;
}

Object? written(GLMongoNode n, Map<String, Object?> v) => finish(prune(eval(n, v)));

Object? loneEq(Object? x, {bool collapseAnd = true}) {
  if (x is Map) {
    final m = {for (final e in x.entries) e.key: loneEq(e.value, collapseAnd: collapseAnd)};
    if (m.length == 1 && m.containsKey(r'$eq') && m[r'$eq'] != null) return m[r'$eq'];
    if (collapseAnd && m.length == 1 && m.containsKey(r'$and') && (m[r'$and'] as List).length == 1) return (m[r'$and'] as List).single;
    return m;
  }
  if (x is List) return x.map((e) => loneEq(e, collapseAnd: collapseAnd)).toList();
  return x;
}

GLParser? _p;
GLParser? _l;
GLParser get p => _p ??= parse(schema);
GLParser get l => _l ??= parse(legacyGeo);

String root(String input, [GLParser? from]) => show(tree(from ?? p, input).root);

List<String> checks(String input, [GLParser? from]) => tree(from ?? p, input).checks.map((c) => c.message).toList();

String updateTypeOf(String patch, String member) => p.inputs[patch]!.getFieldByName(member)!.type.token;

void main() {
  setUp(() => evalFrom = p);

  group('one tree per kind', () {
    test('filter', () {
      final t = tree(p, 'OrderFilter');
      expect(t.kind, GLDataInputKind.filter);
      expect(t.arrayFilters, isNull);
      expect(t.guard, isNull);
      final doc = (t.root as GLMongoDocument).entries;
      expect(doc.keys, containsAll(['_id', 'state', 'home.street', 'w_street', 'lines', r'$and', r'$or', r'$nor']));
      expect(show(doc['state']).startsWith(r'{$eq: ●state@state, $ne: ●stateFilter.ne@state'), isTrue);
    });

    test('comparison', () {
      expect(tree(p, 'GLIntFilter').kind, GLDataInputKind.comparison);
      expect(root('GLIntFilter').startsWith(r'{$eq: ●eq, $ne: ●ne, $gt: ●gt'), isTrue);
      expect(root('GLIntFilter'), contains(r'$in: (●in isEmpty ? whole[] : ●in), $nin: (●nin isEmpty ? absent : ●nin)'));
      expect(root('GLIntFilter'), isNot(contains('@')));
    });

    test('geo comparison', () {
      expect(tree(p, 'GLPointFilter').kind, GLDataInputKind.geoComparison);
      expect(root('GLPointFilter'),
          r'{$near: {$geometry: ●near.center@center, $maxDistance: ●near.maxDistance@maxDistance, $minDistance: ●near.minDistance@minDistance}, '
          r'$nearSphere: {$geometry: ●nearSphere.center@center, $maxDistance: ●nearSphere.maxDistance@maxDistance}, '
          r'$geoWithin: {$geometry: ●within.geometry@geometry}, $geoIntersects: {$geometry: ●intersects.geometry@geometry}}');
    });

    test('geo companion', () {
      expect(tree(p, 'GLWithin').kind, GLDataInputKind.geoCompanion);
      expect(root('GLWithin'), r'{$geoWithin: {$geometry: ●geometry@geometry}}');
    });

    test('patch', () {
      final t = tree(p, 'OrderPatch');
      expect(t.kind, GLDataInputKind.patch);
      final set = ((t.root as GLMongoDocument).entries[r'$set'] as GLMongoDocument).entries;
      expect(show(set['state']), '●state@state');
      expect(show(set['home.street']), '●home.street@street');
    });

    test('update', () {
      expect(tree(p, 'GLIntUpdate').kind, GLDataInputKind.update);
      expect(root('GLIntUpdate'),
          r'{$inc: {◆: ●inc}, $mul: {◆: ●mul}, $min: {◆: ●min}, $max: {◆: ●max}, $unset: {◆: (●unset isTrue ? "" : absent)}, $setOnInsert: {◆: ●setOnInsert}}');
    });

    test('edit', () {
      final t = tree(p, 'GLPartEdit');
      expect(t.kind, GLDataInputKind.edit);
      expect(show(t.arrayFilters!.items.single).startsWith(r'{e0.code: {$eq: ●filter.code@code'), isTrue);
      final set = ((t.root as GLMongoDocument).entries[r'$set'] as GLMongoDocument).entries;
      expect(show(set['◆.\$[e0].qty']), '●patch.qty@qty');
    });

    test('every kind is covered', () {
      final kinds = {
        for (final x in [p, l])
          for (final input in x.inputs.values)
            if (x.dataInputKindOf(input) != null) x.dataInputKindOf(input)!,
      };
      expect(kinds, GLDataInputKind.values.toSet());
      expect(() => p.treeBuilder.treeOf(p.inputs['PartInput']!), throwsArgumentError);
    });
  });

  group('filters', () {
    test('an equality and its operators share one document', () {
      expect(root('PartFilter'), startsWith(r'{code: {$eq: ●code@code, $ne: ●codeFilter.ne@code'));
    });

    test('equality and the eq operator write the same key', () {
      expect(checks('PartFilter'), contains('code and codeFilter.eq write the same path'));
      expect(root('PartFilter'), isNot(contains('codeFilter.eq')));
    });

    test('isNull chooses between the two conditions', () {
      expect(root('GLIntFilter'), contains(r'$not: (●isNull isTrue ? {$ne: null!} : {$eq: null!})'));
    });

    test('regexOptions needs regex', () {
      expect(checks('GLStringFilter'), ['regexOptions needs regex']);
      expect(root('GLStringFilter'), contains(r'$regex: ●regex, $options: ●regexOptions'));
    });

    test('size and regex are left as given, the others are stored', () {
      expect(root('GLStringListFilter'), contains(r'$all: (●all isEmpty ? whole[] : ●all)'));
      expect(root('GLStringListFilter'), contains(r'$size: ●size'));
    });

    test('a nested filter is inlined under the prefix of its field', () {
      final keys = (tree(p, 'OrderFilter').root as GLMongoDocument).entries.keys;
      expect(keys, containsAll(['home.street', 'home.floor']));
      expect(show((tree(p, 'OrderFilter').root as GLMongoDocument).entries['home.street']).startsWith(r'{$eq: ●home.street@street'), isTrue);
    });

    test('an object kept as columns is inlined under the prefix of its columns', () {
      expect((tree(p, 'OrderFilter').root as GLMongoDocument).entries.keys, containsAll(['w_street', 'w_floor']));
    });

    test('a nested filter on a list matches one element', () {
      final lines = show((tree(p, 'OrderFilter').root as GLMongoDocument).entries['lines']);
      expect(lines, startsWith(r'{$elemMatch: {sku: {$eq: ●lines.sku@sku'));
    });

    test('and, or and not hold the filters of the same input', () {
      final doc = (tree(p, 'OrderFilter').root as GLMongoDocument).entries;
      expect(show(doc[r'$nor']).endsWith('each(not of OrderFilter @"" single keep)]'), isTrue);
      expect(show(doc[r'$or']), '(●home.or isEmpty ? whole[{\$in: []}] : [each(home.or of HomeFilter @"home." dropNode)])'
          .replaceFirst(r'{$in: []}', r'{_id: {$in: []}}'));
    });

    test('the and / or / not of nested filters join those of their parent, keeping their prefix', () {
      final doc = (tree(p, 'OrderFilter').root as GLMongoDocument).entries;
      expect(show(doc[r'$and']),
          '[each(home.and of HomeFilter @"home." dropItem), each(ward.and of HomeFilter @"w_" dropItem), '
          '{\$or: (●ward.or isEmpty ? whole[{_id: {\$in: []}}] : [each(ward.or of HomeFilter @"w_" dropNode)])}, '
          'each(and of OrderFilter @"" dropItem), '
          '{\$or: (●or isEmpty ? whole[{_id: {\$in: []}}] : [each(or of OrderFilter @"" dropNode)])}]');
    });
  });

  group('geo', () {
    test('GeoJSON near wraps its operands in the operator', () {
      expect(root('GLNear'),
          r'{$near: {$geometry: ●center@center, $maxDistance: ●maxDistance@maxDistance, $minDistance: ●minDistance@minDistance}}');
    });

    test('legacy near is flat siblings', () {
      expect(root('GLNear', l),
          r'{$near: ●center@center, $maxDistance: ●maxDistance@maxDistance, $minDistance: ●minDistance@minDistance}');
    });

    test('a shape holds its operands as a list, a single one as itself', () {
      expect(root('GLWithinBox', l), r'{$geoWithin: {$box: [●southWest@southWest, ●northEast@northEast]}}');
      expect(root('GLWithinCircle', l), r'{$geoWithin: {$center: [●center@center, ●radius@radius]}}');
      expect(root('GLWithinPolygon', l), r'{$geoWithin: {$polygon: ●points@points}}');
    });

    test('GeoJSON has within and intersects, legacy has the shapes', () {
      expect(root('GLIntersects'), r'{$geoIntersects: {$geometry: ●geometry@geometry}}');
      expect(root('GLNearSphere'), r'{$nearSphere: {$geometry: ●center@center, $maxDistance: ●maxDistance@maxDistance}}');
      expect(root('GLPointFilter', l), startsWith(r'{$near: ●near.center@center, $maxDistance: ●near.maxDistance@maxDistance'));
    });

    test('two shapes under geoWithin conflict', () {
      expect(checks('GLPointFilter', l),
          containsAll(['withinBox.southWest and withinPolygon.points write the same path', 'withinBox.southWest and withinCircle.center write the same path']));
    });

    test('a geometry equality keeps its own operators in the same document', () {
      final spot = show((tree(p, 'OrderFilter').root as GLMongoDocument).entries['spot']);
      expect(spot, startsWith(r'{$eq: ●spot@spot, $near: {$geometry: ●spotFilter.near.center@center'));
    });
  });

  group('patches', () {
    Map<String, GLMongoNode> op(String patch, String operator, [GLParser? from]) =>
        (((tree(from ?? p, patch).root as GLMongoDocument).entries[operator]) as GLMongoDocument).entries;

    test('a set writes under the stored name, tagged by its field', () {
      expect(show(op('OrderPatch', r'$set')['qty']), '●qty@qty');
    });

    test('an update type writes its operators under the path of its member', () {
      expect(show(op('OrderPatch', r'$inc')['qty']), '●qtyUpdate.inc@qty');
      expect(show(op('OrderPatch', r'$inc')['home.floor']), '●home.floorUpdate.inc@floor');
    });

    test('unset needs a true member and writes an empty string', () {
      expect(show(op('OrderPatch', r'$unset')['qty']), '(●qtyUpdate.unset isTrue ? "" : absent)');
    });

    test('list operators', () {
      final tags = updateTypeOf('OrderPatch', 'tagsUpdate');
      expect(root(tags), r'{$push: {◆: ●push}, $addToSet: {◆: ●addToSet}, $pull: {◆: ●pull}, $pullAll: {◆: ●pullAll}, $pop: {◆: ●pop}, $unset: {◆: (●unset isTrue ? "" : absent)}, $setOnInsert: {◆: ●setOnInsert}}');
    });

    test('a nested patch is inlined under the prefix of its field', () {
      expect(show(op('OrderPatch', r'$set')['home.street']), '●home.street@street');
    });

    test('an object kept as columns is replaced and unset column by column', () {
      expect(show(op('OrderPatch', r'$set')['w_street']), '(●ward isGiven ? (●ward#street@ward isGiven ? ●ward#street@ward : absent) : absent)');
      expect(show(op('OrderPatch', r'$unset')['w_floor']), '(●ward isGiven ? (●ward#floor@ward isGiven ? absent : "") : absent)');
    });

    test('a list of documents is replaced whole', () {
      expect(show(op('OrderPatch', r'$set')['lines']), '●lines@lines');
    });

    test('a member written twice is a conflict', () {
      expect(checks('OrderPatch'),
          containsAll(['qty and qtyUpdate.inc write the same path', 'qtyUpdate.inc and qtyUpdate.mul write the same path']));
    });

    test('a patch must not be empty once pruned', () {
      final checked = nonEmpty(tree(p, 'OrderPatch'), 'The patch changes nothing');
      expect(checked.message, 'The patch changes nothing');
      final writes = (checked.child as GLMongoArray).items.map(show).toList();
      expect(writes, contains('●state@state'));
      expect(writes, contains('●qtyUpdate.inc@qty'));
      expect(writes, contains('(●qtyUpdate.unset isTrue ? "" : absent)'));
    });
  });

  group('element edits', () {
    GLMongoTree patch() => tree(p, 'OrderPatch');

    Map<String, GLMongoNode> set() => ((patch().root as GLMongoDocument).entries[r'$set'] as GLMongoDocument).entries;

    test('identifiers follow the place in the tree', () {
      expect(set().keys, containsAll([
        r'lines.$[e0].qty',
        r'lines.$[e0].parts.$[e1].qty',
        r'lines.$[e0].parts.$[e2].qty',
        r'lines.$[e3].qty',
        r'lines.$[e3].parts.$[e4].qty',
        r'lines.$[e3].parts.$[e5].qty',
      ]));
      expect(show(set()[r'lines.$[e0].qty']), '●linesUpdate.update.patch.qty@qty');
      expect(show(set()[r'lines.$[e3].qty']), '●linesUpdate.updateAll.qty@qty');
    });

    test('one array filter per edit, in the order of the identifiers', () {
      final filters = patch().arrayFilters!.items;
      expect(filters, hasLength(12));
      expect(show(filters[1]).startsWith(r'{e1.code: {$eq: ●linesUpdate.update.patch.partsUpdate.update.filter.code@code'), isTrue);
      expect(show(filters[2]), '(●linesUpdate.update.patch.partsUpdate.updateAll isGiven ? {e2: {\$type: "object"}} : absent)');
      expect(show(filters[0]), startsWith(r'{$and: [{e0.sku: {$eq: ●linesUpdate.update.filter.sku@sku'));
      expect(show(filters[0]), contains(r'(●linesUpdate.update.patch.partsUpdate.update isGiven ? {e0.parts: {$type: "array"}} : absent)'));
    });

    test('the filter of an edit has its keys under the identifier, including its and / or / not', () {
      expect(show(patch().arrayFilters!.items[0]), contains('each(linesUpdate.update.filter.and of LineFilter @"e0." dropItem)'));
    });

    test('an optional list at the top goes into the guard', () {
      final returns = updateTypeOf('OrderPatch', 'returnsUpdate');
      expect(tree(p, returns).guard, isNotNull);
      final guarded = tree(p, 'OrderPatch').guard;
      expect(guarded, isNotNull);
      expect(show(guarded), contains(r'(●returnsUpdate.update isGiven ? {returns: {$type: "array"}} : absent)'));
      expect(show(guarded), contains(r'(●returnsUpdate.updateAll isGiven ? {returns: {$type: "array"}} : absent)'));
    });

    test('a required list needs no guard', () {
      expect(show(patch().guard), isNot(contains('{lines:')));
    });

    test('setOnInsert cannot change an element, elsewhere it can', () {
      final forbidden = patch().checks.whereType<GLForbidden>().map((c) => c.member.name).toList();
      expect(forbidden, contains('linesUpdate.update.patch.qtyUpdate.setOnInsert'));
      expect(forbidden, isNot(contains('qtyUpdate.setOnInsert')));
    });

    test('an element edit is refused in an upsert', () {
      final refused = patch().checks.whereType<GLRefusedInUpsert>().single.members.map((m) => m.name);
      expect(refused, containsAll(['linesUpdate.update', 'linesUpdate.updateAll', 'returnsUpdate.update']));
      expect(tree(p, 'GLIntUpdate').checks.whereType<GLRefusedInUpsert>(), isEmpty);
    });

    test('update and updateAll of one list write the same path', () {
      expect(checks('OrderPatch'), contains('linesUpdate.update and linesUpdate.updateAll write the same path'));
    });

    test('a patch without a list of documents has no array filters', () {
      expect(tree(p, 'PartPatch').arrayFilters, isNull);
      expect(tree(p, 'PartPatch').checks.whereType<GLRefusedInUpsert>(), isEmpty);
    });
  });

  group('errors', () {
    test('an input whose nesting contains itself is a generation error', () {
      final r = parse(recursive);
      for (final name in ['NodeFilter', 'NodePatch']) {
        expect(() => r.treeBuilder.treeOf(r.inputs[name]!),
            throwsA(isA<ParseException>().having((e) => e.toString(), 'message', contains('nesting contains itself'))),
            reason: name);
      }
    });

    test('and, or and not of the same input are not recursion', () {
      expect(() => tree(p, 'OrderFilter'), returnsNormally);
    });
  });

  group('unions', () {
    final u = parse(schema, unions: GLUnionSupport.primitives((_) => true));

    test('a member that takes a value or its operators chooses by what it holds', () {
      final state = show((tree(u, 'PartFilter').root as GLMongoDocument).entries['code']);
      expect(state, startsWith(r'(●code holdsObject ? {$eq: ●code.eq@code'));
      expect(state, endsWith('●code@code)'));
    });

    test('a member that takes a value or its update type gates each side', () {
      final qty = u.inputs['OrderPatch']!.getFieldByName('qty')!;
      expect(u.inputs['OrderPatch']!.getFieldByName('qtyUpdate'), isNull);
      final doc = (tree(u, 'OrderPatch').root as GLMongoDocument).entries;
      expect(show(((doc[r'$set']) as GLMongoDocument).entries['qty']), '(●qty holdsObject ? absent : ●qty@qty)');
      expect(show(((doc[r'$inc']) as GLMongoDocument).entries['qty']), '(●qty holdsObject ? ●qty.inc@qty : absent)');
      expect(qty, isNotNull);
    });
  });

  group('the same document as today', () {
    test('a filter', () {
      final root = tree(p, 'OrderFilter').root;
      final today = {
        'state': 'x',
        'qty': {r'$eq': 3, r'$gt': 1, r'$not': {r'$eq': null}},
        'home.street': 's',
      };
      final values = {
        'state': 'x',
        'qty': 3,
        'qtyFilter.gt': 1,
        'qtyFilter.isNull': false,
        'home.street': 's',
      };
      expect(loneEq(written(root, values)), today);
    });

    test('a patch with a merge, columns and an operator', () {
      final root = tree(p, 'OrderPatch').root;
      final today = {
        r'$set': {'state': 'n', 'home.street': 's', 'w_street': 'w'},
        r'$inc': {'qty': 2},
        r'$unset': {'w_floor': ''},
      };
      final values = {
        'state': 'n',
        'qtyUpdate.inc': 2,
        'home.street': 's',
        'ward': {'street': 'w'},
      };
      expect(written(root, values), today);
    });

    test('an element edit', () {
      final t = tree(p, 'OrderPatch');
      final values = {'linesUpdate.update.filter.sku': 'A', 'linesUpdate.update.patch.qty': 5};
      expect(written(t.root, values), {
        r'$set': {r'lines.$[e0].qty': 5}
      });
      expect(loneEq(written(t.arrayFilters!, values)), [
        {'e0.sku': 'A'}
      ]);
    });

    test('an edit that is not the first keeps its place in the identifiers', () {
      final t = tree(p, 'OrderPatch');
      final values = {'linesUpdate.updateAll': <String, Object?>{}, 'linesUpdate.updateAll.qty': 5};
      expect(written(t.root, values), {
        r'$set': {r'lines.$[e3].qty': 5}
      });
      expect(loneEq(written(t.arrayFilters!, values)), [
        {
          'e3': {r'$type': 'object'}
        }
      ]);
    });

    test('an optional list that is edited is guarded', () {
      final t = tree(p, 'OrderPatch');
      expect(written(t.guard!, {'returnsUpdate.update.patch.qty': 1, 'returnsUpdate.update': <String, Object?>{}}), [
        {
          'returns': {r'$type': 'array'}
        }
      ]);
    });
  });

  group('and, or and not', () {
    late GLParser q;
    late Map<String, Object?> today;
    final over3 = {r'$gt': 3};
    const matchNothing = {
      '_id': {r'$in': <Object>[]}
    };

    setUpAll(() {
      q = parse(logic);
      const runtime = dartDataRuntime;
      final start = runtime.indexOf('class GLQuery {');
      final end = runtime.indexOf('/// Collects the changes of a patch');
      final script = """
import 'dart:convert';

class GLDbException implements Exception {
  final String message;
  const GLDbException(this.message);
}

${runtime.substring(start, end)}

void main() {
  final over3 = {'age': {r'\$gt': 3}};
  final cases = <String, Map<String, dynamic>>{
    'or empty': (GLQuery()..or([])).toMap(),
    'or empty alternative': (GLQuery()..or([{}, over3])).toMap(),
    'and empty alternative': (GLQuery()..and([{}, over3])).toMap(),
    'not empty': (GLQuery()..not({})).toMap(),
    'not filter': (GLQuery()..not(over3)).toMap(),
    'or null': GLQuery().toMap(),
  };
  print(jsonEncode(cases));
}
""";
      final directory = Directory.systemTemp.createTempSync('glquery');
      try {
        final file = File('${directory.path}/today.dart')..writeAsStringSync(script);
        final result = Process.runSync(Platform.resolvedExecutable, ['run', file.path]);
        expect(result.exitCode, 0, reason: '${result.stderr}');
        today = (jsonDecode((result.stdout as String).trim()) as Map).cast<String, Object?>();
      } finally {
        directory.deleteSync(recursive: true);
      }
    });

    setUp(() => evalFrom = q);

    Object? tree_(Map<String, Object?> values) =>
        loneEq(written(tree(q, 'PersonFilter').root, values), collapseAnd: false) ?? <String, Object?>{};

    final one = {'ageFilter.gt': 3};

    test('or is wrapped in a choice on an empty list', () {
      final or = (tree(q, 'PersonFilter').root as GLMongoDocument).entries[r'$or'] as GLMongoChoice;
      expect(or.test, GLMongoChoiceTest.isEmpty);
      expect(show(or.on), '●or');
      expect(show(or.whenTrue), 'whole[{_id: {\$in: []}}]');
      expect(show(or.whenFalse), '[each(or of PersonFilter @"" dropNode)]');
      expect((or.whenTrue as GLMongoConstant).value, [const GLMongoDialect().matchNothing]);
    });

    test('what an empty element does is decided per member', () {
      final doc = (tree(q, 'PersonFilter').root as GLMongoDocument).entries;
      GLEmptyItem of(Object? node) => ((node as GLMongoArray).items.single as GLMongoEach).ifEmptyItem;
      expect(of(doc[r'$and']), GLEmptyItem.dropItem);
      expect(of((doc[r'$or'] as GLMongoChoice).whenFalse), GLEmptyItem.dropNode);
      expect(of(doc[r'$nor']), GLEmptyItem.keep);
      expect(((doc[r'$nor'] as GLMongoArray).items.single as GLMongoEach).single, isTrue);
    });

    test('or: [] matches nothing; today it is the same condition, in an and', () {
      expect(tree_({'or': <Object>[]}), {r'$or': [matchNothing]});
      expect(today['or empty'], {r'$and': [matchNothing]});
    });

    test('or: [{}, {age > 3}] matches everything', () {
      expect(tree_({'or': [<String, Object?>{}, one]}), today['or empty alternative']);
      expect(today['or empty alternative'], <String, Object?>{});
    });

    test('and: [{}, {age > 3}] leaves the non-empty filter', () {
      final expected = {r'$and': [{'age': over3}]};
      expect(tree_({'and': [<String, Object?>{}, one]}), today['and empty alternative']);
      expect(today['and empty alternative'], expected);
    });

    test('not: {} is nor of an empty filter, which matches nothing', () {
      expect(tree_({'not': <String, Object?>{}}), today['not empty']);
      expect(today['not empty'], {r'$nor': [<String, Object?>{}]});
    });

    test('not: {age > 3}', () {
      expect(tree_({'not': one}), today['not filter']);
      expect(today['not filter'], {r'$nor': [{'age': over3}]});
    });

    test('or: null writes nothing', () {
      expect(tree_({}), today['or null']);
      expect(today['or null'], <String, Object?>{});
    });
  });

  group('empty lists with a meaning', () {
    test('notIn: [] is absent, in: [] and all: [] are kept as matching nothing', () {
      expect(root('GLIntFilter'), contains(r'$in: (●in isEmpty ? whole[] : ●in@'.replaceAll('@', '')));
      expect(root('GLIntFilter'), contains(r'$nin: (●nin isEmpty ? absent : ●nin)'));
      expect(root('GLStringListFilter'), contains(r'$all: (●all isEmpty ? whole[] : ●all)'));
    });

    test('the other operators are written as they are', () {
      expect(root('GLIntFilter'), contains(r'$gt: ●gt,'));
      expect(root('GLStringListFilter'), contains(r'$size: ●size'));
    });

    test('the constant of in comes from the dialect', () {
      final in_ = ((tree(p, 'GLIntFilter').root as GLMongoDocument).entries[r'$in'] as GLMongoChoice).whenTrue as GLMongoConstant;
      expect(in_.whole, isTrue);
      expect(in_.value, const GLMongoDialect().matchNothingOperand);
    });
  });

  group('where the non-empty nodes are', () {
    GLMongoTree patch() => tree(p, 'OrderPatch');

    test('the whole patch', () {
      final whole = patch().checked!.items.last as GLMongoNonEmpty;
      expect(whole.message, 'The patch changes nothing');
      expect(patch().checks.map((c) => c.message), isNot(contains(contains('changes nothing'))));
    });

    test('each element filter, only when the edit is given', () {
      final filter = patch().checked!.items.cast<GLMongoChoice>().firstWhere((c) => c.whenTrue is GLMongoNonEmpty && (c.whenTrue as GLMongoNonEmpty).message.startsWith("The element filter of 'lines'"));
      expect(filter.test, GLMongoChoiceTest.isGiven);
      expect(show(filter.on), '●linesUpdate.update');
      final node = filter.whenTrue as GLMongoNonEmpty;
      expect(node.message, "The element filter of 'lines' is empty or matches every element: use updateAll");
      expect(show(node.child), startsWith(r'{e0.sku: {$eq: ●linesUpdate.update.filter.sku@sku'));
    });

    test('each element patch, for update and updateAll', () {
      final messages = [
        for (final n in patch().checked!.items)
          if (n is GLMongoChoice) (n.whenTrue as GLMongoNonEmpty).message
      ];
      expect(messages, contains("The element patch of 'lines' changes nothing"));
      expect(messages, contains("The element patch of 'lines.\$[e0].parts' changes nothing"));
      expect(messages, contains("The element patch of 'lines' changes nothing"));
      expect(messages.where((m) => m.startsWith('The element filter')), hasLength(6));
      expect(messages.where((m) => m.startsWith('The element patch')), hasLength(12));
    });

    test('an element patch checks what its nested edits write too', () {
      final linesPatch = nonEmpty(patch(), "The element patch of 'lines' changes nothing");
      final writes = (linesPatch.child as GLMongoArray).items.map(show).toList();
      expect(writes, contains('●linesUpdate.update.patch.qty@qty'));
      expect(writes, contains('●linesUpdate.update.patch.partsUpdate.update.patch.qty@qty'));
    });

    test('no other node is a non-empty node', () {
      expect(show(patch().root), isNot(contains('nonEmpty')));
      expect(show(patch().arrayFilters), isNot(contains('nonEmpty')));
      expect(tree(p, 'OrderFilter').checked, isNull);
    });
  });

  group('an empty result is refused like today', () {
    late Map<String, Object?> today;
    final edit = <String, Object?>{'linesUpdate.update': <String, Object?>{}, 'linesUpdate.update.patch.qty': 5};

    setUpAll(() {
      today = runToday(r'''
  final cases = <String, Map<String, dynamic>>{
    'element patch all null': attempt(() {
      final u = GLUpdate();
      u.edit('lines', {'sku': 'A'}, (prefix) {});
      return u.toMap();
    }),
    'nothing': attempt(() => GLUpdate().toMap()),
    'notIn': attempt(() {
      final u = GLUpdate();
      u.edit('lines', {'sku': {r'$nin': []}}, (prefix) => u.add(r'$set', '${prefix}qty', 5));
      return u.toMap();
    }),
    'in': attempt(() {
      final u = GLUpdate();
      u.edit('lines', {'sku': {r'$in': []}}, (prefix) => u.add(r'$set', '${prefix}qty', 5));
      return {'update': u.toMap(), 'filters': u.arrayFilters()};
    }),
    'empty filter': attempt(() {
      final u = GLUpdate();
      u.edit('lines', {}, (prefix) => u.add(r'$set', '${prefix}qty', 5));
      return u.toMap();
    }),
    'or of an empty filter': attempt(() {
      final u = GLUpdate();
      u.edit('lines', (GLQuery()..or([{}])).toMap(), (prefix) => u.add(r'$set', '${prefix}qty', 5));
      return u.toMap();
    }),
  };
  print(jsonEncode(cases));
''');
    });

    String? error(String name) => (today[name] as Map)['error'] as String?;

    test('an element patch whose fields are all null', () {
      final t = tree(p, 'OrderPatch');
      expect(failure(t, {'linesUpdate.update': <String, Object?>{}, 'linesUpdate.update.filter.sku': 'A'}),
          error('element patch all null'));
      expect(error('element patch all null'), "The element patch of 'lines' changes nothing");
    });

    test('unset: false as the only member', () {
      expect(failure(tree(p, 'OrderPatch'), {'qtyUpdate.unset': false}), error('nothing'));
      expect(error('nothing'), 'The patch changes nothing');
    });

    test('a patch with only a nested patch whose fields are all null', () {
      expect(failure(tree(p, 'OrderPatch'), {'home': <String, Object?>{}}), error('nothing'));
    });

    test('an element filter {notIn: []}', () {
      expect(failure(tree(p, 'OrderPatch'), {...edit, 'linesUpdate.update.filter.skuFilter.nin': <Object>[]}),
          error('notIn'));
      expect(error('notIn'), "The element filter of 'lines' is empty or matches every element: use updateAll");
    });

    test('an element filter {in: []} is accepted, and matches nothing', () {
      final values = {...edit, 'linesUpdate.update.filter.skuFilter.in': <Object>[]};
      final t = tree(p, 'OrderPatch');
      expect(today['in'], isNot(contains('error')));
      expect(failure(t, values), isNull);
      final result = (today['in'] as Map)['result'] as Map;
      expect(loneEq(written(t.arrayFilters!, values)), result['filters']);
      expect(written(t.root, values), result['update']);
    });

    test('an element filter {}', () {
      expect(failure(tree(p, 'OrderPatch'), edit), error('empty filter'));
    });

    test('an element filter {or: [{}]}', () {
      expect(failure(tree(p, 'OrderPatch'), {...edit, 'linesUpdate.update.filter.or': [<String, Object?>{}]}),
          error('or of an empty filter'));
    });

    test('an edit that is not given is not checked', () {
      expect(failure(tree(p, 'OrderPatch'), {'state': 'x'}), isNull);
    });
  });
}
