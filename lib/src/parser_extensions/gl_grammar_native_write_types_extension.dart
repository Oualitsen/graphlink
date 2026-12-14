import 'package:graphlink/src/model/gl_argument.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_store_dialect.dart';
import 'package:graphlink/src/model/gl_type.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_entity_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_storage_extension.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_store_extension.dart';

const _taggedValues = {r'$oid', r'$date', r'$numberDecimal', r'$numberLong', r'$numberInt', r'$numberDouble'};
const _strings = {'String', 'ID'};
const _slotTags = {
  GLValueKind.int32: GLStoreTag.whole,
  GLValueKind.int64: GLStoreTag.wide,
  GLValueKind.real: GLStoreTag.real,
};
final _positionalStep = RegExp(r'^(\d+|\$|\$\[[A-Za-z0-9]*\])$');

class _Reach {
  final String path;
  final GLTypeDefinition type;

  const _Reach(this.path, this.type);
}

class _Target {
  final GLTypeDefinition owner;
  final GLField field;
  final bool element;

  const _Target(this.owner, this.field, this.element);

  GLType get type => element ? field.type.inlineType : field.type;

  bool get required => !element && !field.type.nullable;

  String get label => '${owner.token}.${field.name.token}';
}

extension GLGrammarNativeWriteTypesExtension on GLParser {
  /// A native write must leave documents every read can decode: it may not remove or null a required stored field,
  /// nor store a value of another type than the field declares.
  ///
  /// Returns the store tag each argument slot is written with when it is not the tag of the argument's own type: an `Int`
  /// argument written to a `Long` field is stored as `wide`.
  Map<String, GLStoreTag> requireReadableNativeWrite(
      GLField field, GLTypeDefinition entity, Object? update, Never Function(String) fail) {
    final check = _NativeWriteTypes(this, field, entity, fail)..update(update);
    return check.slotTags;
  }

  /// The update with every number literal written as the tag of its field (`$numberInt`, `$numberLong`, `$numberDouble`),
  /// so that every language stores the same BSON type, whatever a driver picks for a bare number.
  Object? tagNumberLiterals(GLField field, GLTypeDefinition entity, Object? update) =>
      _NativeWriteTypes(this, field, entity, (message) => throw StateError(message)).tagged(update);

  /// The filter of an upsert with its bare equalities tagged like the update: an upsert copies them into the new document.
  Object? tagUpsertFilter(GLField field, GLTypeDefinition entity, Object? filter) =>
      _NativeWriteTypes(this, field, entity, (message) => throw StateError(message)).taggedFilter(filter);
}

class _NativeWriteTypes {
  final GLParser grammar;
  final GLField field;
  final GLTypeDefinition entity;
  final Never Function(String) fail;

  _NativeWriteTypes(this.grammar, this.field, this.entity, this.fail);

  final _written = <String>[];
  final slotTags = <String, GLStoreTag>{};
  final _slotTargets = <String, String>{};

  void update(Object? update) {
    if (update is Map && !_isSlot(update)) {
      for (final entry in update.entries) {
        _operator(entry.key as String, entry.value);
      }
    } else if (update is List) {
      for (final stage in update) {
        if (stage is Map && !_isSlot(stage)) {
          for (final entry in stage.entries) {
            _stage(entry.key as String, entry.value);
          }
        }
      }
    }
    _requireReachablePaths();
  }

