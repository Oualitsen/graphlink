import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_argument.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_queries.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';

enum GLAggregateFn {
  count('COUNT'),
  countDistinct('COUNT_DISTINCT'),
  sum('SUM'),
  avg('AVG'),
  min('MIN'),
  max('MAX'),
  stdDevPop('STD_DEV_POP'),
  stdDevSamp('STD_DEV_SAMP'),
  collect('COLLECT'),
  collectDistinct('COLLECT_DISTINCT');

  final String directiveName;

  const GLAggregateFn(this.directiveName);

  bool get collects => this == collect || this == collectDistinct;

  /// The value of the function over no document at all, which a result of a single row falls back to.
  bool get emptyIsZero => this == count || this == countDistinct || this == sum;
}

enum GLGroupKeyKind { plain, trunc, part }

/// How the date a key is cut from is stored.
enum GLDateForm {
  /// A BSON date.
  date,

  /// A string `yyyy-MM-dd`.
  isoDate,
  epochMillis,
  epochSeconds,
}

/// A group key of an aggregation: [resultField] of the result type holds the value of [storedPath].
class GLGroupKey {
  final GLField resultField;
  final String storedPath;
  final GLGroupKeyKind kind;

  /// The `GLDateTrunc` or `GLDatePart` value, for the kinds that cut a date.
  final String? unit;
  final GLDateForm? dateForm;

  const GLGroupKey(this.resultField, this.storedPath, this.kind, {this.unit, this.dateForm});

  /// The key is written back in the stored form of its field, so the result decodes it with the field's own codec.
  bool get usesTimeZone => kind != GLGroupKeyKind.plain && dateForm != GLDateForm.isoDate;
}

class GLAccumulator {
  final GLField resultField;
  final GLAggregateFn fn;

  /// Null for a `COUNT` of rows.
  final String? storedPath;

  const GLAccumulator(this.resultField, this.fn, this.storedPath);
}

/// What an aggregation computes: one row per combination of [keys], or one row for everything.
class GLAggregateOperation {
  final GLTypeDefinition resultType;
  final List<GLGroupKey> keys;
  final List<GLAccumulator> accumulators;

  /// The row of a result with no key when nothing matches, in the stored form; the store returns no row then.
  final Map<String, Object?> emptyRow;

  const GLAggregateOperation(this.resultType, this.keys, this.accumulators, this.emptyRow);

  bool get grouped => keys.isNotEmpty;

  bool get usesTimeZone => keys.any((k) => k.usesTimeZone);
}

enum _Kind { text, boolean, integer, float, decimal, time, enumeration, other }

class _Source {
  final GLField field;
  final String storedPath;
  final bool nullable;
  final _Kind kind;
  final GLDateForm? dateForm;

  const _Source(this.field, this.storedPath, this.nullable, this.kind, this.dateForm);

  String get token => field.type.token;

  bool get numeric => kind == _Kind.integer || kind == _Kind.float || kind == _Kind.decimal;
}

extension GLGrammarAggregateExtension on GLParser {
  /// The object types whose fields carry [glGroupBy] or [glAggregate].
  Set<GLTypeDefinition> get aggregateResultTypes => {
        for (final type in types.values)
          if (type.fields.any(_isAggregateField)) type
      };

  bool _isAggregateField(GLField field) => field.hasDirective(glGroupBy) || field.hasDirective(glAggregate);

  /// The declaration rules that need no entity.
  void validateAggregateTypes() {
    final results = aggregateResultTypes;
    if (results.isEmpty) return;
    for (final type in results) {
      for (final field in type.fields) {
        final path = '${type.token}.${field.name.token}';
        Never fail(String message) => throw ParseException('$path: $message', info: field.name);
        final both = field.hasDirective(glGroupBy) && field.hasDirective(glAggregate);
        if (!_isAggregateField(field) || both) {
          fail('a field of an aggregate result type has exactly one of $glGroupBy and $glAggregate');
        }
        for (final other in [glId, glField, glResolved]) {
          if (field.hasDirective(other)) fail('$other is not allowed on an aggregate result type');
        }
      }
      if (type.hasDirective(glEntity)) {
        throw ParseException('${type.token}: an aggregate result type cannot be an entity', info: type.tokenInfo);
      }
    }
    for (final type in types.values.where((t) => !results.contains(t))) {
      for (final field in type.fields) {
        if (results.contains(types[field.type.firstType.token]) && !_isRoot(type)) {
          throw ParseException(
              '${type.token}.${field.name.token}: ${field.type.firstType.token} is an aggregate result, which no type can hold',
              info: field.name);
        }
      }
    }
  }

