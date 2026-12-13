import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_native_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:test/test.dart';

const model = '''
scalar DateTime
enum Priority { LOW HIGH }
type Order @glEntity(name: "orders") {
  id: ID! @glId
  status: String!
  total: Float!
  note: String
  items: [OrderItem!]!
  marks: [OrderItem]
  tags: [String!]
  at: DateTime
  priority: Priority
  age: Int
  hits: Long
  scores: [Long!]
  nick: String
  stats: Stats
  ostats: [Stats!]
  wrap: Wrap
}
type Wrap { stats: Stats! }
type Stats { hits: Long! label: String! n: Int }
type OrderItem { sku: String! @glField(name: "s") qty: Int! big: Long }
type Job @glEntity(name: "jobs") { id: ID! @glId status: String! worker: String }
type JobState { status: String! }
type Query { version: String }
type Mutation { logout: Boolean }
''';

const itemInput = '''
input OrderItemInput { sku: String! @glField(name: "s")  qty: Int!  addedAt: DateTime! }
''';

GLParser parse(String mutations, {String inputs = '', String queries = ''}) {
  final config = GeneratorConfig.fromJson({
    'typeMappings': {'DateTime': 'String'},
    'mongodbConfig': {
      'java': {'packageName': 'com.example.db'}
    },
  });
  final parser = createGrammar(config);
  parser.parse(
      '$model\n$inputs\n'
      '${queries.isEmpty ? '' : 'extend type Query @glData(entity: "Order") {\n$queries\n}\n'}'
      '${mutations.isEmpty ? '' : 'extend type Mutation @glData(entity: "Order") {\n$mutations\n}'}',
      validate: false);
  parser.parse(buildExtraGql(parser, config)!);
  return parser;
}

Matcher rejects(String message) =>
    throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains(message)));

String field(String signature, String command) => '$signature @glData(native: """$command""")';