  void _requireReachablePaths() {
    final siblings = <String, Set<String>>{};
    final checks = <String, _Reach>{};
    for (final path in _written) {
      final steps = path.split('.');
      var owner = entity;
      GLField? current;
      var element = false;
      for (var i = 0; i < steps.length; i++) {
        final step = steps[i];
        if (RegExp(r'^\d+$').hasMatch(step)) {
          fail("'$path' writes by index, which pads the list with null or makes an object of a missing list: "
              'use \$[e] with arrayFilters, or \$');
        }
        if (_positionalStep.hasMatch(step)) {
          if (current == null || !current.type.isList) break;
          element = true;
          continue;
        }
        if (current != null) {
          if (current.type.isList && !element) break;
          final next = grammar.types[current.type.firstType.token];
          if (next == null) break;
          if (!element && !current.type.isList) {
            final parent = steps.take(i).join('.');
            if (current.type.nullable) {
              siblings.putIfAbsent(parent, () => {}).add(step);
              checks.putIfAbsent(parent, () => _Reach(path, next));
            }
          }
          owner = next;
        }
        final found = grammar
            .storedFieldsOf(owner)
            .where((f) => grammar.columnsPrefixOf(f) == null && grammar.storedNameOf(f) == step);
        if (found.isEmpty) break;
        current = found.first;
        element = false;
      }
    }
    for (final entry in checks.entries) {
      final path = entry.value.path;
      final type = entry.value.type;
      for (final stored in grammar.storedFieldsOf(type)) {
        if (grammar.columnsPrefixOf(stored) != null || stored.type.nullable) continue;
        if (!siblings[entry.key]!.contains(grammar.storedNameOf(stored))) {
          final name = entry.key.split('.').last;
          fail("'$path' would create ${entry.key} without ${type.token}.${stored.name.token} when $name is missing: "
              'write the whole object {"$name": {...}}');
        }
      }
    }
  }

  void _write(String path) => _written.add(path);

  Object? tagged(Object? update) {
    if (update is Map && !_isSlot(update)) {
      return {for (final entry in update.entries) entry.key as String: _taggedOperator(entry.key as String, entry.value)};
    }
    if (update is List) {
      return [
        for (final stage in update)
          stage is Map && !_isSlot(stage)
              ? {
                  for (final entry in stage.entries)
                    entry.key as String:
                        entry.key == r'$set' || entry.key == r'$addFields' ? _taggedKeys(entry.value, (target, one) => _tag(one, target.type)) : entry.value
                }
              : stage
      ];
    }
    return update;
  }

  Object? taggedFilter(Object? filter) {
    if (filter is! Map || _isSlot(filter)) return filter;
    return {
      for (final entry in filter.entries)
        entry.key as String: _taggedEquality(entry.key as String, entry.value)
    };
  }

  Object? _taggedEquality(String key, Object? value) {
    if (key == r'$and' && value is List) return [for (final part in value) taggedFilter(part)];
    if (key.startsWith(r'$')) return value;
    final target = _resolve(key);
    if (target == null) return value;
    if (value is Map && !_isSlot(value) && value.keys.any((k) => (k as String).startsWith(r'$'))) {
      return value.containsKey(r'$eq') ? {...value, r'$eq': _tag(value[r'$eq'], target.type)} : value;
    }
    return _tag(value, target.type);
  }

  Object? _taggedOperator(String name, Object? value) {
    switch (name) {
      case r'$set':
      case r'$setOnInsert':
      case r'$min':
      case r'$max':
      case r'$inc':
      case r'$mul':
      case r'$pullAll':
        return _taggedKeys(value, (target, one) => _tag(one, target.type));
      case r'$push':
      case r'$addToSet':
        return _taggedKeys(value, (target, one) {
          final each = one is Map && !_isSlot(one) ? one[r'$each'] : null;
          if (each is List) return {...one as Map, r'$each': _tag(each, target.type)};
          return each != null ? one : _tag(one, target.type.inlineType);
        });
    }
    return value;
  }

  Object? _taggedKeys(Object? keys, Object? Function(_Target target, Object? value) tag) {
    if (keys is! Map || _isSlot(keys)) return keys;
    return {
      for (final entry in keys.entries)
        entry.key as String: _resolve(entry.key as String) == null ? entry.value : tag(_resolve(entry.key as String)!, entry.value)
    };
  }

  GLValueKind? _kindOf(GLType type) => grammar.valueKindOf(type.firstType.token);

