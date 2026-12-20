import 'package:graphlink/src/model/gl_store_dialect.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_aggregate_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_data_projection_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_filter_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_operation_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_patch_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_sort_extension.dart';

class GLMongoDialect extends GLStoreDialect {
  const GLMongoDialect();

  @override
  Map<String, Object> command(GLDataProjection projection) {
    final operation = projection.operation;
    if (operation.native != null) return Map<String, Object>.from(operation.native!.template);
    final collection = projection.collection;
    final filter = {if (projection.passes(operation.filter)) 'filter': glSlot(glFilterSlot)};
    final update = {
      if (operation.patch != null) 'update': glSlot(glPatchSlot),
      if (operation.editsElements) 'arrayFilters': glSlot(glArrayFiltersSlot),
    };
    final fields = {if (projection.storedPaths != null) 'projection': _fields(projection.storedPaths!)};
    final sort = {'sort': glSlot(glSortSlot)};
    switch (operation.kind) {
      case GLOperationKind.findMany:
        return {
          'find': collection,
          ...filter,
          ...fields,
          ...sort,
          'limit': glSlot(glLimitSlot),
          'skip': glSlot(glSkipSlot),
        };
      case GLOperationKind.findOne:
        return {'find': collection, ...filter, ...fields, ...sort, 'limit': glSlot(glMatchLimitSlot)};
      case GLOperationKind.count:
        return {'count': collection, ...filter};
      case GLOperationKind.exists:
        return {
          'find': collection,
          ...filter,
          'projection': {mongoIdName: 1},
          'limit': 1,
        };
      case GLOperationKind.insertOne:
        return {'insertOne': collection, 'document': glSlot(glDocumentSlot)};
      case GLOperationKind.insertMany:
        return {'insertMany': collection, 'documents': glSlot(glDocumentsSlot)};
      case GLOperationKind.updateMany:
        return {'updateMany': collection, ...filter, ...update};
      case GLOperationKind.upsert:
        return {'updateMany': collection, ...filter, ...update, 'upsert': true};
      case GLOperationKind.deleteMany:
        return {'deleteMany': collection, ...filter};
      case GLOperationKind.updateOne:
        return {'findOneAndUpdate': collection, ...filter, ...update, ...fields, ...sort};
      case GLOperationKind.deleteOne:
        return {'findOneAndDelete': collection, ...filter, ...fields, ...sort};
      case GLOperationKind.aggregate:
        return _aggregate(projection);
      case GLOperationKind.native:
        throw StateError('a native operation has its own command');
    }
  }

  Map<String, Object> _aggregate(GLDataProjection projection) {
    final operation = projection.operation;
    final aggregate = operation.aggregate!;
    final keys = aggregate.keys;
    final accumulators = aggregate.accumulators;
    final group = <String, Object>{
      // Without a key, one group for every document; a constant, since a null would be left out of the command.
      mongoIdName: keys.isEmpty ? 0 : {for (var i = 0; i < keys.length; i++) 'k$i': _key(keys[i])},
      for (var i = 0; i < accumulators.length; i++) 'a$i': _accumulator(accumulators[i]),
    };
    final project = <String, Object>{
      mongoIdName: 0,
      for (var i = 0; i < keys.length; i++) keys[i].resultField.name.token: '\$$mongoIdName.k$i',
      for (var i = 0; i < accumulators.length; i++) accumulators[i].resultField.name.token: _result(accumulators[i], 'a$i'),
    };
    return {
      'aggregate': projection.collection,
      'pipeline': [
        if (projection.passes(operation.filter)) {r'$match': glSlot(glFilterSlot)},
        {r'$group': group},
        {r'$project': project},
        if (projection.passes(operation.having)) {r'$match': glSlot(glHavingSlot)},
        if (aggregate.grouped) ...[
          {r'$sort': glSlot(glSortDocumentSlot)},
          {r'$skip': glSlot(glSkipSlot)},
          {r'$limit': glSlot(glLimitSlot)},
        ],
      ],
    };
  }