  bool _isRoot(GLTypeDefinition type) => GLQueryType.values.any((t) => schema.getByQueryType(t) == type.token);

  /// Whether [field] of a root type returns an aggregate result.
  bool isAggregateField(GLField field) => aggregateResultTypes.any((t) => t.token == field.type.firstType.token);

  GLDataOperation classifyAggregate(String root, GLField field, GLTypeDefinition entity, {required bool query}) {
    final path = '$root.${field.name.token}';
    Never fail(String message, [GLArgumentDefinition? argument]) =>
        throw ParseException('$path: $message', info: argument?.tokenInfo ?? field.name);

    if (!query) fail('an aggregation reads: declare it on Query');
    if (field.hasDirective(glAllowEmptyFilter)) fail('$glAllowEmptyFilter only applies to updates and deletes');
    final result = types[field.type.firstType.token]!;
    final aggregate = _aggregateOf(path, result, entity, fail);

    GLArgumentDefinition? filter;
    GLArgumentDefinition? having;
    for (final argument in field.arguments) {
      final input = inputs[argument.type.firstType.token];
      final directive = input?.getDirectiveByName(glFilter);
      if (directive == null) fail('an aggregation takes only $glFilter inputs, not ${argument.type.firstType.token}', argument);
      if (argument.type.isList) fail('a filter cannot be a list', argument);
      final target = directive.getArgValueAsString(glFilterEntityArg);
      if (target == result.token) {
        if (!aggregate.grouped) fail('a result of one row cannot be filtered: it would make the row optional', argument);
        if (having != null) fail('only one filter of ${result.token} is allowed', argument);
        having = argument;
      } else if (target == entity.token) {
        if (filter != null) fail('only one filter of ${entity.token} is allowed', argument);
        filter = argument;
      } else {
        fail("'${input!.token}' filters '$target', not ${entity.token} or ${result.token}", argument);
      }
    }
    final type = field.type;
    if (aggregate.grouped) {
      final fits = type is GLListType && !type.nullable && !type.type.nullable && type.type is! GLListType;
      if (!fits) fail('an aggregation with a $glGroupBy returns [${result.token}!]!');
    } else if (type.isList || type.nullable) {
      fail('an aggregation without a $glGroupBy returns ${result.token}!');
    }
    return GLDataOperation(field, GLOperationKind.aggregate, entity,
        filter: filter, having: having, aggregate: aggregate);
  }

  GLAggregateOperation _aggregateOf(
      String path, GLTypeDefinition result, GLTypeDefinition entity, Never Function(String) fail) {
    final keys = <GLGroupKey>[];
    final accumulators = <GLAccumulator>[];
    final emptyRow = <String, Object?>{};
    for (final field in result.fields) {
      final member = '${result.token}.${field.name.token}';
      Never reject(String message) => throw ParseException('$path: $member: $message', info: field.name);

      final groupBy = field.getDirectiveByName(glGroupBy);
      if (groupBy != null) {
        keys.add(_keyOf(field, groupBy.getArgValueAsString(glGroupByFieldArg), groupBy.getArgValueAsString(glGroupByTruncArg),
            groupBy.getArgValueAsString(glGroupByPartArg), entity, reject));
        continue;
      }
      final aggregate = field.getDirectiveByName(glAggregate)!;
      final fn = GLAggregateFn.values.firstWhere((f) => f.directiveName == aggregate.getArgValueAsString(glAggregateFnArg));
      final accumulator = _accumulatorOf(field, fn, aggregate.getArgValueAsString(glAggregateFieldArg), entity, reject);
      accumulators.add(accumulator);
      emptyRow[field.name.token] = _emptyValue(field, fn);
    }
    return GLAggregateOperation(result, keys, accumulators, keys.isEmpty ? emptyRow : const {});
  }

