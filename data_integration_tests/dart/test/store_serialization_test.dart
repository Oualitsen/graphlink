import 'dart:convert';
import 'dart:io';

import 'package:data_store_tests/generated/client/graph_link_store.dart';
import 'package:data_store_tests/generated/types/appointment.dart';
import 'package:data_store_tests/generated/types/counter.dart';
import 'package:data_store_tests/generated/types/customer.dart';
import 'package:test/test.dart';

typedef Doc = Map<String, dynamic>;

class Model<T> {
  final T Function(Doc) fromStore;
  final Doc Function(T) toStore;
  final T Function(Doc) fromJson;
  final Doc Function(T) toJson;

  Model(this.fromStore, this.toStore, this.fromJson, this.toJson);

  Doc write(Object? value) => toStore(value as T);

  void check(Doc store, Doc expectedStore, Doc expectedJson) {
    final value = fromStore(store);
    final expected = normalize(expectedStore);
    expect(normalize(wire(toStore(value))), expected, reason: 'toStore');
    expect(normalize(wire(toJson(value))), normalize(expectedJson), reason: 'toJson');
    expect(normalize(wire(toStore(fromStore(wire(toStore(value)))))), expected, reason: 'toStore twice');
    expect(normalize(wire(toStore(fromJson(wire(toJson(value)))))), expected, reason: 'toStore after fromJson');
  }
}

final models = <String, Model>{
  'Customer': Model<Customer>(Customer.fromStore, (v) => v.toStore(), Customer.fromJson, (v) => v.toJson()),
  'Appointment': Model<Appointment>(Appointment.fromStore, (v) => v.toStore(), Appointment.fromJson, (v) => v.toJson()),
  'Counter': Model<Counter>(Counter.fromStore, (v) => v.toStore(), Counter.fromJson, (v) => v.toJson()),
};

/// Through JSON text, as an adapter or an API would see the map; a number tag reads as its number, as the driver returns it.
Doc wire(Doc value) => jsonDecode(jsonEncode(value), reviver: (key, inner) {
      if (inner is Map && inner.length == 1 && inner[r'$numberLong'] is String) return int.parse(inner[r'$numberLong'] as String);
      if (inner is Map && inner.length == 1 && inner[r'$numberInt'] is String) return int.parse(inner[r'$numberInt'] as String);
      if (inner is Map && inner.length == 1 && inner[r'$numberDouble'] is String) return double.parse(inner[r'$numberDouble'] as String);
      return inner;
    }) as Doc;

/// A missing key equals a null one.
dynamic normalize(dynamic value) {
  if (value is List) return value.map(normalize).toList();
  if (value is Map) {
    return {
      for (final e in value.entries)
        if (e.value != null) e.key: normalize(e.value)
    };
  }
  return value;
}

void main() {
  final path = Platform.environment['FIXTURES'] ?? '../fixtures/store_cases.json';
  final table = jsonDecode(File(path).readAsStringSync()) as Doc;

  group('documents round trip', () {
    for (final c in (table['cases'] as List).cast<Doc>()) {
      test(c['name'], () {
        models[c['type']]!.check(c['store'] as Doc, (c['toStore'] ?? c['store']) as Doc, c['json'] as Doc);
      });
    }
  });

  group('an unknown enum value from the API cannot be stored', () {
    for (final c in (table['unwritable'] as List).cast<Doc>()) {
      test(c['name'], () {
        final model = models[c['type']]!;
        final value = model.fromJson(c['json'] as Doc);
        expect(() => model.write(value), throwsKind(GLDbErrorKind.invalidArgument));
      });
    }
  });

  group('edge values can be stored', () {
    for (final c in (table['writable'] as List).cast<Doc>()) {
      test(c['name'], () {
        final model = models[c['type']]!;
        model.write(model.fromJson(c['json'] as Doc));
      });
    }
  });

  group('invalid documents are rejected', () {
    for (final c in (table['invalid'] as List).cast<Doc>()) {
      test(c['name'], () {
        expect(() => models[c['type']]!.fromStore(c['store'] as Doc), throwsKind(GLDbErrorKind.decode));
      });
    }
  });
}

Matcher throwsKind(GLDbErrorKind kind) =>
    throwsA(isA<GLDbException>().having((e) => e.kind, 'kind', kind));
