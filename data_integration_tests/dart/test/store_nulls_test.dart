import 'dart:convert';
import 'dart:io';

import 'package:data_store_tests/clients/nulls/types/appointment.dart';
import 'package:data_store_tests/clients/nulls/types/customer.dart';
import 'package:test/test.dart';

typedef Doc = Map<String, dynamic>;

dynamic wire(Doc value) => jsonDecode(jsonEncode(value), reviver: (key, inner) {
      if (inner is Map && inner.length == 1 && inner[r'$glLong'] is String) return int.parse(inner[r'$glLong'] as String);
      if (inner is Map && inner.length == 1 && inner[r'$glInt'] is String) return int.parse(inner[r'$glInt'] as String);
      if (inner is Map && inner.length == 1 && inner[r'$glDouble'] is String) return double.parse(inner[r'$glDouble'] as String);
      return inner;
    });

void main() {
  final table = jsonDecode(File('../fixtures/store_nulls_cases.json').readAsStringSync()) as Doc;

  group('toStore writes the nulls toJson leaves out', () {
    for (final c in (table['cases'] as List).cast<Doc>()) {
      test(c['name'], () {
        final store = c['store'] as Doc;
        final Doc stored;
        final Doc json;
        if (c['type'] == 'Customer') {
          final value = Customer.fromStore(store);
          stored = value.toStore();
          json = value.toJson();
        } else {
          final value = Appointment.fromStore(store);
          stored = value.toStore();
          json = value.toJson();
        }
        expect(wire(stored), c['toStore']);
        expect(wire(json), c['toJson']);
      });
    }
  });
}