  GLValueKind? _numberKind(GLType type) {
    final kind = _kindOf(type);
    return _slotTags.containsKey(kind) ? kind : null;
  }

  bool _isNumber(GLType type) => _kindOf(type)?.isNumber ?? false;

  Object? _tag(Object? value, GLType type) {
    if (value == null || _isSlot(value)) return value;
    if (type.isList) return value is List ? [for (final element in value) _tag(element, type.inlineType)] : value;
    final token = type.firstType.token;
    final kind = _kindOf(type);
    if (value is int && kind == GLValueKind.int64) return {r'$numberLong': value.toString()};
    if (value is int && kind == GLValueKind.int32) return {r'$numberInt': value.toString()};
    if (value is num && kind == GLValueKind.real) return {r'$numberDouble': value.toString()};
    final embedded = grammar.types[token];
    if (value is Map && embedded != null && !_isExpression(value)) {
      return {
        for (final entry in value.entries)
          entry.key as String: _tagMember(embedded, entry.key as String, entry.value)
      };
    }
    return value;
  }

  Object? _tagMember(GLTypeDefinition type, String name, Object? value) {
    final stored = grammar
        .storedFieldsOf(type)
        .where((f) => grammar.columnsPrefixOf(f) == null && grammar.storedNameOf(f) == name);
    return stored.isEmpty ? value : _tag(value, stored.first.type);
  }

  void _operator(String name, Object? value) {
    switch (name) {
      case r'$unset':
        if (value is Map && !_isSlot(value)) {
          for (final key in value.keys) {
            _remove(key as String);
          }
        }
        return;
      case r'$rename':
        if (value is Map && !_isSlot(value)) {
          for (final destination in value.values) {
            if (destination is String) _write(destination);
          }
        }
        _eachKey(value, writes: false, (path, target, destination) {
          _remove(path);
          final moved = destination is String ? _resolve(destination) : null;
          if (moved != null && !target.element && !moved.element && !_fits(target.field.type, moved.field.type, <String>{})) {
            fail("'$path' is ${target.label} (${_describe(target.field.type)}), and '$destination' is ${moved.label} "
                '(${_describe(moved.field.type)}): $name needs the same type');
          }
        });
        return;
      case r'$currentDate':
        _eachKey(value, (path, target, one) {
          if (target.element || target.field.type.isList || !_isDate(target.type.firstType.token)) {
            fail("'$path' is ${target.label}, which is not a date: $name needs a DateTime or Date field");
          }
        });
        return;
      case r'$pull':
      case r'$pullAll':
      case r'$pop':
        _eachKey(value, writes: false, (path, target, one) {
          if (target.element || !target.field.type.isList) {
            fail("'$path' is ${target.label}, which is not a list: $name needs a list field");
          }
          if (name == r'$pullAll') _value(one, target.type, target.label, path, expression: false);
        });
        return;
      case r'$set':
      case r'$setOnInsert':
      case r'$min':
      case r'$max':
        if (_isSlot(value)) return _wholeInput(value as Map);
        _eachKey(value, (path, target, one) => _value(one, target.type, target.label, path, expression: false));
        return;
      case r'$inc':
      case r'$mul':
        _eachKey(value, (path, target, one) {
          if (target.element || target.field.type.isList || !_isNumber(target.type)) {
            fail("'$path' is ${target.label}, which is not a number: $name needs a number field");
          }
          _value(one, target.type, target.label, path, expression: false);
        });
        return;
      case r'$push':
      case r'$addToSet':
        _eachKey(value, (path, target, one) {
          if (target.element || !target.field.type.isList) {
            fail("'$path' is ${target.label}, which is not a list: $name needs a list field");
          }
          final each = one is Map && !_isSlot(one) ? one[r'$each'] : null;
          if (each is List) {
            for (final element in each) {
              _value(element, target.type.inlineType, target.label, path, expression: false);
            }
          } else if (each != null) {
            _value(each, target.type, target.label, path, expression: false);
          } else {
            _value(one, target.type.inlineType, target.label, path, expression: false);
          }
        });
        return;
    }
    fail("'$name' is not supported in a native update yet (supported: \$set, \$setOnInsert, \$min, \$max, \$inc, \$mul, "
        '\$push, \$addToSet, \$pull, \$pullAll, \$pop, \$unset, \$rename, \$currentDate)');
  }