void main() {
  void rejected(String declaration, String message, {String inputs = ''}) =>
      expect(() => parse(declaration, inputs: inputs), rejects(message));

  GLDataOperation operation(GLParser parser, String name) =>
      parser.dataOperationOf(parser.types['Mutation']!.getFieldByName(name)!)!;

  const markPaid = r'''{ "update": "orders", "updates": [ { "q": { "_id": {"$gl": "id"} },
      "u": { "$set": { "status": "PAID" } } } ] }''';
  const saveTotals = r'''{ "update": "orders", "updates": [ { "q": { "_id": {"$gl": "id"} },
      "u": [ { "$set": { "total": {"$gl": "total"}, "status": "NEW", "items": [], "updatedAt": "$$NOW" } } ], "upsert": true } ] }''';
  const purge = r'''{ "delete": "orders", "deletes": [ { "q": { "status": "CANCELLED" }, "limit": 0 } ] }''';
  const claim = r'''{ "findAndModify": "jobs", "query": { "status": "PENDING" }, "sort": { "status": 1 },
      "update": { "$set": { "worker": {"$gl": "worker"} } }, "new": true }''';
  const addItem = r'''{ "update": "orders", "updates": [ { "q": { "_id": {"$gl": "id"} },
      "u": { "$push": { "items": {"$gl": "item"} } } } ] }''';

  group('expression places', () {
    test('a pipeline update and a findAndModify pipeline wrap their slots, a classic update does not', () {
      final parser = parse(r'''
  a(id: ID!, total: Float!): GLUpdateResult! @glData(native: """{ "update": "orders", "updates": [ { "q": { "_id": {"$gl": "id"} },
      "u": [ { "$set": { "total": {"$gl": "total"} } } ] } ] }""")
  b(id: ID!, status: String!): GLUpdateResult! @glData(native: """{ "update": "orders", "updates": [ { "q": { "_id": {"$gl": "id"} },
      "u": { "$set": { "status": {"$gl": "status"} } } } ] }""")
''');
      expect(operation(parser, 'a').native!.expressionSlots, {'total'});
      expect(operation(parser, 'b').native!.expressionSlots, isEmpty);
    });

    test('a pipeline update refuses an argument that names the fields to unset', () {
      rejected(r'''a(id: ID!, s: String!): GLUpdateResult! @glData(native: """{ "update": "orders", "updates": [ { "q": { "_id": {"$gl": "id"} },
      "u": [ { "$set": { "note": {"$gl": "s"} } }, { "$unset": {"$gl": "s"} } ] } ] }""")''',
          r'an argument cannot name a field or a collection ($unset)');
    });
  });

  group('dotted paths', () {
    String write(String update) => '''a(id: ID!): GLUpdateResult! @glData(native: """{ "update": "orders", "updates": [ { "q": { "_id": {"\$gl": "id"} },
      "u": $update } ] }""")''';

    test('an index step is refused', () {
      rejected(write(r'{"$set": {"items.3": {"s": "d", "qty": 4}}}'), 'writes by index');
      rejected(write(r'{"$set": {"items.2.s": "x"}}'), "'items.2.s' writes by index");
      rejected(write(r'{"$set": {"ostats.0.hits": 5}}'), 'writes by index');
      rejected(write(r'[{"$set": {"items.0.s": "x"}}]'), 'writes by index');
    });

    test('positional steps reach existing elements and are accepted', () {
      parse(write(r'{"$set": {"items.$.s": "x"}}'));
      parse(write(r'{"$set": {"items.$[].s": "x"}}'));
      parse(write(r'{"$set": {"ostats.$[e].hits": 5}}'));
    });

    test('a step through a nullable embedded object needs its required fields', () {
      const refusal = 'without Stats.label when stats is missing';
      rejected(write(r'{"$set": {"stats.hits": 5}}'), refusal);
      rejected(write(r'{"$inc": {"stats.hits": 1}}'), refusal);
      rejected(write(r'[{"$set": {"stats.hits": 5}}]'), refusal);
      rejected(write(r'{"$rename": {"nick": "stats.label"}}'), 'without Stats.hits when stats is missing');
    });

    test('writes under one parent count together, and a required embedded field is always there', () {
      parse(write(r'{"$set": {"stats.hits": 5, "stats.label": "x"}}'));
      parse(write(r'{"$set": {"stats.hits": 5}, "$setOnInsert": {"stats.label": "x"}}'));
      parse(write(r'{"$set": {"wrap.stats.hits": 5}}'));
      parse(write(r'{"$set": {"stats": {"hits": 5, "label": "x"}}}'));
    });
  });

  group('number types across slots and filters', () {
    String write(String arguments, String filter, String update, {bool upsert = false}) =>
        'a($arguments): ${upsert ? 'GLUpsertResult!' : 'GLUpdateResult!'} @glData(native: """{ "update": "orders", "updates": [ { "q": $filter, "u": $update'
        '${upsert ? ', "upsert": true' : ''} } ] }""")';

    Object? statement(String declaration, String key) => operation(parse(declaration), 'a').native!.statement[key];

    test('an Int argument written to a Long or Float field is bound with the tag of the field', () {
      final native = operation(parse(write('id: ID!, n: Int!, f: Int!', r'{"_id": {"$gl": "id"}}',
          r'{"$inc": {"hits": {"$gl": "n"}, "total": {"$gl": "f"}}}')), 'a').native!;
      expect(native.slotTags, {'n': GLStoreTag.wide, 'f': GLStoreTag.real});
    });

    test('an argument of the number type of its field has no tag of its own', () {
      final native = operation(parse(write('id: ID!, n: Long!, a: Int!', r'{"_id": {"$gl": "id"}}',
          r'{"$set": {"hits": {"$gl": "n"}, "age": {"$gl": "a"}}}')), 'a').native!;
      expect(native.slotTags, isEmpty);
    });

    test('one argument cannot be written to fields of two number types', () {
      rejected(write('id: ID!, n: Int!', r'{"_id": {"$gl": "id"}}', r'{"$set": {"hits": {"$gl": "n"}, "age": {"$gl": "n"}}}'),
          'use one argument per field type');
    });

    test('an input member of another number type than the field is refused', () {
      const inputs = 'input Wide { hits: Int }';
      rejected(write('id: ID!, w: Wide!', r'{"_id": {"$gl": "id"}}', r'{"$set": {"$gl": "w"}}'), 'writes', inputs: inputs);
      rejected(write('id: ID!, w: Wide!', r'{"_id": {"$gl": "id"}}', r'{"$set": {"hits": {"$gl": "w.hits"}}}'),
          "the slot 'w.hits' is Int and is written to a Long field",
          inputs: inputs);
    });

    test('the equalities of an upsert filter are tagged like the update', () {
      final filter = statement(
          write('id: ID!', r'{"_id": {"$gl": "id"}, "hits": 5, "age": 3, "total": {"$eq": 2}, "note": "x", "status": "NEW"}',
              r'{"$set": {"note": "y", "items": []}}', upsert: true),
          'q');
      expect(filter, {
        '_id': {r'$gl': 'id'},
        'hits': {r'$numberLong': '5'},
        'age': {r'$numberInt': '3'},
        'total': {r'$eq': {r'$numberDouble': '2'}},
        'note': 'x',
        'status': 'NEW',
      });
    });

    test('the filter of an update that does not upsert keeps its literals', () {
      expect(statement(write('id: ID!', r'{"hits": 5, "_id": {"$gl": "id"}}', r'{"$set": {"note": "y"}}'), 'q'), {'hits': 5, '_id': {r'$gl': 'id'}});
    });
  });

  group('null in expression lists', () {
    const nullable = 'is nullable and sits inside a list of an expression, where null would remove it and move the values after it';

    String update(String arguments, String slot) => '''a($arguments): GLUpdateResult! @glData(native: """{ "update": "orders", "updates": [ { "q": { "status": "x" },
      "u": [ { "\$set": { "note": { "\$concat": ["a", {"\$gl": "$slot"}] } } } ] } ] }""")''';

    test('a pipeline update refuses a nullable slot in a list', () {
      rejected(update('sep: String', 'sep'), 'sep $nullable');
      parse(update('sep: String!', 'sep'));
    });

    test('a dotted slot is checked at every step', () {
      const inputs = 'input SepInput { sep: String }';
      expect(() => parse(update('input: SepInput!', 'input.sep'), inputs: inputs), rejects('input.sep $nullable'));
      expect(() => parse(update('input: SepInput', 'input.sep'), inputs: inputs), rejects('input $nullable'));
    });
  });

  group('writes keep documents readable', () {
    const types = {'id': 'ID!', 's': 'String!', 'f': 'Float!', 'n': 'Float'};

    String signature(String update) {
      final used = [for (final name in types.keys) if (name == 'id' || update.contains('"\$gl": "$name"')) '$name: ${types[name]}'];
      return 'a(${used.join(', ')}): GLUpdateResult!';
    }

    String change(String update, {String? arguments}) =>
        '${arguments ?? signature(update)} @glData(native: """{ "update": "orders", "updates": [ { "q": { "_id": {"\$gl": "id"} }, "u": $update } ] }""")';

    void refusedUpdate(String update, String message) => rejected(change(update), message);

    test('a required field is not removed, renamed away or set to null', () {
      refusedUpdate(r'{ "$unset": { "status": "" } }', 'Order.status is required');
      refusedUpdate(r'{ "$set": { "status": null } }', 'Order.status');
      refusedUpdate(r'{ "$rename": { "status": "old" } }', 'Order.status is required');
      refusedUpdate(r'[ { "$unset": "status" } ]', 'Order.status is required');
      refusedUpdate(r'[ { "$unset": ["note", "status"] } ]', 'Order.status is required');
      refusedUpdate(r'[ { "$set": { "status": null } } ]', 'Order.status');
      refusedUpdate(r'{ "$unset": { "items.$.s": "" } }', 'OrderItem.sku is required');
      refusedUpdate(r'{ "$unset": { "items": "" } }', 'Order.items is required');
    });

    test('a value of another type is refused', () {
      refusedUpdate(r'{ "$set": { "status": 5 } }', 'a string is expected');
      refusedUpdate(r'{ "$set": { "total": "x" } }', 'a number is expected');
      refusedUpdate(r'{ "$set": { "items.$.qty": 1.5 } }', 'a whole number is expected');
      refusedUpdate(r'{ "$set": { "total": {"$gl": "s"} } }', "the slot 's' (String) does not fit");
      refusedUpdate(r'{ "$set": { "items.$[e].qty": {"$gl": "f"} } }', "the slot 'f' (Float) does not fit");
      refusedUpdate(r'{ "$inc": { "status": 1 } }', 'not a number');
      refusedUpdate(r'{ "$push": { "status": "x" } }', 'not a list');
      refusedUpdate(r'{ "$push": { "items": { "s": "a" } } }', 'OrderItem.qty is required');
      refusedUpdate(r'[ { "$set": { "total": "x" } } ]', 'a number is expected');
    });

    test('an input stored in an embedded field needs its required fields, with the same types', () {
      const inputs = {
        'Complete': 'input Complete { sku: String! @glField(name: "s") qty: Int! }',
        'Short': 'input Short { qty: Int! }',
        'Wrong': 'input Wrong { sku: String! @glField(name: "s") qty: String! }',
      };
      String push(String type) => change(r'{ "$push": { "items": {"$gl": "item"} } }', arguments: 'a(id: ID!, item: $type!): GLUpdateResult!');
      parse(push('Complete'), inputs: inputs['Complete']!);
      expect(() => parse(push('Short'), inputs: inputs['Short']!), rejects("the slot 'item' (Short) does not fit"));
      expect(() => parse(push('Wrong'), inputs: inputs['Wrong']!), rejects("the slot 'item' (Wrong) does not fit"));
    });

    test('a null one level down is refused, a null at the top is not', () {
      const inputs = 'input ItemIn { sku: String @glField(name: "s") qty: Int! }';
      final item = change(r'{ "$push": { "items": {"$gl": "i"} } }', arguments: 'a(id: ID!, i: ItemIn!): GLUpdateResult!');
      expect(() => parse(item, inputs: inputs), rejects("the slot 'i' (ItemIn) does not fit"));
      final tags = change(r'{ "$set": { "tags": {"$gl": "t"} } }', arguments: 'a(id: ID!, t: [String]!): GLUpdateResult!');
      expect(() => parse(tags), rejects("the slot 't' ([String]) does not fit"));
      final nested = change(r'{ "$set": {"$gl": "o"} }', arguments: 'a(id: ID!, o: OrderIn!): GLUpdateResult!');
      expect(
          () => parse(nested, inputs: 'input OrderIn { items: [ItemIn!] }\ninput ItemIn { sku: String @glField(name: "s") qty: Int! }'),
          rejects('OrderIn writes'));
      parse(change(r'{ "$set": { "tags": {"$gl": "t"} } }', arguments: 'a(id: ID!, t: [String!]!): GLUpdateResult!'));
      parse(item.replaceAll('ItemIn', 'ItemOk'), inputs: 'input ItemOk { sku: String! @glField(name: "s") qty: Int! }');
      parse(change(r'{ "$set": { "status": {"$gl": "s"} } }', arguments: 'a(id: ID!, s: String): GLUpdateResult!'));
    });

    test('a pipeline cannot project the document away, and an element is not unset to null', () {
      refusedUpdate(r'[ { "$project": { "status": 0 } } ]', 'would replace the whole document');
      refusedUpdate(r'[ { "$project": { "status": 1 } } ]', 'would replace the whole document');
      refusedUpdate(r'{ "$unset": { "items.0": "" } }', "would leave null in [OrderItem!]: use \$pull");
      refusedUpdate(r'[ { "$unset": "items.0" } ]', "would leave null in [OrderItem!]: use \$pull");
      parse(change(r'{ "$unset": { "marks.0": "" } }'));
    });

    test('an operator the check does not know, a mismatched literal or rename is refused', () {
      refusedUpdate(r'{ "$currentDate": { "status": true } }', 'not a date');
      refusedUpdate(r'{ "$rename": { "age": "nick" } }', "'age' is Order.age (Int), and 'nick' is Order.nick (String)");
      refusedUpdate(r'{ "$bit": { "age": { "and": 1 } } }', "'\$bit' is not supported in a native update");
      refusedUpdate(r'{ "$set": { "priority": "NOPE" } }', "'NOPE' is not a value of Priority");
      refusedUpdate(r'{ "$set": { "at": "yesterday" } }', 'a date is expected');
      refusedUpdate(r'{ "$pull": { "status": "x" } }', 'not a list');
      refusedUpdate(r'{ "$pullAll": { "tags": [1] } }', 'a string is expected');
      parse(change(r'{ "$currentDate": { "at": true } }'));
      parse(change(r'{ "$pull": { "tags": "x" }, "$pop": { "tags": 1 }, "$pullAll": { "tags": ["a"] } }'));
      parse(change(r'{ "$set": { "priority": "HIGH", "at": {"$date": "2024-01-01T00:00:00Z"} } }'));
      parse(change(r'{ "$rename": { "nick": "old" } }'));
      parse(change(r'{ "$set": { "hits": {"$numberLong": "5"} }, "$inc": { "hits": {"$numberLong": "1"} } }'));
      refusedUpdate(r'{ "$set": { "age": {"$numberLong": "5"} } }', 'a whole number is expected');
    });

    test('an optional field, an unknown key and a fitting type are accepted', () {
      parse(change(r'{ "$unset": { "note": "" } }'));
      parse(change(r'{ "$set": { "note": null } }'));
      parse(change(r'{ "$set": { "status": {"$gl": "id"}, "total": {"$gl": "f"}, "note": {"$gl": "s"} } }'));
      parse(change(r'{ "$set": { "legacy": 5 }, "$unset": { "gone": "" } }'));
      parse(change(r'{ "$inc": { "total": 1 } }'));
      parse(change(r'{ "$inc": { "total": {"$gl": "f"} } }'));
      parse(change(r'[ { "$set": { "total": { "$add": ["$total", 1] }, "status": "$note" } }, { "$unset": "note" } ]'));
      parse(change(r'{ "$set": { "items.$.s": "a", "items.$[e].qty": 2 }, "$push": { "items": { "s": "a", "qty": 1 } } }'));
    });

    group('a number literal is tagged as the type of its field', () {
      Object? written(String update) => operation(parse(change(update)), 'a').native!.statement['u'];
      Map<String, Object?> long(String n) => {r'$numberLong': n};
      Map<String, Object?> int32(String n) => {r'$numberInt': n};
      Map<String, Object?> real(String n) => {r'$numberDouble': n};

      test(r'by $set, $setOnInsert, $min and $max, not null, a slot or a tag', () {
        expect(written(r'{ "$set": { "hits": 5 }, "$setOnInsert": { "hits": 6 }, "$min": { "hits": 7 }, "$max": { "hits": -8 } }'), {
          r'$set': {'hits': long('5')},
          r'$setOnInsert': {'hits': long('6')},
          r'$min': {'hits': long('7')},
          r'$max': {'hits': long('-8')},
        });
        expect(written(r'{ "$set": { "age": 5, "total": 5, "hits": null, "note": null } }'), {
          r'$set': {'age': int32('5'), 'total': real('5'), 'hits': null, 'note': null}
        });
        expect(written(r'{ "$set": { "hits": {"$numberLong": "5"}, "legacy": 5, "total": 2.5 } }'), {
          r'$set': {'hits': long('5'), 'legacy': 5, 'total': real('2.5')}
        });
        expect(written(r'{ "$set": { "age": {"$numberInt": "5"}, "total": {"$numberDouble": "1e3"} } }'), {
          r'$set': {'age': int32('5'), 'total': real('1e3')}
        });
      });

      test(r'by $inc and $mul', () {
        expect(written(r'{ "$inc": { "hits": 2, "age": 2, "total": 2 }, "$mul": { "hits": 3 } }'), {
          r'$inc': {'hits': long('2'), 'age': int32('2'), 'total': real('2')},
          r'$mul': {'hits': long('3')},
        });
      });

      test(r'in a list of Long: $set, $push, $addToSet, $each and $pullAll', () {
        expect(
            written(r'{ "$set": { "scores": [1, 2] }, "$push": { "scores": 3 }, "$addToSet": { "scores": { "$each": [4, 5] } }, "$pullAll": { "scores": [6] } }'),
            {
              r'$set': {'scores': [long('1'), long('2')]},
              r'$push': {'scores': long('3')},
              r'$addToSet': {'scores': {r'$each': [long('4'), long('5')]}},
              r'$pullAll': {'scores': [long('6')]},
            });
      });

      test('in an embedded document and in one of its elements', () {
        expect(written(r'{ "$set": { "items.$.big": 5 }, "$push": { "items": { "s": "a", "qty": 1, "big": 9 } } }'), {
          r'$set': {r'items.$.big': long('5')},
          r'$push': {'items': {'s': 'a', 'qty': int32('1'), 'big': long('9')}},
        });
      });

      test(r'in a pipeline update: a literal, not an expression or a field path', () {
        expect(written(r'[ { "$set": { "hits": 5, "scores": [1], "age": 5, "note": "$status", "total": { "$add": ["$total", 1] } } } ]'), [
          {
            r'$set': {
              'hits': long('5'),
              'scores': [long('1')],
              'age': int32('5'),
              'note': r'$status',
              'total': {r'$add': [r'$total', 1]},
            }
          }
        ]);
      });

      test('a findAndModify that removes has no update to tag', () {
        final parser = parse('take: Order @glData(native: """{ "findAndModify": "orders", "query": { "status": "NEW" }, "remove": true }""")');
        expect(operation(parser, 'take').native!.template.containsKey('update'), isFalse);
      });

      test('a number beyond 32 bits is refused on an Int, beyond 64 bits on a Long', () {
        refusedUpdate(r'{ "$set": { "age": 3000000000 } }', 'does not fit 32 bits');
        refusedUpdate(r'{ "$inc": { "age": -2147483649 } }', 'does not fit 32 bits');
        refusedUpdate(r'{ "$set": { "age": {"$numberLong": "5"} } }', 'a whole number is expected');
        refusedUpdate(r'{ "$set": { "hits": {"$numberInt": "5"} } }', 'a whole number is expected');
        refusedUpdate(r'{ "$set": { "age": {"$numberDouble": "5"} } }', 'a whole number is expected');
        expect(written(r'{ "$set": { "age": 2147483647 } }'), {
          r'$set': {'age': int32('2147483647')}
        });
      });

      test('a number beyond 64 bits is refused, a number past 2^53 is kept whole', () {
        refusedUpdate(r'{ "$set": { "hits": 9223372036854775808 } }', 'a whole number is expected');
        expect(written(r'{ "$set": { "hits": 9007199254740993 } }'), {
          r'$set': {'hits': long('9007199254740993')}
        });
      });
    });
  });

  group('a dotted slot', () {
    const inputs = 'input NoteInput { text: String! @glField(name: "t") }\n'
        'input ItemInput { sku: String! @glField(name: "s") note: NoteInput tags: [String!] }';

    String set(String path) =>
        'a(id: ID!, item: ItemInput!): GLUpdateResult! @glData(native: """{ "update": "orders", "updates": [ { "q": { "_id": {"\$gl": "id"} }, "u": { "\$set": { "x": {"\$gl": "$path"} } } } ] }""")';

    test('is written with the stored names of the input fields', () {
      final parser = parse('${set('item.sku')}\n${set('item.note.text').replaceFirst('a(', 'b(')}', inputs: inputs);
      expect(operation(parser, 'a').native!.statement['u'], {
        r'$set': {'x': {r'$gl': 'item.s'}}
      });
      expect(operation(parser, 'b').native!.statement['u'], {
        r'$set': {'x': {r'$gl': 'item.note.t'}}
      });
    });

    test('is refused when a step is not there, or is not an input object', () {
      rejected(set('item.nope'), "the slot 'item.nope': ItemInput has no field 'nope'", inputs: inputs);
      rejected(set('id.x'), "the slot 'id.x': 'id' is not an input object", inputs: inputs);
      rejected(set('item.tags.x'), "the slot 'item.tags.x': 'tags' is not an input object", inputs: inputs);
    });
  });

  group('a native upsert', () {
    String upsert(String arguments, String query, String update, {String command = 'update'}) => command == 'update'
        ? 'a${arguments.isEmpty ? "" : "($arguments)"}: GLUpsertResult! @glData(native: """{ "update": "orders", "updates": [ { "q": $query, "u": $update, "upsert": true } ] }""")'
        : 'a${arguments.isEmpty ? "" : "($arguments)"}: Order @glData(native: """{ "findAndModify": "orders", "query": $query, "update": $update, "upsert": true, "new": true }""")';

    const required = 'an upsert can insert, and Order';

    test('counts the equalities of a top-level and, and the non-null fields of a whole input', () {
      parse(upsert('', r'{ "$and": [ { "_id": "x" }, { "status": "NEW" } ] }', r'{ "$set": { "total": 1, "items": [] } }'));
      const inputs = 'input NewOrder { status: String! total: Float! items: [OrderItemInput!]! }\n'
          'input OrderItemInput { sku: String! @glField(name: "s") qty: Int! addedAt: DateTime! }';
      parse(upsert('order: NewOrder!', r'{ "_id": "x" }', r'{ "$set": {"$gl": "order"} }'), inputs: inputs);
    });

    test('counts a non-null argument or a value in the command, in each operator', () {
      const cases = {
        r'{ "$set": { "status": {"$gl": "s"}, "total": 1, "items": [] } }': 's: String!',
        r'{ "$setOnInsert": { "status": "NEW", "total": 0, "items": [] } }': '',
        r'{ "$set": { "status": "NEW" }, "$inc": { "total": {"$gl": "t"} }, "$push": { "items": { "s": "a", "qty": 1 } } }':
            't: Float!',
        r'[ { "$set": { "status": "NEW", "total": {"$gl": "t"} } }, { "$addFields": { "items": [] } } ]': 't: Float!',
      };
      for (final entry in cases.entries) {
        parse(upsert(entry.value, r'{ "_id": "x" }', entry.key));
      }
    });

    test('counts an equality of the query', () {
      parse(upsert('s: String!', r'{ "status": {"$gl": "s"} }', r'{ "$set": { "total": 1, "items": [] } }'));
      parse(upsert('', r'{ "status": { "$eq": "NEW" } }', r'{ "$set": { "total": 1, "items": [] } }'));
    });

    test('a findAndModify is checked like an update', () {
      const update = r'{ "$set": { "total": 1, "items": [] } }';
      parse(upsert('', r'{ "status": "NEW" }', update, command: 'findAndModify'));
      expect(() => parse(upsert('', r'{ "total": 1 }', update, command: 'findAndModify')),
          rejects('$required.status'));
    });

    test('refuses a required field nothing writes', () {
      expect(() => parse(upsert('t: Float!', r'{ "_id": "x" }', r'{ "$set": { "total": {"$gl": "t"} } }')),
          rejects('$required.status (stored as status) is required'));
    });

    test('refuses a nullable argument, a null, an operator that is not an equality and an operator that does not insert', () {
      const cases = {
        r'{ "$set": { "status": {"$gl": "s"}, "total": 1, "items": [] } }': 's: String',
        r'{ "$set": { "status": null, "total": 1, "items": [] } }': '',
        r'{ "$unset": { "status": "" }, "$set": { "total": 1, "items": [] } }': '',
      };
      for (final entry in cases.entries) {
        expect(() => parse(upsert(entry.value, r'{ "_id": "x" }', entry.key)), rejects('$required.status'));
      }
      expect(() => parse(upsert('', r'{ "status": { "$gt": "A" } }', r'{ "$set": { "total": 1, "items": [] } }')),
          rejects('$required.status'));
    });

    test('refuses a pipeline stage it cannot read', () {
      for (final stage in [r'$match', r'$unset']) {
        expect(() => parse(upsert('', r'{ "_id": "x" }', '[ { "$stage": {} } ]')),
            rejects("cannot tell what an upsert inserts: '$stage' in a pipeline update; use \$set"));
      }
    });
  });

  group('accepts', () {
    test('an update, an upsert, a delete and a findAndModify', () {
      final parser = parse([
        field('markPaid(id: ID!): GLUpdateResult!', markPaid),
        field('saveTotals(id: ID!, total: Float!): GLUpsertResult!', saveTotals),
        field('purge: GLDeleteResult!', purge),
        'claim(worker: String!): Job @glData(entity: "Job", native: """$claim""")',
      ].join('\n'));

      final update = operation(parser, 'markPaid');
      expect(update.kind, GLOperationKind.native);
      expect(update.native!.command, GLNativeCommand.update);
      expect(update.native!.statementKey, 'updates');
      expect(update.native!.filterKey, 'q');
      expect(update.native!.updateKey, 'u');
      expect(update.resultKind, GLOperationKind.updateMany);
      expect(update.rejectsEmptyFilter, isTrue);

      final upsert = operation(parser, 'saveTotals');
      expect(upsert.resultKind, GLOperationKind.upsert);
      expect(upsert.native!.statement['upsert'], isTrue);

      final delete = operation(parser, 'purge');
      expect(delete.native!.command, GLNativeCommand.delete);
      expect(delete.native!.statementKey, 'deletes');
      expect(delete.native!.updateKey, isNull);
      expect(delete.native!.statement['limit'], 0);
      expect(delete.resultKind, GLOperationKind.deleteMany);

      final find = operation(parser, 'claim');
      expect(find.native!.command, GLNativeCommand.findAndModify);
      expect(find.native!.statementKey, isNull);
      expect(find.native!.filterKey, 'query');
      expect(find.native!.updateKey, 'update');
      expect(find.native!.returnsDocuments, isTrue);
      expect(find.resultKind, GLOperationKind.updateOne);
      expect(find.entity.token, 'Job');
    });

    test('a findAndModify that removes, returning a type that is not an entity', () {
      final parser = parse('take: JobState @glData(entity: "Job", native: """{ "findAndModify": "jobs", '
          '"query": { "status": "DONE" }, "remove": true, "fields": { "status": 1 } }""")');
      expect(operation(parser, 'take').resultKind, GLOperationKind.deleteOne);
      expect(operation(parser, 'take').native!.updateKey, isNull);
      expect(parser.storeTypes.map((t) => t.token), contains('JobState'));
    });

    test('an empty filter, when the field allows it', () {
      final parser = parse('${field('all: GLDeleteResult!', '{ "delete": "orders", "deletes": [ { "q": {}, "limit": 0 } ] }')}'
          ' @glAllowEmptyFilter');
      expect(operation(parser, 'all').rejectsEmptyFilter, isFalse);
    });
  });

  group('rejects', () {
    test('a write on Query and a read on Mutation', () {
      expect(() => parse('', queries: field('a(id: ID!): GLUpdateResult!', markPaid)), rejects('declare it on Mutation'));
      rejected(field('a: [Order!]!', '{ "find": "orders" }'), 'declare it on Query');
    });

    test('an insert', () {
      rejected(field('a: GLUpdateResult!', '{ "insert": "orders" }'), 'update, delete or findAndModify');
    });

    test('a collection that is not the entity\'s', () {
      rejected(field('a: GLDeleteResult!', '{ "delete": "other", "deletes": [ { "q": { "a": 1 }, "limit": 0 } ] }'),
          "the command writes 'other'");
    });

    test('a key it does not map', () {
      rejected(field('a: GLDeleteResult!', '{ "delete": "orders", "deletes": [], "ordered": true }'),
          "'ordered' is not supported in a delete yet");
      rejected(field('a: GLDeleteResult!', '{ "delete": "orders", "deletes": [ { "q": { "a": 1 }, "limit": 0, "hint": "x" } ] }'),
          "'hint' is not supported in a delete statement yet");
    });

    test('statements that are not exactly one', () {
      const message = 'exactly one statement';
      rejected(field('a: GLDeleteResult!', '{ "delete": "orders" }'), message);
      rejected(field('a: GLDeleteResult!', '{ "delete": "orders", "deletes": [] }'), message);
      rejected(field('a: GLDeleteResult!', '{ "delete": "orders", "deletes": { "q": {}, "limit": 0 } }'), message);
      rejected(
          field('a: GLDeleteResult!',
              '{ "delete": "orders", "deletes": [ { "q": { "a": 1 }, "limit": 0 }, { "q": { "a": 2 }, "limit": 0 } ] }'),
          message);
    });

    test('a statement that misses a key', () {
      rejected(field('a: GLUpdateResult!', '{ "update": "orders", "updates": [ { "q": { "a": 1 } } ] }'), "needs 'u'");
      rejected(field('a: GLUpdateResult!', r'{ "update": "orders", "updates": [ { "u": { "$set": { "a": 1 } } } ] }'),
          "needs 'q'");
      rejected(field('a: GLDeleteResult!', '{ "delete": "orders", "deletes": [ { "q": { "a": 1 } } ] }'), "needs 'limit'");
      rejected(field('a: GLDeleteResult!', '{ "delete": "orders", "deletes": [ { "q": { "a": 1 }, "limit": 2 } ] }'),
          "'limit' is 0 or 1");
    });

    test('a flag that is not written out', () {
      rejected(
          field('a(m: Boolean!): GLUpdateResult!',
              r'{ "update": "orders", "updates": [ { "q": { "a": 1 }, "u": { "$set": { "a": 1 } }, "multi": {"$gl": "m"} } ] }'),
          "'multi' is written out as true or false");
      rejected(
          field('a(m: Int!): GLDeleteResult!',
              r'{ "delete": "orders", "deletes": [ { "q": { "a": 1 }, "limit": {"$gl": "m"} } ] }'),
          "'limit' is 0 or 1");
      rejected('a: Job @glData(entity: "Job", native: """{ "findAndModify": "jobs", "query": { "a": 1 }, "remove": 1 }""")',
          "'remove' is written out as true or false");
    });

    test('a findAndModify with both or neither of update and remove', () {
      const message = "'update' or \"remove\": true, exactly one";
      rejected('a: Job @glData(entity: "Job", native: """{ "findAndModify": "jobs", "query": { "a": 1 } }""")', message);
      rejected(
          r'a: Job @glData(entity: "Job", native: """{ "findAndModify": "jobs", "query": { "a": 1 }, "remove": true, "update": { "$set": { "a": 1 } } }""")',
          message);
    });

    test('a replacement', () {
      const message = 'would replace the whole document';
      rejected(field('a: GLUpdateResult!', '{ "update": "orders", "updates": [ { "q": { "a": 1 }, "u": { "a": 2 } } ] }'),
          message);
      rejected(
          field('a(d: String!): GLUpdateResult!',
              r'{ "update": "orders", "updates": [ { "q": { "a": 1 }, "u": {"$gl": "d"} } ] }'),
          message);
      for (final stage in [r'$replaceRoot', r'$replaceWith']) {
        rejected(
            field('a: GLUpdateResult!', '{ "update": "orders", "updates": [ { "q": { "a": 1 }, "u": [ { "$stage": {} } ] } ] }'),
            message);
      }
      rejected('a: Job @glData(entity: "Job", native: """{ "findAndModify": "jobs", "query": { "a": 1 }, "update": { "a": 1 } }""")',
          message);
    });

    test('a return type that does not fit', () {
      rejected(field('a(id: ID!): GLUpsertResult!', markPaid), 'returns GLUpdateResult');
      rejected(field('a(id: ID!, total: Float!): GLUpdateResult!', saveTotals), 'returns GLUpsertResult');
      rejected(field('a: Int!', purge), 'returns GLDeleteResult');
      rejected('a(worker: String!): Job! @glData(entity: "Job", native: """$claim""")', 'must be nullable');
      rejected('a(worker: String!): [Job!] @glData(entity: "Job", native: """$claim""")', 'one document');
      rejected('a(worker: String!): GLUpdateResult @glData(entity: "Job", native: """$claim""")', 'one document');
    });

    test('a literal empty filter', () {
      const message = 'the filter is empty';
      rejected(field('a: GLDeleteResult!', '{ "delete": "orders", "deletes": [ { "q": {}, "limit": 0 } ] }'), message);
      rejected(
          r'a: Job @glData(entity: "Job", native: """{ "findAndModify": "jobs", "update": { "$set": { "a": 1 } } }""")',
          message);
    });

    test('a stage that writes to another collection', () {
      rejected(field('a: GLUpdateResult!', r'{ "update": "orders", "updates": [ { "q": { "a": 1 }, "u": [ { "$merge": "x" } ] } ] }'),
          r"'$merge' writes");
    });

    test('a projection that leaves out what the result needs', () {
      rejected(
          'a: Job @glData(entity: "Job", native: """{ "findAndModify": "jobs", "query": { "a": 1 }, "remove": true, "fields": { "worker": 1 } }""")',
          'leaves out Job.status');
    });

    test('allow-empty-filter on a native read', () {
      expect(() => parse('', queries: '${field('a: [Order!]!', '{ "find": "orders" }')} @glAllowEmptyFilter'),
          rejects('does not apply to a native read'));
    });
  });

  group('input arguments', () {
    final add = field('addItem(id: ID!, item: OrderItemInput!): GLUpdateResult!', addItem);
    final loose = field('addItem(id: ID!, item: OrderItemInput!): GLUpdateResult!', addItem.replaceFirst('"items"', '"extras"'));

    List<String> keys(GLParser parser, String input) =>
        [for (final m in parser.documentShapes[parser.inputs[input]!]!.members) m.storedName];

    test('are stored under their own names, or those of glField', () {
      final parser = parse(add, inputs: itemInput);
      expect(keys(parser, 'OrderItemInput'), ['s', 'qty', 'addedAt']);
      final members = parser.documentShapes[parser.inputs['OrderItemInput']!]!.members;
      expect([for (final m in members) parser.storeTagOf(m.target)], [null, GLStoreTag.whole, GLStoreTag.dateTime]);
    });

    test('nest, come in lists, and encode each field by its own type', () {
      final parser = parse(
          field('a(id: ID!, items: [Line!]!): GLUpdateResult!',
              r'{ "update": "orders", "updates": [ { "q": { "_id": {"$gl": "id"} }, "u": { "$push": { "extras": { "$each": {"$gl": "items"} } } } } ] }'),
          inputs: 'input Line { id: ID! note: Note priority: Priority } input Note { text: String! @glField(name: "t") }');
      expect(keys(parser, 'Line'), ['id', 'note', 'priority']);
      expect(keys(parser, 'Note'), ['t']);
      // No @glId in an input, so an ID is a string.
      expect(parser.storeTagOf(parser.documentShapes[parser.inputs['Line']!]!.members.first.target), isNull);
      expect(parser.storeEnums.map((e) => e.token), contains('Priority'));
    });

    test('are not accepted by a native read', () {
      expect(
          () => parse('', inputs: itemInput.replaceFirst('@glField(name: "s")', ''), queries: field('a(item: OrderItemInput!): [Order!]!', r'{ "find": "orders", "filter": { "items": {"$gl": "item"} } }')),
          rejects('a native argument is a scalar, an enum or a list of them'));
    });

    test('are not types', () {
      rejected(field('a(id: ID!, item: OrderItem!): GLUpdateResult!', addItem), 'an input or a list of one');
    });

    test('keep glField to themselves', () {
      rejected(field('markPaid(id: ID!): GLUpdateResult!', markPaid), 'only applies to the inputs of native writes',
          inputs: 'input Other { a: String @glField(name: "b") }');
      rejected(loose, 'takes only a name', inputs: itemInput.replaceFirst('name: "s"', 'storage: COLUMNS'));
      rejected(loose, "stored name 'qty' is already used", inputs: itemInput.replaceFirst('name: "s"', 'name: "qty"'));
    });

    test('have one role', () {
      const insert = 'create(order: NewOrder!): ID!';
      rejected('$insert\n$loose', 'is also',
          inputs: 'input OrderItemInput { sku: String! qty: Int! } '
              'input NewOrder { status: String! total: Float! items: [OrderItemInput!]! }');
      rejected(
          field('a(id: ID!, item: Filter!): GLUpdateResult!', addItem.replaceFirst('"items"', '"extras"')), 'is also',
          inputs: 'input Filter @glFilter(entity: "Order") { status: String }');
    });
  });
}
