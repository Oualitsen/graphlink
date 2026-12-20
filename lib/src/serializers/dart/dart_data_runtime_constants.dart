/// `client/graph_link_data.dart`: the runtime of the Dart database client. `GLQuery` writes MongoDB filters.
const dartDataRuntime = r'''
import 'graph_link_store.dart';

export 'graph_link_store.dart' show GLDbErrorKind, GLDbException;

/// Runs a command and returns its result. Values that JSON lacks are GraphLink value tags, such as {"$glOid": "..."}.
/// A command written in the schema arrives as {"native": <command>} in MongoDB's own words; an adapter you write must
/// handle it too. find and aggregate return {"documents": [...]}, distinct {"values": [...]}, count {"n": ...}, update
/// {"matched", "modified", "upsertedId"}, delete {"deleted"} and findAndModify {"document"}.
abstract class GLDbAdapter {
  Future<Map<String, dynamic>> execute(Map<String, dynamic> command);
}

const _slot = r'$gl';
const _literal = r'$glLiteral';

/// Fills the slots of a command template. A slot bound to null removes its key, and a parent left empty with it.
class GLDbBinder {
  static Map<String, dynamic> bind(Map<String, dynamic> template, Map<String, dynamic> variables) {
    final command = <String, dynamic>{};
    template.forEach((key, value) {
      final resolved = _resolve(value, variables);
      if (!identical(resolved, _absent)) command[key] = resolved;
    });
    return command;
  }

  /// A part of a write: in its one statement under statements, or in the command itself when statements is null.
  static Object? part(Map<String, dynamic> command, String? statements, String key) {
    final holder = statements == null ? command : (command[statements] as List?)?.first as Map<String, dynamic>?;
    return holder?[key];
  }

  static void requireFilter(Object? filter, String operation) {
    if (filter == null || GLQuery.matchesAll(filter as Map<String, dynamic>)) {
      throw GLDbException('$operation: the filter is empty or matches every document');
    }
  }

  /// Empty: no update at all, no stage, or only operators without a field.
  static void requireUpdate(Object? update, String operation) {
    final empty = update == null ||
        (update is List && update.isEmpty) ||
        (update is Map && update.values.every((value) => value is Map && value.isEmpty));
    if (empty) throw GLDbException('$operation: the update changes nothing');
  }

  /// The options of a read, refused when a limit or a skip is negative or the time zone is empty. A sort, or a page
  /// without one, ends with [tieBreakers]: equal sort keys have no order of their own, so pages would overlap.
  static Map<String, dynamic>? options(Map<String, dynamic>? store, List<dynamic> tieBreakers) {
    if (store == null) return null;
    for (final name in ['limit', 'skip']) {
      final value = store[name];
      if (value != null && (value as num) < 0) throw GLDbException('options.$name cannot be negative');
    }
    final zone = store['timezone'];
    if (zone != null && (zone as String).isEmpty) throw const GLDbException('options.timezone cannot be empty');
    final sort = store['sort'] as List<dynamic>?;
    if ((sort == null || sort.isEmpty) && store['limit'] == null && store['skip'] == null) return store;
    final ordered = [...?sort];
    final used = {for (final pair in ordered) (pair as List<dynamic>)[0]};
    for (final tie in tieBreakers) {
      if (!used.contains((tie as List<dynamic>)[0])) ordered.add(tie);
    }
    return {...store, 'sort': ordered};
  }

  static bool noRows(Map<String, dynamic>? store) => store?['limit'] == 0;

  /// An upsert may insert: the document it inserts must hold [required], or no read can decode it. A path is held when
  /// the update writes it or a path under it, or the filter says it equals a value.
  static void requireInsertable(Map<String, dynamic>? filter, Map<String, dynamic> update, List<dynamic> required, String operation) {
    const removing = {r'$unset', r'$pull', r'$pullAll', r'$pop'};
    final written = <String>{
      for (final entry in update.entries)
        if (!removing.contains(entry.key) && entry.value is Map) ...(entry.value as Map).keys.cast<String>(),
      ..._equalities(filter),
    };
    bool holds(String path) => written.any((key) => key == path || key.startsWith('$path.'));
    final missing = [for (final path in required.cast<String>()) if (!holds(path)) path];
    if (missing.isNotEmpty) throw GLDbException('$operation: an inserted document would miss ${missing.join(', ')}');
  }

  static Iterable<String> _equalities(Map<String, dynamic>? filter) sync* {
    if (filter == null) return;
    for (final entry in filter.entries) {
      if (entry.key == r'$and') {
        for (final part in entry.value as List<dynamic>) {
          yield* _equalities(part as Map<String, dynamic>);
        }
      } else if (!entry.key.startsWith(r'$')) {
        final value = entry.value;
        final tag = value is Map && value.length == 1 && const {r'$glOid', r'$glDate', r'$glDecimal', r'$glLong', r'$glInt', r'$glDouble'}.contains(value.keys.first);
        final operators = value is Map && !tag && value.isNotEmpty && value.keys.every((key) => (key as String).startsWith(r'$'));
        if (!operators || value.containsKey(r'$eq') && value[r'$eq'] != null) yield entry.key;
      }
    }
  }

  /// The `[field, direction]` pairs of the options of an operation, as the document a sort stage takes.
  static Map<String, dynamic>? sortDocument(Object? pairs) {
    if (pairs == null) return null;
    final sort = <String, dynamic>{};
    for (final pair in pairs as List<dynamic>) {
      sort[(pair as List<dynamic>)[0] as String] = pair[1];
    }
    return sort.isEmpty ? null : sort;
  }

  static Map<String, dynamic>? document(Map<String, dynamic> result) => result['document'] as Map<String, dynamic>?;

  static List<Map<String, dynamic>> documents(Map<String, dynamic> result) =>
      (result['documents'] as List<dynamic>).cast<Map<String, dynamic>>();

  static const Object _absent = Object();

  static Object? _resolve(Object? value, Map<String, dynamic> variables) {
    if (value is Map<String, dynamic>) {
      if (value.containsKey(_slot)) {
        final found = _lookup(variables, value[_slot] as String);
        if (found == null) return _absent;
        return value.containsKey(_literal) ? {r'$literal': found} : found;
      }
      final bound = bind(value, variables);
      return bound.isEmpty && value.isNotEmpty ? _absent : bound;
    }
    if (value is List) {
      final bound = [for (final item in value) _resolve(item, variables)].where((item) => !identical(item, _absent)).toList();
      return bound.isEmpty && value.isNotEmpty ? _absent : bound;
    }
    return value;
  }

  static Object? _lookup(Map<String, dynamic> variables, String path) {
    Object? value = variables;
    for (final part in path.split('.')) {
      if (value == null) return null;
      value = (value as Map<String, dynamic>)[part];
    }
    return value;
  }
}

/// Collects the conditions of a filter.
class GLQuery {
  final _conditions = <String, dynamic>{};
  final _all = <Map<String, dynamic>>[];
  final _nor = <Map<String, dynamic>>[];

  static List<Object?> list<T>(List<T> values, Object? Function(T value) encode) => [
        for (final value in values)
          if (value == null) throw const GLDbException('A filter list cannot hold null') else encode(value),
      ];

  /// An equality, operators on the same field, or both, which are AND-ed.
  void field(String key, Object? equal, Map<String, dynamic>? operators, {bool equalsNull = false}) {
    final hasEqual = equal != null || equalsNull;
    if (operators == null) {
      if (hasEqual) _put(key, equal);
      return;
    }
    if (!hasEqual) {
      _put(key, operators);
      return;
    }
    if (operators.containsKey(r'$eq')) {
      _put(key, operators);
      _all.add({key: equal});
      return;
    }
    _put(key, {r'$eq': equal, ...operators});
  }

  void elementMatch(String key, String operator, Map<String, dynamic> filter) {
    if (filter.isNotEmpty) _put(key, {operator: filter});
  }

  void and(List<Map<String, dynamic>> filters) {
    for (final filter in filters) {
      if (filter.isNotEmpty) _all.add(filter);
    }
  }

  /// No alternative matches nothing; an alternative without conditions matches everything, so nothing is added.
  void or(List<Map<String, dynamic>> filters) {
    if (filters.any((filter) => filter.isEmpty)) return;
    _all.add(filters.isEmpty
        ? {
            '_id': {r'$in': <Object?>[]}
          }
        : {r'$or': filters});
  }

  void not(Map<String, dynamic> filter) => _nor.add(filter);

  /// True when the conditions alone show that every document matches: none at all, or such as {"$nin": []}.
  static bool matchesAll(Map<String, dynamic> filter) => filter.entries.every((e) => _alwaysTrue(e.key, e.value));

  void _put(String key, Object? value) {
    if (_conditions.containsKey(key)) {
      _all.add({key: value});
    } else {
      _conditions[key] = value;
    }
  }

  Map<String, dynamic> toMap() {
    final query = <String, dynamic>{..._conditions};
    final rest = <Map<String, dynamic>>[];
    for (final condition in _all) {
      if (condition.length == 1 && condition.containsKey(r'$or') && !query.containsKey(r'$or')) {
        query[r'$or'] = condition[r'$or'];
      } else {
        rest.add(condition);
      }
    }
    if (rest.isNotEmpty) query[r'$and'] = rest;
    if (_nor.isNotEmpty) query[r'$nor'] = [..._nor];
    return query;
  }

  static bool _matchesNone(Map<String, dynamic> filter) => filter.entries.any((e) => _alwaysFalse(e.key, e.value));

  static List<Map<String, dynamic>> _filters(Object? value) => (value as List).cast<Map<String, dynamic>>();

  static bool _alwaysTrue(String key, Object? value) {
    switch (key) {
      case r'$and':
        return _filters(value).every(matchesAll);
      case r'$or':
        return _filters(value).any(matchesAll);
      case r'$nor':
        return _filters(value).every(_matchesNone);
      default:
        return value is Map &&
            value.isNotEmpty &&
            value.entries.every((e) => e.key == r'$nin' && _isEmptyList(e.value));
    }
  }

  static bool _alwaysFalse(String key, Object? value) {
    switch (key) {
      case r'$and':
        return _filters(value).any(_matchesNone);
      case r'$or':
        return _filters(value).every(_matchesNone);
      case r'$nor':
        return _filters(value).any(matchesAll);
      default:
        return value is Map && (_isEmptyList(value[r'$in']) || _isEmptyList(value[r'$all']));
    }
  }

  static bool _isEmptyList(Object? value) => value is List && value.isEmpty;
}

/// Collects the changes of a patch. One patch changes a field once.
class GLUpdate {
  final _operators = <String, Map<String, dynamic>>{};
  final _paths = <String>{};
  final _filters = <Map<String, dynamic>>[];
  final _lists = <String>[];
  String? _edited;
  var _elements = 0;
  var _changes = 0;

  void add(String operator, String path, Object? value) {
    if (_elements > 0 && operator == r'$setOnInsert') throw GLDbException("setOnInsert cannot change an element of '$path'");
    _claim(path);
    _changes++;
    (_operators[operator] ??= <String, dynamic>{})[path] = value;
  }

  void _claim(String path) {
    if (!_paths.add(path)) throw GLDbException("The patch changes '$path' twice");
  }

  /// Changes the elements of the list at [path] that match [filter].
  void edit(String path, Map<String, dynamic> filter, void Function(String prefix) patch) {
    if (GLQuery.matchesAll(filter)) {
      throw GLDbException("The element filter of '$path' is empty or matches every element: use updateAll");
    }
    _claim(path);
    _edited ??= path;
    final identifier = 'e${_filters.length}';
    _filters.add(_prefixed(filter, '$identifier.'));
    _element(path, '$path.\$[$identifier].', patch);
  }

  /// Changes every element of the list at [path].
  void editAll(String path, void Function(String prefix) patch) {
    _claim(path);
    _edited ??= path;
    final identifier = 'e${_filters.length}';
    _filters.add({identifier: {r'$type': 'object'}});
    _element(path, '$path.\$[$identifier].', patch);
  }

  /// An upsert may insert, and an insert has no element to change.
  void refuseInsert(String operation) {
    if (_edited != null) throw GLDbException("$operation: an element edit cannot be inserted; use an update for '$_edited'");
  }

  /// The list at [path] is optional: a document or an element without it has nothing to change, and is not matched.
  void requireList(String path) {
    final at = path.lastIndexOf(r'.$[');
    if (at < 0) {
      _lists.add(path);
      return;
    }
    final end = path.indexOf(']', at);
    final identifier = path.substring(at + 3, end);
    final index = int.parse(identifier.substring(1));
    _filters[index] = {
      r'$and': [
        _filters[index],
        {'$identifier.${path.substring(end + 2)}': {r'$type': 'array'}}
      ]
    };
  }

  /// The filter of the document, with the lists it must hold.
  Map<String, dynamic>? guard(Map<String, dynamic>? filter) {
    final parts = <Map<String, dynamic>>[
      if (filter != null && filter.isNotEmpty) filter,
      for (final list in _lists) {list: {r'$type': 'array'}}
    ];
    if (parts.isEmpty) return filter;
    return parts.length == 1 ? parts.single : {r'$and': parts};
  }

  void _element(String path, String prefix, void Function(String prefix) patch) {
    final before = _changes;
    _elements++;
    patch(prefix);
    _elements--;
    if (_changes == before) throw GLDbException("The element patch of '$path' changes nothing");
  }

  /// The keys of a filter name fields of the element; the logical operators hold more filters.
  static Map<String, dynamic> _prefixed(Map<String, dynamic> filter, String prefix) => {
        for (final entry in filter.entries)
          if (entry.key.startsWith(r'$'))
            entry.key: [for (final child in entry.value as List) _prefixed(child as Map<String, dynamic>, prefix)]
          else
            '$prefix${entry.key}': entry.value
      };

  /// One filter per edit, in the order of their identifiers; null when there is none.
  List<Map<String, dynamic>>? arrayFilters() => _filters.isEmpty ? null : _filters;

  /// Writes the columns of an object: the ones the document holds are set, the others are removed.
  void replace(String set, String unset, String prefix, Map<String, dynamic> document, List<String> columns) {
    for (final column in columns) {
      if (document.containsKey(column)) {
        add(set, prefix + column, document[column]);
      } else {
        add(unset, prefix + column, '');
      }
    }
  }

  void addEach(String operator, String path, List<Object?> values) => add(operator, path, {r'$each': values});

  Map<String, dynamic> toMap() {
    if (_operators.isEmpty) throw const GLDbException('The patch changes nothing');
    return {..._operators};
  }
}
''';

