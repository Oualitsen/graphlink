import 'package:graphlink/src/config.dart';
import 'package:graphlink/src/grammar_factory.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/serializers/java/java_serializer.dart';
import 'package:test/test.dart';

const schema = r'''
type Booking @glEntity(name: "bookings") { id: ID! @glId label: String! ward: Ward }
type Ward { code: String! }
input BookingFilter @glFilter(entity: "Booking") { label: String }
type Query { a: String }
''';

GeneratorConfig java(Map<String, dynamic> options) => GeneratorConfig.fromJson({
      'mongodbConfig': {
        'java': {'packageName': 'com.example.db', ...options}
      },
    });

void main() {
  test('record output is off for database generation whatever the java options say', () {
    expect(java({'inputAsRecord': true, 'typeAsRecord': true}).mongodbConfig!.javaRecordsEnabled, isFalse);
  });

  test('no warning when the record options are unset', () {
    expect(java({}).mongodbConfig!.javaRecordWarning, isNull);
  });

  test('one warning names the record options that are set', () {
    expect(java({'inputAsRecord': true}).mongodbConfig!.javaRecordWarning, contains('inputAsRecord ignored for the data layer'));
    expect(java({'inputAsRecord': true, 'typeAsRecord': true}).mongodbConfig!.javaRecordWarning,
        contains('inputAsRecord and typeAsRecord ignored for the data layer'));
  });

  test('entities and filters are classes when the options ask for records', () {
    final config = java({'inputAsRecord': true, 'typeAsRecord': true});
    final parser = createGrammar(config);
    parser.parse(schema, validate: false);
    parser.parse(buildExtraGql(parser, config)!);
    final mongo = config.mongodbConfig!;
    final serializer = JavaSerializer(parser,
        inputsAsRecords: mongo.javaRecordsEnabled, typesAsRecords: mongo.javaRecordsEnabled, importPrefix: 'com.example.db');
    final entity = serializer.serializeTypeDefinition(parser.types['Booking']!);
    final filter = serializer.serializeInputDefinition(parser.filterInputs.first);
    expect(entity, contains('public class Booking'));
    expect(entity, isNot(contains('record')));
    expect(filter, contains('public class BookingFilter'));
    expect(filter, isNot(contains('record')));
  });
}
