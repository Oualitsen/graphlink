class GLScalarCodec {
  static const placeholder = '{}';
  static const jsonTypes = {'String', 'Int', 'Double', 'Bool', 'Map', 'List'};

  final String type;
  final String? fromJson;
  final String? toJson;
  final Set<String> imports;
  final String? jsonType;
  final GLScalarDb? db;

  const GLScalarCodec({required this.type, this.fromJson, this.toJson, this.imports = const {}, this.jsonType, this.db});

  bool get canDecode => fromJson != null;

  bool get canEncode => toJson != null;

  bool get isAlias => !canDecode && !canEncode;

  factory GLScalarCodec.fromConfig(String scalar, Object? raw) {
    if (raw is String) return GLScalarCodec(type: raw);
    if (raw is! Map) {
      throw ArgumentError('typeMappings["$scalar"] must be a type name or an object, got $raw.');
    }
    final type = raw['type'];
    if (type is! String || type.isEmpty) {
      throw ArgumentError('typeMappings["$scalar"] needs a non-empty "type".');
    }
    final fromJson = _expression(scalar, 'fromJson', raw['fromJson']);
    final toJson = _expression(scalar, 'toJson', raw['toJson']);
    return GLScalarCodec(
      type: type,
      fromJson: fromJson,
      toJson: toJson,
      imports: _imports(scalar, raw['import']),
      jsonType: _jsonType(scalar, raw['jsonType']),
      db: raw['db'] == null ? null : GLScalarDb.fromConfig(scalar, raw['db']),
    );
  }

  String decode(String expression) => _apply(fromJson, expression);

  String encode(String expression) => _apply(toJson, expression);

  static String _apply(String? template, String expression) =>
      template == null ? expression : template.replaceAll(placeholder, expression);

  static String? _expression(String scalar, String key, Object? value) {
    if (value == null) return null;
    if (value is! String || !value.contains(placeholder)) {
      throw ArgumentError('typeMappings["$scalar"].$key must be a string containing $placeholder, got $value.');
    }
    return value;
  }

  static String? _jsonType(String scalar, Object? value) {
    if (value == null) return null;
    if (value is! String || !jsonTypes.contains(value)) {
      throw ArgumentError('typeMappings["$scalar"].jsonType must be one of ${jsonTypes.join(', ')}, got $value.');
    }
    return value;
  }

  static Set<String> _imports(String scalar, Object? value) {
    if (value == null) return const {};
    final items = value is List ? value : [value];
    if (items.any((e) => e is! String || e.isEmpty)) {
      throw ArgumentError('typeMappings["$scalar"].import must be a string or a list of strings, got $value.');
    }
    return Set.unmodifiable(items.cast<String>());
  }
}

/// How a database stores the JSON value of a scalar: the `db` entry of its `typeMappings` entry.
class GLScalarDb {
  static const stores = {'string', 'int', 'long', 'double', 'bool', 'decimal', 'date', 'dateTime', 'objectId', 'document', 'array'};

  static const alwaysOrdered = {'int', 'long', 'double', 'decimal', 'date', 'dateTime'};

  final String store;
  static const epochs = {'millis', 'seconds'};

  final bool ordered;

  /// The unit of a `long` store that holds a time, since 1970-01-01T00:00:00Z.
  final String? epoch;

  const GLScalarDb({required this.store, this.ordered = false, this.epoch});

  factory GLScalarDb.fromConfig(String scalar, Object? raw) {
    final key = 'typeMappings["$scalar"].db';
    if (raw is! Map) throw ArgumentError('$key must be an object, got $raw.');
    final store = raw['store'];
    if (!stores.contains(store)) throw ArgumentError('$key.store must be one of ${stores.join(', ')}, got $store.');
    final ordered = raw['ordered'] ?? false;
    if (ordered is! bool) throw ArgumentError('$key.ordered must be a boolean, got $ordered.');
    if (raw['ordered'] == false && alwaysOrdered.contains(store)) {
      throw ArgumentError('$key.ordered cannot be false for "store": "$store": numbers and dates are always ordered.');
    }
    final epoch = raw['epoch'];
    if (epoch != null && (epoch is! String || !epochs.contains(epoch))) {
      throw ArgumentError('$key.epoch must be one of ${epochs.join(', ')}, got $epoch.');
    }
    if (epoch != null && store != 'long') throw ArgumentError('$key.epoch only applies to "store": "long", got "$store".');
    return GLScalarDb(store: store as String, ordered: ordered, epoch: epoch as String?);
  }
}