/// `client/graph_link_resolving.dart`: written only when the client calls resolvers.
const dartResolverRuntime = r'''
/// The selected paths, each with its stored path: null for what is not stored with the target.
class GLSelection {
  final Map<String, String?> _selected;

  const GLSelection(this._selected);

  List<String> paths() => _selected.keys.toList();

  List<String> storePaths() => _selected.values.whereType<String>().toList();

  String? storeName(String path) => _selected[path];

  bool contains(String path) => _selected.containsKey(path);
}

/// A resolved field could not be filled.
class GLResolveException implements Exception {
  final String message;

  const GLResolveException(this.message);

  @override
  String toString() => 'GLResolveException: $message';
}

/// The resolved fields being filled above a read, with their keys.
class GLResolutionPath {
  static const none = GLResolutionPath._(<MapEntry<String, Set<Object?>>>[]);

  final List<MapEntry<String, Set<Object?>>> _steps;

  const GLResolutionPath._(this._steps);

  GLResolutionPath extend(String field, Iterable<Object?> keys) =>
      GLResolutionPath._([..._steps, MapEntry(field, keys.toSet())]);

  /// Fails when one of [keys] is already being resolved above: a resolver read it through the client.
  void check(String field, Iterable<Object?> keys) {
    for (final step in _steps) {
      if (step.key != field) continue;
      for (final key in keys) {
        if (step.value.contains(key)) {
          throw GLResolveException('$field resolves back into itself for key $key: ${_describe(key)}. Read with context.rows.');
        }
      }
    }
  }

  String _describe(Object? key) => _steps
      .map((step) => '${step.key}[${step.value.contains(key) || step.value.isEmpty ? key : step.value.first}]')
      .join(' → ');
}

/// Fills resolved fields into stored documents: one call per field and level, with every distinct key. Keys are compared
/// with `==`.
class GLResolving {
  static List<Map<String, dynamic>> copies(List<Map<String, dynamic>> documents) =>
      [for (final document in documents) {...document}];

  /// Returns the resolution path below the field.
  static Future<GLResolutionPath> resolve<K>(
    List<Map<String, dynamic>> documents,
    String field,
    String name,
    GLResolutionPath inherited,
    GLResolutionPath above,
    K? Function(Map<String, dynamic> document) key,
    Future<Map<K?, Object?>> Function(List<K> keys, GLResolutionPath below) resolver,
    Object? Function(K? key) missing,
  ) async {
    final keys = [for (final document in documents) key(document)];
    final distinct = <K>{for (final value in keys) if (value != null) value};
    inherited.check(name, distinct);
    final below = above.extend(name, distinct);
    final found = distinct.isEmpty ? <K?, Object?>{} : await resolver(distinct.toList(), below);
    for (var i = 0; i < documents.length; i++) {
      final value = keys[i];
      final resolved = value == null ? null : found[value];
      documents[i][field] = resolved ?? missing(value);
    }
    return below;
  }

  /// The documents a resolved field holds, in whatever lists.
  static List<Map<String, dynamic>> documents(List<Map<String, dynamic>> parents, String field) {
    final found = <Map<String, dynamic>>[];
    void add(Object? value) {
      if (value is List) {
        value.forEach(add);
      } else if (value is Map<String, dynamic>) {
        found.add(value);
      }
    }

    for (final parent in parents) {
      add(parent[field]);
    }
    return found;
  }

  static Map<K, Object?> stored<K, V>(Map<K, V?> found, Object? Function(V value) store) => {
        for (final entry in found.entries) entry.key: entry.value == null ? null : store(entry.value as V),
      };

  static Map<K, Object?> groupMany<K>(List<Map<String, dynamic>> rows, K Function(Map<String, dynamic> row) key) {
    final found = <K, List<Map<String, dynamic>>>{};
    for (final row in rows) {
      found.putIfAbsent(key(row), () => []).add(row);
    }
    return found;
  }

  static Map<K, Object?> groupOne<K>(
      List<Map<String, dynamic>> rows, String field, K Function(Map<String, dynamic> row) key) {
    final found = <K, Object?>{};
    for (final row in rows) {
      final value = key(row);
      if (found.containsKey(value)) throw GLResolveException('$field has more than one value for $value');
      found[value] = row;
    }
    return found;
  }

  /// One call per key.
  static Future<Map<K, V?>> each<K, V>(List<K> keys, Future<V?> Function(K key) resolver) async =>
      {for (final key in keys) key: await resolver(key)};

  static Object? Function(K? key) required<K>(String field) =>
      (key) => throw GLResolveException(key == null ? '$field has a null key' : '$field has no value for $key');
}
''';

