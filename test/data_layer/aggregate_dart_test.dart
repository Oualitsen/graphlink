import 'dart:io';

import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/generators/database_generator.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:test/test.dart';

const schema = r'''
scalar DateTime
scalar Date
scalar Millis
enum Status { NEW PAID }
type Address { city: String! }
type Order @glEntity(name: "orders") {
  id: ID! @glId
  customerId: String
  status: Status!
  total: Float!
  createdAt: DateTime!
  address: Address!
}
input OrderFilter @glFilter(entity: "Order") { customerId: String status: Status }

type CustomerRevenue {
  customerId: String  @glGroupBy(field: "customerId")
  orders: Long!       @glAggregate(fn: COUNT)
  total: Float!       @glAggregate(fn: SUM, field: "total")
  average: Float      @glAggregate(fn: AVG, field: "total")
  last: DateTime      @glAggregate(fn: MAX, field: "createdAt")
}
type MonthlyRevenue {
  month: DateTime!  @glGroupBy(field: "createdAt", trunc: MONTH)
  total: Float!     @glAggregate(fn: SUM, field: "total")
}
type OrderTotals {
  orders: Long!   @glAggregate(fn: COUNT)
  total: Float!   @glAggregate(fn: SUM, field: "total")
  cities: [String!]! @glAggregate(fn: COLLECT_DISTINCT, field: "address.city")
}
input CustomerRevenueFilter @glFilter(entity: "CustomerRevenue") { orders: Long total: Float }
extend type Query @glData(entity: "Order") {
  revenueByCustomer(filter: OrderFilter, having: CustomerRevenueFilter): [CustomerRevenue!]!
  revenueByMonth(filter: OrderFilter): [MonthlyRevenue!]!
  orderTotals(filter: OrderFilter): OrderTotals!
}
''';

void main() {
  late Directory directory;
  late Map<String, String> files;

  setUpAll(() async {
    directory = Directory.systemTemp.createTempSync('dart_aggregate');
    final config = GeneratorConfig.fromJson({
      'outputDir': directory.path,
      'typeMappings': {'DateTime': 'String', 'Date': 'String', 'Millis': 'int'},
      'mongodbConfig': {'dart': {'packageName': 'db'}},
    });
    final parser = createGrammar(config)..parse(schema, validate: false);
    parser.parse(buildExtraGql(parser, config)!);
    final paths = await generateDatabaseClasses(parser, config, DateTime.now());
    files = {for (final path in paths) path.substring(directory.path.length + 1): File(path).readAsStringSync()};
  });

  tearDownAll(() => directory.deleteSync(recursive: true));

  test('a grouped result is a list, with the filter, the having filter and the options', () {
    final queries = files['client/graph_link_data_queries.dart']!;
    expect(
        queries,
        contains('Future<List<CustomerRevenue>> revenueByCustomer({\n'
            '      OrderFilter? filter,\n'
            '      CustomerRevenueFilter? having,\n'
            '      GLRevenueByCustomerOptions? options\n'
            '   }) async {'));
    expect(queries, contains("glVariables__['having'] = having?.toStore();"));
    expect(queries, contains("glVariables__['sortDocument'] = GLDbBinder.sortDocument(glStore__?['sort']);"));
    expect(queries, contains("_adapter.execute({'native': GLDbBinder.bind(_glRevenueByCustomer, glVariables__)});"));
    expect(queries, contains('return [for (final glDocument__ in GLDbBinder.documents(glResult__)) CustomerRevenue.fromStore(glDocument__)];'));
  });

  test('a result of one row falls back to the empty row when the store returns none', () {
    final queries = files['client/graph_link_data_queries.dart']!;
    expect(queries, contains('Future<OrderTotals> orderTotals({\n      OrderFilter? filter\n   }) async {'));
    expect(
        queries,
        contains("return OrderTotals.fromStore(glDocuments__.isEmpty ? <String, dynamic>{'orders': 0, 'total': 0, 'cities': <dynamic>[]} "
            ': glDocuments__.first);'));
  });

  test('the options take a time zone only when a key cuts a date', () {
    final monthly = files['inputs/glrevenue_by_month_options.dart']!;
    expect(monthly, contains('GLRevenueByMonthOptions timezone(String? timezone) {'));
    expect(monthly, contains("'timezone': _timezone,"));
    expect(files['inputs/glrevenue_by_customer_options.dart'], isNot(contains('timezone')));
  });

  test('the result classes only read what the store returns', () {
    expect(files['types/customer_revenue.dart'], contains('static CustomerRevenue fromStore(Map<String, dynamic> json) {'));
    expect(files['enums/gl_customer_revenue_sort_field.dart'], contains("orders('orders')"));
    expect(files['enums/gl_order_totals_sort_field.dart'], isNot(contains('cities')));
  });

  test('the other languages say they do not generate aggregations yet', () async {
    final other = GeneratorConfig.fromJson({
      'outputDir': directory.path,
      'typeMappings': {'DateTime': 'String', 'Date': 'String', 'Millis': 'int'},
      'mongodbConfig': {'swift': {'moduleName': 'Db'}},
    });
    final parser = createGrammar(other)..parse(schema, validate: false);
    parser.parse(buildExtraGql(parser, other)!);
    await expectLater(generateDatabaseClasses(parser, other, DateTime.now()),
        throwsA(isA<ParseException>().having((e) => e.errorMessage, 'message', contains('aggregations are only generated for Dart, TypeScript, Python, Go, Java and Kotlin so far'))));
  });
}