  Object _key(GLGroupKey key) {
    final path = '\$${key.storedPath}';
    if (key.kind == GLGroupKeyKind.plain) return path;
    final date = _date(key, path);
    if (key.kind == GLGroupKeyKind.part) return _part(key, date);
    final cut = {
      r'$dateTrunc': _zoned(key, {'date': date, 'unit': key.unit!.toLowerCase(), if (key.unit == 'WEEK') 'startOfWeek': 'monday'})
    };
    switch (key.dateForm!) {
      case GLDateForm.date:
        return cut;
      case GLDateForm.isoDate:
        return {r'$dateToString': {'date': cut, 'format': _isoFormat}};
      case GLDateForm.epochMillis:
        return {r'$toLong': cut};
      case GLDateForm.epochSeconds:
        return {r'$toLong': {r'$divide': [{r'$toLong': cut}, 1000]}};
    }
  }

  static const _isoFormat = '%Y-%m-%d';

  Object _date(GLGroupKey key, String path) {
    switch (key.dateForm!) {
      case GLDateForm.date:
        return path;
      case GLDateForm.isoDate:
        return {r'$dateFromString': {'dateString': path, 'format': _isoFormat}};
      case GLDateForm.epochMillis:
        return {r'$toDate': {r'$toLong': path}};
      case GLDateForm.epochSeconds:
        return {r'$toDate': {r'$multiply': [{r'$toLong': path}, 1000]}};
    }
  }

  Map<String, Object> _zoned(GLGroupKey key, Map<String, Object> operands) =>
      key.usesTimeZone ? {...operands, 'timezone': glSlot(glTimeZoneSlot)} : operands;

  static const _parts = {
    'YEAR': r'$year',
    'ISO_WEEK_YEAR': r'$isoWeekYear',
    'MONTH': r'$month',
    'ISO_WEEK': r'$isoWeek',
    'DAY_OF_MONTH': r'$dayOfMonth',
    'DAY_OF_WEEK': r'$isoDayOfWeek',
    'DAY_OF_YEAR': r'$dayOfYear',
    'HOUR': r'$hour',
  };

  /// MongoDB has no quarter part.
  Object _part(GLGroupKey key, Object date) {
    Map<String, Object> of(String operator) => {operator: _zoned(key, {'date': date})};
    if (key.unit != 'QUARTER') return of(_parts[key.unit]!);
    return {
      r'$toInt': {
        r'$ceil': {
          r'$divide': [of(r'$month'), 3]
        }
      }
    };
  }

  static const _missing = ['missing', 'null'];

  Object _accumulator(GLAccumulator accumulator) {
    final path = '\$${accumulator.storedPath}';
    switch (accumulator.fn) {
      case GLAggregateFn.count:
        if (accumulator.storedPath == null) return {r'$sum': 1};
        return {
          r'$sum': {
            r'$cond': [_isAbsent(path), 0, 1]
          }
        };
      case GLAggregateFn.countDistinct:
      case GLAggregateFn.collectDistinct:
        return {r'$addToSet': path};
      case GLAggregateFn.sum:
        return {r'$sum': path};
      case GLAggregateFn.avg:
        return {r'$avg': path};
      case GLAggregateFn.min:
        return {r'$min': path};
      case GLAggregateFn.max:
        return {r'$max': path};
      case GLAggregateFn.stdDevPop:
        return {r'$stdDevPop': path};
      case GLAggregateFn.stdDevSamp:
        return {r'$stdDevSamp': path};
      case GLAggregateFn.collect:
        return {r'$push': path};
    }
  }

  Map<String, Object> _isAbsent(String value) => {
        r'$in': [
          {r'$type': value},
          _missing
        ]
      };

  Object _result(GLAccumulator accumulator, String name) {
    final path = '\$$name';
    if (!accumulator.fn.collects && accumulator.fn != GLAggregateFn.countDistinct) return path;
    final present = {
      r'$filter': {
        'input': path,
        'as': 'value',
        'cond': {
          r'$not': [_isAbsent(r'$$value')]
        }
      }
    };
    return accumulator.fn == GLAggregateFn.countDistinct ? {r'$size': present} : present;
  }