/// Appended to the resolving file when there are hand-written resolvers.
const dartResolverContext = r'''
/// What a resolver gets besides the keys. Read with [rows], which resolves nothing. [client] is for a value computed from
/// resolved fields. [selection] says what the operation selects under the field.
class GLDbContext {
  final GraphLinkDataClient client;
  final GraphLinkDataRows rows;
  final GLSelection selection;

  const GLDbContext(this.client, this.rows, this.selection);
}
''';

/// `adapters/gl_mongo_adapter.dart`: the adapter on `mongo_dart`, the community driver; MongoDB has no official one for
/// Dart.
const dartMongoAdapter = r'''
import 'package:decimal/decimal.dart';
import 'package:fixnum/fixnum.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Runs the commands with `mongo_dart`.
class GLMongoAdapter implements GLDbAdapter {
  final Db database;

  GLMongoAdapter(this.database);

  @override
  Future<Map<String, dynamic>> execute(Map<String, dynamic> command) async {
    try {
      return await _execute(command);
    } on GLDbException {
      rethrow;
    } on FormatException catch (e) {
      throw GLDbException(e.message, cause: e);
    } on ArgumentError catch (e) {
      throw GLDbException('$e', cause: e);
    } on TypeError catch (e) {
      throw GLDbException('$e', cause: e);
    } catch (e) {
      throw GLDbException('$e', kind: GLDbErrorKind.database, cause: e);
    }
  }

  Future<Map<String, dynamic>> _execute(Map<String, dynamic> command) async {
    if (command.containsKey('native')) return _native(command['native'] as Map<String, dynamic>);
    if (command.containsKey('find')) {
      final found = _collection(command, 'find').modernFind(
          filter: _filter(command),
          sort: _sort(command),
          projection: _projection(command),
          limit: _int(command['limit']),
          skip: _skip(command));
      return {'documents': _rows(await found.toList())};
    }
    if (command.containsKey('count')) {
      return {'n': _checkCommand(await _collection(command, 'count').modernCount(filter: _filter(command)), 'count').count};
    }
    if (command.containsKey('insertOne')) {
      final document = _withId(_toBson(command['document']) as Map<String, dynamic>);
      _check(await _collection(command, 'insertOne').insertOne(document));
      return {'insertedId': _fromBson(document['_id'])};
    }
    if (command.containsKey('insertMany')) {
      final documents = [
        for (final document in command['documents'] as List<dynamic>) _withId(_toBson(document) as Map<String, dynamic>)
      ];
      final written = await _collection(command, 'insertMany').insertMany(documents);
      if (written.hasWriteErrors) {
        throw GLDbException('insertMany failed after ${written.nInserted} of ${documents.length} documents: ${written.writeErrors}',
            kind: written.writeErrors.any((error) => error.code == 11000) ? GLDbErrorKind.duplicateKey : GLDbErrorKind.database,
            written: [for (final document in documents.take(written.nInserted)) _plainId(document['_id'])]);
      }
      return {
        'insertedIds': [for (final document in documents) _fromBson(document['_id'])]
      };
    }
    if (command.containsKey('updateMany')) {
      return _updated(await _collection(command, 'updateMany')
          .updateMany(_filter(command), _update(command),
              upsert: command['upsert'] == true, arrayFilters: _toBson(command['arrayFilters']) as List<dynamic>?));
    }
    if (command.containsKey('deleteMany')) {
      return {'deleted': _check(await _collection(command, 'deleteMany').deleteMany(_filter(command))).nRemoved};
    }
    if (command.containsKey('findOneAndUpdate')) {
      final found = await _collection(command, 'findOneAndUpdate').modernFindAndModify(
          query: _filter(command),
          update: _update(command),
          sort: _sort(command),
          fields: _projection(command),
          arrayFilters: _toBson(command['arrayFilters']) as List<dynamic>?,
          returnNew: true);
      return _found(found, 'findOneAndUpdate');
    }
    if (command.containsKey('findOneAndDelete')) {
      final found = await _collection(command, 'findOneAndDelete').modernFindAndModify(
          query: _filter(command), sort: _sort(command), fields: _projection(command), remove: true);
      return _found(found, 'findOneAndDelete');
    }
    throw GLDbException('Unknown command: ${command.keys}');
  }

  Future<Map<String, dynamic>> _native(Map<String, dynamic> command) async {
    if (command.containsKey('findAndModify')) return _findAndModify(command);
    if (command.containsKey('update')) return _nativeUpdate(command);
    if (command.containsKey('delete')) {
      final statement = (command['deletes'] as List<dynamic>).first as Map<String, dynamic>;
      final collection = _collection(command, 'delete');
      final filter = _optional(statement['q']);
      final deleted = _int(statement['limit']) == 1 ? await collection.deleteOne(filter) : await collection.deleteMany(filter);
      return {'deleted': _check(deleted).nRemoved};
    }
    if (command.containsKey('find')) {
      final found = _collection(command, 'find').modernFind(
          filter: _filter(command),
          sort: command['sort'] == null ? null : (_toBson(command['sort']) as Map<String, dynamic>).cast<String, Object>(),
          projection: _projection(command),
          limit: _int(command['limit']),
          skip: _skip(command));
      return {'documents': _rows(await found.toList())};
    }
    if (command.containsKey('aggregate')) {
      final pipeline = [
        for (final stage in command['pipeline'] as List<dynamic>) (_toBson(stage) as Map<String, dynamic>).cast<String, Object>()
      ];
      final aggregated = _collection(command, 'aggregate')
          .modernAggregate(pipeline, aggregateOptions: AggregateOptions(allowDiskUse: command['allowDiskUse'] == true));
      return {'documents': _rows(await aggregated.toList())};
    }
    if (command.containsKey('distinct')) {
      final values = _checkCommand(
          await _collection(command, 'distinct').modernDistinct(command['key'] as String, query: _query(command)), 'distinct');
      return {
        'values': [for (final value in values.values) _fromBson(value)]
      };
    }
    if (command.containsKey('count')) {
      final counted = _checkCommand(
          await _collection(command, 'count').modernCount(filter: _query(command), limit: _int(command['limit']), skip: _int(command['skip'])),
          'count');
      return {'n': counted.count};
    }
    throw GLDbException('Unknown native command: ${command.keys}');
  }

  Future<Map<String, dynamic>> _nativeUpdate(Map<String, dynamic> command) async {
    final statement = (command['updates'] as List<dynamic>).first as Map<String, dynamic>;
    final collection = _collection(command, 'update');
    final filter = _optional(statement['q']);
    final changes = _toBson(statement['u']);
    final upsert = statement['upsert'] == true;
    final arrayFilters = _toBson(statement['arrayFilters']) as List<dynamic>?;
    return _updated(statement['multi'] == true
        ? await collection.updateMany(filter, changes, upsert: upsert, arrayFilters: arrayFilters)
        : await collection.updateOne(filter, changes, upsert: upsert, arrayFilters: arrayFilters));
  }

  Future<Map<String, dynamic>> _findAndModify(Map<String, dynamic> command) async {
    final remove = command['remove'] == true;
    final found = await _collection(command, 'findAndModify').modernFindAndModify(
        query: _query(command),
        sort: _toBson(command['sort']),
        fields: _toBson(command['fields']),
        remove: remove,
        update: remove ? null : _toBson(command['update']),
        returnNew: command['new'] == true,
        upsert: command['upsert'] == true,
        arrayFilters: _toBson(command['arrayFilters']) as List<dynamic>?);
    return _found(found, 'findAndModify');
  }

  Map<String, dynamic> _found(FindAndModifyResult found, String operation) {
    final response = found.serverResponse;
    if (response['ok'] != 1.0) {
      throw GLDbException('$operation failed: ${response['errmsg']}',
          kind: response['code'] == 11000 ? GLDbErrorKind.duplicateKey : GLDbErrorKind.database, cause: response);
    }
    return {'document': found.value == null ? null : _row(found.value!)};
  }

  DbCollection _collection(Map<String, dynamic> command, String name) => database.collection(command[name] as String);
}

// mongo_dart does not export BasicResult, the mixin CountResult and DistinctResult share.
T _checkCommand<T>(T result, String name) {
  final basic = result as dynamic;
  if (basic.success != true) {
    throw GLDbException('$name failed: ${basic.errmsg}',
        kind: basic.code == 11000 ? GLDbErrorKind.duplicateKey : GLDbErrorKind.database);
  }
  return result;
}

T _check<T extends WriteResult>(T result) {
  if (result.hasWriteErrors) {
    throw GLDbException('Write failed: ${result.writeError?.errmsg}',
        kind: result.writeError?.code == 11000 ? GLDbErrorKind.duplicateKey : GLDbErrorKind.database,
        cause: result.writeError);
  }
  return result;
}

Map<String, dynamic> _updated(WriteResult written) {
  final updated = _check(written);
  // mongo_dart reads `matched` from the server's `n`, which counts an upserted document too.
  final result = <String, dynamic>{'matched': updated.nMatched - updated.nUpserted, 'modified': updated.nModified};
  final upserted = updated.serverResponses.isEmpty ? null : updated.serverResponses.first['upserted'];
  if (upserted is List && upserted.isNotEmpty) result['upsertedId'] = _fromBson((upserted.first as Map)['_id']);
  return result;
}

Map<String, dynamic> _optional(Object? value) =>
    value == null ? <String, dynamic>{} : _toBson(value) as Map<String, dynamic>;

Map<String, dynamic> _withId(Map<String, dynamic> document) {
  document.putIfAbsent('_id', ObjectId.new);
  return document;
}

int? _int(Object? value) => value == null ? null : (value as num).toInt();

/// `mongo_dart` refuses a skip of 0.
int? _skip(Map<String, dynamic> command) {
  final skip = _int(command['skip']);
  return skip == 0 ? null : skip;
}

Object? _plainId(Object? id) => id is ObjectId ? id.oid : id;

Map<String, dynamic> _filter(Map<String, dynamic> command) =>
    command['filter'] == null ? <String, dynamic>{} : _toBson(command['filter']) as Map<String, dynamic>;

Map<String, dynamic> _query(Map<String, dynamic> command) =>
    command['query'] == null ? <String, dynamic>{} : _toBson(command['query']) as Map<String, dynamic>;

Map<String, dynamic> _update(Map<String, dynamic> command) => _toBson(command['update']) as Map<String, dynamic>;

Map<String, Object>? _projection(Map<String, dynamic> command) =>
    command['projection'] == null ? null : (_toBson(command['projection']) as Map<String, dynamic>).cast<String, Object>();

Map<String, Object>? _sort(Map<String, dynamic> command) {
  final pairs = command['sort'] as List<dynamic>?;
  if (pairs == null) return null;
  return {for (final pair in pairs) (pair as List<dynamic>)[0] as String: pair[1] as Object};
}

Object? _toBson(Object? value) {
  if (value is List) return [for (final item in value) _toBson(item)];
  if (value is! Map) return value;
  if (value.length == 1) {
    final tag = value.keys.first;
    final content = value.values.first;
    if (tag == r'$glOid') return ObjectId.fromHexString(content as String);
    if (tag == r'$glDate') return DateTime.parse(content as String).toUtc();
    if (tag == r'$glDecimal') return Decimal.parse(content as String);
    if (tag == r'$glLong') return Int64.parseInt(content as String);
    if (tag == r'$glInt') return int.parse(content as String);
    if (tag == r'$glDouble') return double.parse(content as String);
  }
  return <String, dynamic>{for (final entry in value.entries) entry.key as String: _toBson(entry.value)};
}

Object? _fromBson(Object? value) {
  if (value is ObjectId) return {r'$glOid': value.oid};
  if (value is DateTime) return {r'$glDate': value.toUtc().toIso8601String().replaceFirst('.000Z', 'Z')};
  if (value is Decimal) return {r'$glDecimal': value.toString()};
  if (value is Int64) return value.toInt();
  if (value is List) return [for (final item in value) _fromBson(item)];
  if (value is Map) return <String, dynamic>{for (final entry in value.entries) entry.key as String: _fromBson(entry.value)};
  return value;
}

Map<String, dynamic> _row(Map<String, dynamic> document) => _fromBson(document) as Map<String, dynamic>;

List<Map<String, dynamic>> _rows(List<Map<String, dynamic>> documents) => [for (final document in documents) _row(document)];
''';