  void _stage(String name, Object? value) {
    if (name == r'$unset') {
      final paths = value is String ? [value] : value is List ? value : const [];
      for (final path in paths) {
        if (path is String) _remove(path);
      }
    } else if (name == r'$set' || name == r'$addFields') {
      _eachKey(value, (path, target, one) => _value(one, target.type, target.label, path, expression: true));
    }
  }

  void _eachKey(Object? keys, void Function(String path, _Target target, Object? value) check, {bool writes = true}) {
    if (keys is! Map || _isSlot(keys)) return;
    for (final entry in keys.entries) {
      final target = _resolve(entry.key as String);
      if (writes) _write(entry.key as String);
      if (target != null) check(entry.key as String, target, entry.value);
    }
  }

  void _remove(String path) {
    final target = _resolve(path);
    if (target == null) return;
    if (target.required) {
      fail("'$path' would be removed, and ${target.label} is required: no read could decode the document");
    }
    if (target.element && !target.field.type.inlineType.nullable) {
      fail("'$path' would leave null in ${_describe(target.field.type)}: use \$pull");
    }
  }

  _Target? _resolve(String path) {
    var owner = entity;
    GLField? current;
    var element = false;
    for (final part in path.split('.')) {
      if (_positionalStep.hasMatch(part)) {
        if (current == null || !current.type.isList) return null;
        element = true;
        continue;
      }
      if (current != null) {
        if (current.type.isList && !element) return null;
        final next = grammar.types[current.type.firstType.token];
        if (next == null) return null;
        owner = next;
      }
      final found = grammar
          .storedFieldsOf(owner)
          .where((f) => grammar.columnsPrefixOf(f) == null && grammar.storedNameOf(f) == part);
      if (found.isEmpty) return null;
      current = found.first;
      element = false;
    }
    return current == null ? null : _Target(owner, current, element);
  }

  void _value(Object? value, GLType type, String label, String path, {required bool expression}) {
    final problem = _misfit(value, type, expression);
    if (problem != null) fail("'$path' is $label (${_describe(type)}): $problem");
  }

  String _describe(GLType type) => type.isList ? '[${_describe(type.inlineType)}${type.inlineType.nullable ? '' : '!'}]' : type.token;