  @override
  Map<String, Object> relationCommand(GLRelationQuery query) => {
        'find': query.collection,
        'filter': {
          query.matchedPath: {r'$in': glSlot(glKeysSlot)}
        },
        if (query.storedPaths != null) 'projection': _fields(query.storedPaths!),
      };

  @override
  String filterOperator(GLFilterOperator operator) {
    if (operator == GLFilterOperator.isNull) throw ArgumentError('isNull is written with isNullKey and isNullCondition');
    return operator == GLFilterOperator.regexOptions ? r'$options' : '\$${operator.memberName}';
  }

  @override
  String geoOperatorKey(GLGeoFilterOperator operator) {
    switch (operator) {
      case GLGeoFilterOperator.near:
        return r'$near';
      case GLGeoFilterOperator.nearSphere:
        return r'$nearSphere';
      case GLGeoFilterOperator.within:
      case GLGeoFilterOperator.withinBox:
      case GLGeoFilterOperator.withinPolygon:
      case GLGeoFilterOperator.withinCircle:
        return r'$geoWithin';
      case GLGeoFilterOperator.intersects:
        return r'$geoIntersects';
    }
  }

  @override
  String? geoWithinShape(GLGeoFilterOperator operator) {
    switch (operator) {
      case GLGeoFilterOperator.withinBox:
        return r'$box';
      case GLGeoFilterOperator.withinPolygon:
        return r'$polygon';
      case GLGeoFilterOperator.withinCircle:
        return r'$center';
      case GLGeoFilterOperator.within:
      case GLGeoFilterOperator.intersects:
        return r'$geometry';
      default:
        return null;
    }
  }

  @override
  String get isNullKey => r'$not';

  @override
  Map<String, Object?> isNullCondition(bool isNull) => isNull ? {r'$ne': null} : {r'$eq': null};

  /// MongoDB has no top level `$not`; `$nor` of one filter is its negation.
  @override
  String logicalOperator(GLFilterMemberKind kind) {
    switch (kind) {
      case GLFilterMemberKind.and:
        return r'$and';
      case GLFilterMemberKind.or:
        return r'$or';
      case GLFilterMemberKind.not:
        return r'$nor';
      default:
        throw ArgumentError('$kind is not a logical operator');
    }
  }

  @override
  String get elementMatch => r'$elemMatch';

  @override
  String get setOperator => r'$set';

  @override
  GLUpdateTerm updateTerm(GLPatchOperator operator) {
    if (operator.isElementEdit) throw ArgumentError('${operator.name} is not an update operator');
    switch (operator) {
      case GLPatchOperator.pushAll:
        return const GLUpdateTerm(r'$push', each: true);
      default:
        return GLUpdateTerm('\$${operator.memberName}');
    }
  }

  String get eachOperator => r'$each';

  String get typeOperator => r'$type';

  String get geometryOperator => r'$geometry';

  /// The key of an extra operand of a geo operator (`$maxDistance`).
  String geoOperandKey(String member) => '\$$member';

  /// A filter no document matches: what an `or` with no alternative stands for.
  Map<String, Object> get matchNothing => {
        mongoIdName: {r'$in': <Object>[]}
      };

  /// What `in` and `all` hold when given no value: the operator then matches nothing, and pruning keeps it.
  List<Object> get matchNothingOperand => const <Object>[];

  String get objectType => 'object';

  String get arrayType => 'array';

  @override
  Object popValue(GLPopPosition position) => position == GLPopPosition.first ? -1 : 1;

  @override
  Object sortDirection(GLSortOrder order) => order == GLSortOrder.ascending ? 1 : -1;

  /// MongoDB returns `_id` unless told not to.
  Map<String, Object> _fields(List<String> paths) =>
      {if (!paths.contains(mongoIdName)) mongoIdName: 0, for (final path in paths) path: 1};
}