  Object? _emptyValue(GLField field, GLAggregateFn fn) {
    if (fn.collects) return const <Object?>[];
    if (!fn.emptyIsZero) return null;
    return valueKindOf(field.type.token) == GLValueKind.decimal ? {r'$numberDecimal': '0'} : 0;
  }

  GLGroupKey _keyOf(GLField field, String? sourcePath, String? trunc, String? part, GLTypeDefinition entity,
      Never Function(String) fail) {
    if (sourcePath == null) fail('$glGroupBy needs a field');
    if (trunc != null && part != null) fail('$glGroupBy takes trunc or part, not both');
    final source = _sourceOf(entity, sourcePath, fail);
    if (source.kind == _Kind.other && !_isScalar(source.token)) fail("'$sourcePath' cannot be a group key");
    final kind = trunc != null ? GLGroupKeyKind.trunc : (part != null ? GLGroupKeyKind.part : GLGroupKeyKind.plain);
    if (kind != GLGroupKeyKind.plain) {
      if (source.dateForm == null) fail(_notATime(sourcePath, source));
      final unit = trunc ?? part;
      if (source.dateForm == GLDateForm.isoDate && (unit == 'HOUR' || unit == 'MINUTE')) {
        fail("'$sourcePath' is a Date, which has no $unit");
      }
    }
    final expected = kind == GLGroupKeyKind.part ? 'Int' : source.token;
    _expectType(field, expected, fail, nullable: source.nullable ? true : null);
    return GLGroupKey(field, source.storedPath, kind,
        unit: trunc ?? part, dateForm: kind == GLGroupKeyKind.plain ? null : source.dateForm);
  }

  GLAccumulator _accumulatorOf(
      GLField field, GLAggregateFn fn, String? sourcePath, GLTypeDefinition entity, Never Function(String) fail) {
    if (sourcePath == null) {
      if (fn != GLAggregateFn.count) fail('${fn.directiveName} needs a field');
      _expectType(field, null, fail, anyOf: const ['Long', 'Int'], nullable: false);
      return GLAccumulator(field, fn, null);
    }
    final source = _sourceOf(entity, sourcePath, fail);
    switch (fn) {
      case GLAggregateFn.count:
      case GLAggregateFn.countDistinct:
        _expectType(field, null, fail, anyOf: const ['Long', 'Int'], nullable: false);
        break;
      case GLAggregateFn.sum:
        _requireNumeric(source, fn, sourcePath, fail);
        final builtIn = source.kind == _Kind.integer ? 'Long' : (source.kind == _Kind.float ? 'Float' : 'BigDecimal');
        _expectType(field, null, fail, anyOf: {builtIn, if (_isScalar(source.token)) source.token}.toList(), nullable: false);
        break;
      case GLAggregateFn.avg:
        _requireNumeric(source, fn, sourcePath, fail);
        _expectType(field, source.kind == _Kind.decimal ? 'BigDecimal' : 'Float', fail, nullable: true, why: fn);
        break;
      case GLAggregateFn.stdDevPop:
      case GLAggregateFn.stdDevSamp:
        _requireNumeric(source, fn, sourcePath, fail);
        _expectType(field, 'Float', fail, nullable: true, why: fn);
        break;
      case GLAggregateFn.min:
      case GLAggregateFn.max:
        if (!_isOrdered(source)) fail("${fn.directiveName} needs an ordered field, and '$sourcePath' is a ${source.token}");
        _expectType(field, source.token, fail, nullable: true, why: fn);
        break;
      case GLAggregateFn.collect:
      case GLAggregateFn.collectDistinct:
        final type = field.type;
        final fits = type is GLListType && !type.nullable && !type.type.nullable && type.type is! GLListType;
        if (!fits || type.firstType.token != source.token) fail('${fn.directiveName} of ${source.token} returns [${source.token}!]!');
    }
    return GLAccumulator(field, fn, source.storedPath);
  }