  String? _misfit(Object? value, GLType type, bool expression) {
    if (value == null) return type.nullable ? null : 'null would leave a required field null, which no read can decode';
    if (_isSlot(value)) {
      final name = (value as Map)[glSlotKey];
      final slot = _slotType(name);
      if (slot == null || _fits(slot, type, <String>{})) {
        _noteSlot(name, slot, type);
        return null;
      }
      return "the slot '$name' (${_describe(slot)}) does not fit";
    }
    if (type.isList) {
      if (value is! List) return expression && _isExpression(value) ? null : 'a list is expected';
      for (final element in value) {
        final problem = _misfit(element, type.inlineType, expression);
        if (problem != null) return problem;
      }
      return null;
    }
    if (_isExpression(value) || (expression && value is String && value.startsWith(r'$'))) return null;
    final token = type.firstType.token;
    if (_strings.contains(token)) {
      return value is String || (token == 'ID' && value is Map && _taggedValues.any(value.containsKey))
          ? null
          : 'a string is expected, got ${_kind(value)}';
    }
    final kind = _kindOf(type);
    switch (kind) {
      case GLValueKind.int32:
        if (value is Map && value.containsKey(r'$numberInt')) return null;
        if (value is! int) return 'a whole number is expected, got ${_kind(value)}';
        return value >= -2147483648 && value <= 2147483647
            ? null
            : '$value does not fit 32 bits: declare the field as Long, or write a number between -2147483648 and 2147483647';
      case GLValueKind.int64:
        if (value is Map && value.containsKey(r'$numberLong')) return null;
        return value is int ? null : 'a whole number is expected, got ${_kind(value)}';
      case GLValueKind.real:
        if (value is Map && value.containsKey(r'$numberDouble')) return null;
        return value is num ? null : 'a number is expected, got ${_kind(value)}';
      case GLValueKind.decimal:
        return value is Map && value.containsKey(r'$numberDecimal')
            ? null
            : 'a decimal is expected, written {"\$numberDecimal": "..."}, got ${_kind(value)}';
      case GLValueKind.objectId:
        return value is Map && value.containsKey(r'$oid') ? null : 'an object id is expected, written {"\$oid": "..."}, got ${_kind(value)}';
      case GLValueKind.text:
        return value is String ? null : 'a string is expected, got ${_kind(value)}';
      case GLValueKind.boolean:
        return value is bool ? null : 'a boolean is expected, got ${_kind(value)}';
      case GLValueKind.document:
        return value is Map ? null : 'an object is expected, got ${_kind(value)}';
      case GLValueKind.list:
        return value is List ? null : 'a list is expected, got ${_kind(value)}';
      default:
        break;
    }
    final enumeration = grammar.enums[token];
    if (enumeration != null) {
      if (value is! String) return 'an enum value is expected, got ${_kind(value)}';
      return enumeration.values.any((v) => v.wireName == value) ? null : "'$value' is not a value of $token";
    }
    if (_isDate(token) && !(value is Map && value.containsKey(r'$date'))) {
      return 'a date is expected, written {"\$date": ...}, got ${_kind(value)}';
    }
    final embedded = grammar.types[token];
    if (embedded != null) return _document(value, embedded, expression);
    return null;
  }

  bool _isDate(String token) {
    if (!grammar.scalars.containsKey(token)) return false;
    final kind = grammar.valueKindOf(token);
    return kind == GLValueKind.dateTime || (kind == GLValueKind.isoDate && grammar.scalarCodecs[token]?.db != null);
  }

  String? _document(Object? value, GLTypeDefinition type, bool expression) {
    if (value is! Map) return 'an object is expected, got ${_kind(value)}';
    final given = <String>{};
    for (final entry in value.entries) {
      final stored = grammar
          .storedFieldsOf(type)
          .where((f) => grammar.columnsPrefixOf(f) == null && grammar.storedNameOf(f) == entry.key);
      if (stored.isEmpty) continue;
      given.add(entry.key as String);
      final problem = _misfit(entry.value, stored.first.type, expression);
      if (problem != null) return '${type.token}.${stored.first.name.token}: $problem';
    }
    for (final stored in grammar.storedFieldsOf(type)) {
      if (grammar.columnsPrefixOf(stored) != null || stored.type.nullable) continue;
      if (!given.contains(grammar.storedNameOf(stored))) return '${type.token}.${stored.name.token} is required';
    }
    return null;
  }

  void _wholeInput(Map slot) {
    final type = _slotType(slot[glSlotKey]);
    final input = type == null || type.isList ? null : grammar.inputs[type.firstType.token];
    if (input == null) return;
    for (final inputField in input.fields) {
      final name = grammar.storedNameOf(inputField);
      final stored = grammar.storedFieldsOf(entity).where((f) => grammar.columnsPrefixOf(f) == null && grammar.storedNameOf(f) == name);
      if (stored.isNotEmpty && !_fits(inputField.type, stored.first.type, <String>{}, strict: true)) {
        fail("the input ${input.token} writes '$name' as ${_describe(inputField.type)}, and "
            '${entity.token}.${stored.first.name.token} is ${_describe(stored.first.type)}');
      }
    }
  }

  void _noteSlot(Object? name, GLType? from, GLType to) {
    if (name is! String || from == null) return;
    final target = to.firstType.token;
    final source = from.firstType.token;
    final targetKind = _numberKind(to);
    final sourceKind = _numberKind(from);
    if (targetKind == null || sourceKind == null) return;
    final previous = _slotTargets[name];
    if (previous != null && previous != target) {
      fail("the slot '$name' is written to a $previous and to a $target field, which store different number types: "
          'use one argument per field type');
    }
    _slotTargets[name] = target;
    if (sourceKind == targetKind) return;
    if (name.contains('.')) {
      fail("the slot '$name' is $source and is written to a $target field, which would store another number type: "
          'declare it as $target');
    }
    slotTags[name] = _slotTags[targetKind]!;
  }

  /// Whether a value of type [from] can be stored in a field of type [to]. A [strict] fit keeps the number type, for the
  /// values of an input, which are stored as they are declared.
  bool _fits(GLType from, GLType to, Set<String> visiting, {bool strict = false}) {
    if (from.isList != to.isList) return false;
    if (from.isList) {
      if (from.inlineType.nullable && !to.inlineType.nullable) return false;
      return _fits(from.inlineType, to.inlineType, visiting, strict: strict);
    }
    final a = from.firstType.token;
    final b = to.firstType.token;
    if (a == b) return true;
    if (_strings.contains(a) && _strings.contains(b)) return true;
    final fromKind = _numberKind(from);
    final toKind = _numberKind(to);
    if (fromKind != null && toKind != null) {
      if (fromKind == toKind) return true;
      if (strict) return false;
      return fromKind == GLValueKind.int32 || (fromKind == GLValueKind.int64 && toKind == GLValueKind.real);
    }
    final input = grammar.inputs[a];
    final embedded = grammar.types[b];
    if (input == null || embedded == null || !visiting.add('$a>$b')) return false;
    final given = <String>{};
    for (final inputField in input.fields) {
      final name = grammar.storedNameOf(inputField);
      final stored = grammar.storedFieldsOf(embedded).where((f) => grammar.columnsPrefixOf(f) == null && grammar.storedNameOf(f) == name);
      if (stored.isEmpty) continue;
      given.add(name);
      if (inputField.type.nullable && !stored.first.type.nullable) return false;
      if (!_fits(inputField.type, stored.first.type, visiting, strict: true)) return false;
    }
    return grammar.storedFieldsOf(embedded).every(
        (f) => grammar.columnsPrefixOf(f) != null || f.type.nullable || given.contains(grammar.storedNameOf(f)));
  }

  GLType? _slotType(Object? slot) {
    if (slot is! String) return null;
    final parts = slot.split('.');
    final arguments = field.arguments.where((GLArgumentDefinition a) => a.token.replaceFirst(r'$', '') == parts.first);
    if (arguments.isEmpty) return null;
    var type = arguments.first.type;
    for (final part in parts.skip(1)) {
      final input = type.isList ? null : grammar.inputs[type.firstType.token];
      final next = input?.fields.where((f) => f.name.token == part);
      if (next == null || next.isEmpty) return null;
      type = next.first.type;
    }
    return type;
  }

  bool _isSlot(Object? node) => node is Map && node.containsKey(glSlotKey);

  bool _isExpression(Object? value) =>
      value is Map && value.isNotEmpty && value.keys.every((k) => (k as String).startsWith(r'$')) && !_taggedValues.any(value.containsKey);

  String _kind(Object? value) => value is String
      ? 'a string'
      : value is bool
          ? 'a boolean'
          : value is int
              ? 'a whole number'
              : value is num
                  ? 'a number'
                  : value is List
                      ? 'a list'
                      : value is Map
                          ? 'an object'
                          : 'null';
}