  void _requireNumeric(_Source source, GLAggregateFn fn, String path, Never Function(String) fail) {
    if (!source.numeric) fail("${fn.directiveName} needs a number, and '$path' is a ${source.token}");
  }

  bool _isOrdered(_Source source) =>
      source.numeric ||
      source.kind == _Kind.time ||
      source.kind == _Kind.text ||
      (source.kind == _Kind.other && isOrderedToken(source.token));

  /// [token], or one of [anyOf], as a plain value; [nullable] null accepts both.
  void _expectType(GLField field, String? token, Never Function(String) fail,
      {List<String>? anyOf, bool? nullable, GLAggregateFn? why}) {
    final type = field.type;
    final accepted = anyOf ?? [token!];
    if (type.isList || !accepted.contains(type.token)) fail('must be ${accepted.join(' or ')}, not ${type.token}');
    if (nullable == true && !type.nullable) {
      fail(why == null
          ? 'a missing value makes this null, so ${type.token} must be nullable'
          : '${why.directiveName} is null when no value is left, so ${type.token} must be nullable');
    }
    if (nullable == false && type.nullable) fail('this is never null, so ${type.token} must not be nullable');
  }

  bool _isScalar(String token) => scalars.containsKey(token) || enums.containsKey(token);

  _Source _sourceOf(GLTypeDefinition entity, String path, Never Function(String) fail) {
    var current = entity;
    var prefix = '';
    var nullable = false;
    final segments = path.split('.');
    for (var i = 0; i < segments.length; i++) {
      final field = current.getFieldByName(segments[i]);
      if (field == null) fail("'$path' does not resolve on ${entity.token}: ${current.token} has no field ${segments[i]}");
      if (isResolved(field)) fail("'$path' goes through a resolved field");
      if (field.type.isList) fail("'$path' is, or goes through, a list");
      nullable = nullable || field.type.nullable;
      final embedded = types[field.type.firstType.token];
      if (i < segments.length - 1) {
        if (embedded == null || isEntity(embedded)) fail("'$path' goes through ${segments[i]}, which is not an embedded object");
        prefix += nestedStoredPrefixOf(field);
        current = embedded;
        continue;
      }
      if (embedded != null) fail("'$path' is a whole object: group by one of its fields");
      final token = field.type.token;
      final form = _dateFormOf(token);
      return _Source(field, '$prefix${storedNameOf(field)}', nullable, _kindOf(token, form), form);
    }
    throw StateError('unreachable');
  }

  _Kind _kindOf(String token, GLDateForm? form) {
    if (form != null) return _Kind.time;
    if (enums.containsKey(token)) return _Kind.enumeration;
    switch (valueKindOf(token)) {
      case GLValueKind.text:
        return _Kind.text;
      case GLValueKind.boolean:
        return _Kind.boolean;
      case GLValueKind.int32:
      case GLValueKind.int64:
        return _Kind.integer;
      case GLValueKind.real:
        return _Kind.float;
      case GLValueKind.decimal:
        return _Kind.decimal;
      default:
        return _Kind.other;
    }
  }

  GLDateForm? _dateFormOf(String token) {
    final db = scalarCodecs[token]?.db;
    if (db != null) {
      if (db.store == 'date' || db.store == 'dateTime') return GLDateForm.date;
      if (db.store == 'long' && db.epoch != null) return db.epoch == 'millis' ? GLDateForm.epochMillis : GLDateForm.epochSeconds;
      return null;
    }
    if (token == 'DateTime') return GLDateForm.date;
    return token == 'Date' ? GLDateForm.isoDate : null;
  }

  String _notATime(String path, _Source source) => "'$path' is not a known time: a ${source.token} that holds one declares its "
      'unit with "epoch" in the "db" entry of its typeMappings, or is a Date or DateTime';
}
