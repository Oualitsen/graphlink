/// The static runtime behind `toStore` / `fromStore`, one per language. Typed values travel as GraphLink value tags:
/// `{"$glOid": hex}`, `{"$glDate": ISO-8601}` and `{"$glDecimal": string}`. A null value is never tagged. Readers accept
/// exactly the tag they expect and fail on anything else.
library;

import 'package:graphlink/src/serializers/client_serializers/python/python_client_constants.dart' show pythonJsonChecks;
import 'package:graphlink/src/serializers/client_serializers/typescript/typescript_client_constants.dart' show tsJsonChecks;

String dartStoreRuntime = r'''
enum GLDbErrorKind { invalidArgument, decode, duplicateKey, database }

/// A refusal or a failure of the data layer; [kind] says which. [written] holds the ids a failed insertMany had already
/// written, and [cause] the error of the driver. It is a [FormatException], as the refusals of the store always were.
class GLDbException extends FormatException {
  final GLDbErrorKind kind;
  final List<Object?> written;
  final Object? cause;

  const GLDbException(String message, {this.kind = GLDbErrorKind.invalidArgument, this.written = const [], this.cause})
      : super(message);

  const GLDbException.decode(String message, {Object? cause}) : this(message, kind: GLDbErrorKind.decode, cause: cause);

  @override
  String toString() => 'GLDbException: $message';
}

class GLStore {
  static Map<String, dynamic> flat(Map<String, dynamic> map) {
    final out = <String, dynamic>{};
    map.forEach((key, value) {
      if (!key.startsWith('.columns.')) {
        out[key] = value;
      } else if (value is Map) {
        final prefix = key.substring(9);
        value.forEach((inner, innerValue) => out['$prefix$inner'] = innerValue);
      }
    });
    return out;
  }

  static Map<String, dynamic> columns(Map<String, dynamic> map, String prefix) => {
        for (final entry in map.entries)
          if (entry.key.startsWith(prefix)) entry.key.substring(prefix.length): entry.value,
      };

  static bool hasPrefix(Map<String, dynamic> map, String prefix) => map.keys.any((key) => key.startsWith(prefix));

  static Map<String, dynamic>? columnsOrNull(Map<String, dynamic> map, String prefix) {
    final found = columns(map, prefix);
    return found.values.any((value) => value != null) ? found : null;
  }

  static final _oidText = RegExp(r'^[0-9a-fA-F]{24}$');
  static final _dateText =
      RegExp(r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(\.\d{1,3})?(Z|[+-](\d{2}):(\d{2}))$');
  static final _dayText = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');
  static final _decimalText = RegExp(r'^[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?$');
  static final _timeText = RegExp(r'^\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}:\d{2}(\.\d+)?([Zz]|[+-]\d{2}:\d{2})$');

  static Map<String, dynamic>? oid(Object? value) {
    if (value != null && !(value is String && _oidText.hasMatch(value))) {
      throw GLDbException('Expected an id of 24 hexadecimal digits, got "$value"');
    }
    return _tag(r'$glOid', value);
  }

  static Map<String, dynamic>? date(Object? value) {
    final parts = value is String ? _dateText.firstMatch(value) : null;
    if (value != null && !(parts != null && _inCalendar(parts, 3) && _inClock(parts) && _inRange(parts))) {
      throw GLDbException(parts != null
          ? '"$value" is not a date in the calendar from 0001 to 9999 in UTC'
          : value is String && _timeText.hasMatch(value)
              ? (value.contains(RegExp('[tz]'))
                  ? 'A date is written with T and Z in upper case, got "$value"'
                  : 'A date holds milliseconds at most, got "$value"')
              : 'Expected a date as RFC 3339 with an offset (Z or +hh:mm), got "$value"');
    }
    return _tag(r'$glDate', value);
  }

  static bool _inCalendar(Match parts, int count) {
    final year = int.parse(parts[1]!), month = int.parse(parts[2]!), day = int.parse(parts[3]!);
    if (year < 1 || month < 1 || month > 12 || day < 1) return false;
    final leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
    const lengths = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
    return day <= (month == 2 && leap ? 29 : lengths[month - 1]);
  }

  static bool _inRange(Match parts) {
    final first = parts[1] == '0001' && parts[2] == '01' && parts[3] == '01';
    final last = parts[1] == '9999' && parts[2] == '12' && parts[3] == '31';
    if (!first && !last) {
      return true;
    }
    final sign = parts[8]!.startsWith('-') ? -1 : 1;
    final offset = parts[9] == null ? 0 : sign * (int.parse(parts[9]!) * 60 + int.parse(parts[10]!));
    final utcMinutes = int.parse(parts[4]!) * 60 + int.parse(parts[5]!) - offset;
    return first ? utcMinutes >= 0 : utcMinutes < 1440;
  }

  static bool _inClock(Match parts) {
    if (int.parse(parts[4]!) > 23 || int.parse(parts[5]!) > 59 || int.parse(parts[6]!) > 59) return false;
    return parts[9] == null || (int.parse(parts[9]!) <= 23 && int.parse(parts[10]!) <= 59);
  }

  static Map<String, dynamic>? decimal(Object? value) {
    if (value != null && !(value is String && _decimalText.hasMatch(value))) {
      throw GLDbException('Expected a decimal number, got "$value"');
    }
    if (value != null && !_fitsDecimal128(value as String)) {
      throw GLDbException('"$value" does not fit a 128-bit decimal (34 digits)');
    }
    return _tag(r'$glDecimal', value);
  }

  static bool _fitsDecimal128(String text) {
    final match = RegExp(r'^[+-]?(\d*)(?:\.(\d*))?(?:[eE]([+-]?\d+))?$').firstMatch(text)!;
    final fraction = match[2] ?? '';
    final digits = '${match[1]}$fraction'.replaceFirst(RegExp('^0+'), '');
    final exponent = int.tryParse(match[3] ?? '0');
    if (digits.length > 34 || exponent == null) return false;
    final lastDigit = exponent - fraction.length;
    return lastDigit >= -6176 && lastDigit <= 6111;
  }

  static Map<String, dynamic>? day(Object? value) {
    final parts = value is String ? _dayText.firstMatch(value) : null;
    if (value != null && !(parts != null && _inCalendar(parts, 3))) {
      throw GLDbException('Expected a date as YYYY-MM-DD, got "$value"');
    }
    return _tag(r'$glDate', value == null ? null : '${value}T00:00:00Z');
  }

  static String _nonFinite(double value) => value.isNaN ? 'NaN' : (value.isNegative ? '-Infinity' : 'Infinity');

  static dynamic real(Object? value) {
    if (value == null) {
      return null;
    }
    return {r'$glDouble': _finite(value).toString()};
  }

  static double _finite(Object value) {
    if (value is! num) {
      throw GLDbException('Expected a number, got $value');
    }
    final number = value.toDouble();
    if (!number.isFinite) {
      throw GLDbException('${_nonFinite(number)} is not a Float');
    }
    return number;
  }

  static BigInt _integral(Object value) {
    if (value is int) {
      return BigInt.from(value);
    }
    if (value is double && value.isFinite && value == value.truncateToDouble()) {
      return BigInt.from(value);
    }
    throw GLDbException('Expected an integer, got ${value is String ? '"$value"' : value}');
  }

  static dynamic whole(Object? value) {
    if (value == null) {
      return null;
    }
    final number = _integral(value);
    if (number.bitLength > 31) {
      throw GLDbException('Expected an integer between -2147483648 and 2147483647, got $value');
    }
    return {r'$glInt': number.toString()};
  }

  static dynamic wide(Object? value) {
    if (value == null) {
      return null;
    }
    BigInt? number;
    if (value is String) {
      number = BigInt.tryParse(value);
      if (number == null) {
        throw GLDbException('Expected an integer, got "$value"');
      }
    } else {
      number = _integral(value);
    }
    if (number.bitLength > 63) {
      throw GLDbException('$value does not fit 64 bits');
    }
    return {r'$glLong': number.toString()};
  }

  static Object? _untagged(Object? value) {
    if (value is Map && value.length == 1) {
      final tag = value.keys.first;
      final text = value[tag];
      if (text is String && (tag == r'$glInt' || tag == r'$glLong' || tag == r'$glDouble')) {
        try {
          return tag == r'$glDouble' ? double.parse(text) : int.parse(text);
        } on FormatException {
          throw GLDbException('Expected a number in {"$tag": ...}, got "$text"');
        }
      }
    }
    return value;
  }

  static T _decoding<T>(T Function() read) {
    try {
      return read();
    } on GLDbException catch (e) {
      throw GLDbException.decode(e.message, cause: e);
    }
  }

  static dynamic readReal(Object? value) => _decoding(() {
        final plain = _untagged(value);
        if (plain != null) {
          _finite(plain);
        }
        return plain;
      });

  static dynamic readWhole(Object? value) => _decoding(() {
        final plain = _readIntegral(value);
        if (plain is num && (plain < -2147483648 || plain > 2147483647)) {
          throw GLDbException('Expected an integer between -2147483648 and 2147483647, got $plain');
        }
        return plain;
      });

  static dynamic readWide(Object? value) => _decoding(() => _readIntegral(value));

  static Object? _readIntegral(Object? value) {
    final plain = _untagged(value);
    if (plain != null) {
      _integral(plain);
    }
    return plain;
  }

  static dynamic readOid(Object? value) => _read(r'$glOid', value);

  static dynamic readDate(Object? value) => _read(r'$glDate', value);

  static dynamic readDecimal(Object? value) {
    value = _decoding(() => _untagged(value));
    if (value is double && value.isFinite) return _plain(value);
    if (value is int) return value.toString();
    return _read(r'$glDecimal', value);
  }

  static String _plain(double value) {
    final text = value.toString();
    if (!text.contains('e')) return text.endsWith('.0') ? text.substring(0, text.length - 2) : text;
    final digits = RegExp(r'^(-?)(\d)(?:\.(\d+))?e([+-]?\d+)$').firstMatch(text)!;
    final fraction = digits[3] ?? '';
    final exponent = int.parse(digits[4]!);
    final all = '${digits[2]}$fraction';
    final point = 1 + exponent;
    if (point <= 0) return '${digits[1]}0.${'0' * -point}$all';
    return '${digits[1]}${all.padRight(point, '0')}${all.length > point ? '.${all.substring(point)}' : ''}';
  }

  static dynamic readDay(Object? value) {
    final date = _read(r'$glDate', value);
    if (date == null) return null;
    if (date.length < 10) throw GLDbException.decode('Expected a date in the stored document, got $date');
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}T00:00:00(\.0+)?Z$').hasMatch(date)) {
      throw GLDbException.decode('Expected a date at midnight UTC, got $date');
    }
    return date.substring(0, 10);
  }

  /// Reads one field of a stored document: a value of the wrong type is reported with the field.
  static T field<T>(String path, Object? value, T Function() read) {
    try {
      return read();
    } on TypeError {
      throw GLDbException.decode('$path is a ${value.runtimeType} in the stored document, which is not the type it declares');
    } on FormatException catch (e) {
      throw GLDbException.decode('$path: ${e.message}', cause: e);
    }
  }

  /// A whole number stored as a double reads as an integer, as data written by other programs has it.
  static int? integer(Object? value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is double && value.isFinite && value == value.truncateToDouble()) return value.toInt();
    throw _Mismatch('Expected an integer in the stored document, got $value');
  }

  static Map<String, dynamic>? _tag(String tag, Object? value) => value == null ? null : {tag: value};

  static String? _read(String tag, Object? value) {
    if (value == null) return null;
    if (value is Map && value.length == 1) {
      final content = value[tag];
      if (content is String) return content;
    }
    throw GLDbException.decode('Expected {"$tag": string} in the stored document, got $value');
  }
}

class _Mismatch extends GLDbException {
  const _Mismatch(String message) : super(message, kind: GLDbErrorKind.decode);
}
''';

String javaStoreRuntime = r'''
public final class GLStore {
    private GLStore() {
    }

    public static Map<String, Object> flat(Map<String, Object> map) {
        Map<String, Object> out = new HashMap<>();
        for (Map.Entry<String, Object> entry : map.entrySet()) {
            String key = entry.getKey();
            if (!key.startsWith(".columns.")) {
                out.put(key, entry.getValue());
            } else if (entry.getValue() instanceof Map) {
                String prefix = key.substring(9);
                for (Map.Entry<?, ?> inner : ((Map<?, ?>) entry.getValue()).entrySet()) {
                    out.put(prefix + inner.getKey(), inner.getValue());
                }
            }
        }
        return out;
    }

    public static Map<String, Object> columns(Map<String, Object> map, String prefix) {
        Map<String, Object> out = new HashMap<>();
        for (Map.Entry<String, Object> entry : map.entrySet()) {
            if (entry.getKey().startsWith(prefix)) {
                out.put(entry.getKey().substring(prefix.length()), entry.getValue());
            }
        }
        return out;
    }

    public static boolean hasPrefix(Map<String, Object> map, String prefix) {
        for (String key : map.keySet()) {
            if (key.startsWith(prefix)) {
                return true;
            }
        }
        return false;
    }

    public static Map<String, Object> columnsOrNull(Map<String, Object> map, String prefix) {
        Map<String, Object> found = columns(map, prefix);
        for (Object value : found.values()) {
            if (value != null) {
                return found;
            }
        }
        return null;
    }

    public static <T> T element(T value) {
        if (value == null) {
            throw new GLDbException("Unexpected null element in a non-null list of the stored document");
        }
        return value;
    }

    private static final Pattern OID_TEXT = Pattern.compile("^[0-9a-fA-F]{24}$");
    private static final Pattern DATE_TEXT = Pattern.compile(
            "^(\\d{4})-(\\d{2})-(\\d{2})T(\\d{2}):(\\d{2}):(\\d{2})(\\.\\d{1,3})?(Z|[+-](\\d{2}):(\\d{2}))$");
    private static final Pattern DAY_TEXT = Pattern.compile("^(\\d{4})-(\\d{2})-(\\d{2})$");
    private static final Pattern DECIMAL_TEXT = Pattern.compile(
            "^[+-]?(\\d+(\\.\\d*)?|\\.\\d+)([eE][+-]?\\d+)?$");
    private static final Pattern TIME_TEXT = Pattern.compile(
            "^\\d{4}-\\d{2}-\\d{2}[Tt]\\d{2}:\\d{2}:\\d{2}(\\.\\d+)?([Zz]|[+-]\\d{2}:\\d{2})$");

    public static Map<String, Object> oid(Object value) {
        if (value != null && !(value instanceof String && OID_TEXT.matcher((String) value).matches())) {
            throw new GLDbException("Expected an id of 24 hexadecimal digits, got \"" + value + "\"");
        }
        return tag("$glOid", value);
    }

    public static Map<String, Object> date(Object value) {
        Matcher parts = value instanceof String ? DATE_TEXT.matcher((String) value) : null;
        if (value != null && !(parts != null && parts.matches() && inCalendar(parts) && inClock(parts) && inRange(parts))) {
            if (parts != null && parts.matches()) {
                throw new GLDbException("\"" + value + "\" is not a date in the calendar from 0001 to 9999 in UTC");
            }
            if (value instanceof String && TIME_TEXT.matcher((String) value).matches()) {
                if (((String) value).matches(".*[tz].*")) {
                    throw new GLDbException("A date is written with T and Z in upper case, got \"" + value + "\"");
                }
                throw new GLDbException("A date holds milliseconds at most, got \"" + value + "\"");
            }
            throw new GLDbException("Expected a date as RFC 3339 with an offset (Z or +hh:mm), got \"" + value + "\"");
        }
        return tag("$glDate", value);
    }

    private static boolean inCalendar(Matcher parts) {
        int year = Integer.parseInt(parts.group(1));
        int month = Integer.parseInt(parts.group(2));
        int day = Integer.parseInt(parts.group(3));
        if (year < 1 || month < 1 || month > 12 || day < 1) {
            return false;
        }
        boolean leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
        int[] lengths = {31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
        return day <= lengths[month - 1];
    }

    private static boolean inRange(Matcher parts) {
        boolean first = parts.group(1).equals("0001") && parts.group(2).equals("01") && parts.group(3).equals("01");
        boolean last = parts.group(1).equals("9999") && parts.group(2).equals("12") && parts.group(3).equals("31");
        if (!first && !last) {
            return true;
        }
        int sign = parts.group(8).startsWith("-") ? -1 : 1;
        int offset = parts.group(9) == null ? 0 : sign * (Integer.parseInt(parts.group(9)) * 60 + Integer.parseInt(parts.group(10)));
        int utcMinutes = Integer.parseInt(parts.group(4)) * 60 + Integer.parseInt(parts.group(5)) - offset;
        return first ? utcMinutes >= 0 : utcMinutes < 1440;
    }

    private static boolean inClock(Matcher parts) {
        if (Integer.parseInt(parts.group(4)) > 23 || Integer.parseInt(parts.group(5)) > 59 || Integer.parseInt(parts.group(6)) > 59) {
            return false;
        }
        return parts.group(9) == null || (Integer.parseInt(parts.group(9)) <= 23 && Integer.parseInt(parts.group(10)) <= 59);
    }

    public static Map<String, Object> decimal(Object value) {
        if (value != null && !(value instanceof String && DECIMAL_TEXT.matcher((String) value).matches())) {
            throw new GLDbException("Expected a decimal number, got \"" + value + "\"");
        }
        if (value != null && !fitsDecimal128((String) value)) {
            throw new GLDbException("\"" + value + "\" does not fit a 128-bit decimal (34 digits)");
        }
        return tag("$glDecimal", value);
    }

    private static final Pattern DECIMAL_PARTS = Pattern.compile("^[+-]?(\\d*)(?:\\.(\\d*))?(?:[eE]([+-]?\\d+))?$");

    private static boolean fitsDecimal128(String text) {
        Matcher match = DECIMAL_PARTS.matcher(text);
        if (!match.matches()) {
            return false;
        }
        String fraction = match.group(2) == null ? "" : match.group(2);
        String digits = (match.group(1) + fraction).replaceFirst("^0+", "");
        long exponent;
        try {
            exponent = match.group(3) == null ? 0 : Long.parseLong(match.group(3));
        } catch (NumberFormatException error) {
            return false;
        }
        long lastDigit = exponent - fraction.length();
        return digits.length() <= 34 && lastDigit >= -6176 && lastDigit <= 6111;
    }

    public static Map<String, Object> day(Object value) {
        Matcher parts = value instanceof String ? DAY_TEXT.matcher((String) value) : null;
        if (value != null && !(parts.matches() && inCalendar(parts))) {
            throw new GLDbException("Expected a date as YYYY-MM-DD, got \"" + value + "\"");
        }
        return tag("$glDate", value == null ? null : value + "T00:00:00Z");
    }

    private static String nonFinite(double value) {
        return Double.isNaN(value) ? "NaN" : value < 0 ? "-Infinity" : "Infinity";
    }

    private static double finite(Object value) {
        if (!(value instanceof Number)) {
            throw new GLDbException("Expected a number, got " + value);
        }
        double number = ((Number) value).doubleValue();
        if (!Double.isFinite(number)) {
            throw new GLDbException(nonFinite(number) + " is not a Float");
        }
        return number;
    }

    private static java.math.BigInteger integral(Object value) {
        java.math.BigDecimal exact = null;
        if (value instanceof Number) {
            try {
                exact = new java.math.BigDecimal(value.toString());
            } catch (NumberFormatException error) {
                exact = null;
            }
        }
        if (exact == null || (exact.signum() != 0 && exact.stripTrailingZeros().scale() > 0)) {
            throw new GLDbException("Expected an integer, got " + (value instanceof String ? "\"" + value + "\"" : value));
        }
        return exact.toBigInteger();
    }

    public static Object real(Object value) {
        return value == null ? null : tag("$glDouble", Double.toString(finite(value)));
    }

    public static Object whole(Object value) {
        if (value == null) {
            return null;
        }
        java.math.BigInteger number = integral(value);
        if (number.bitLength() > 31) {
            throw new GLDbException("Expected an integer between -2147483648 and 2147483647, got " + value);
        }
        return tag("$glInt", number.toString());
    }

    public static Object wide(Object value) {
        if (value == null) {
            return null;
        }
        java.math.BigInteger number = integral(value);
        if (number.bitLength() > 63) {
            throw new GLDbException(value + " does not fit 64 bits");
        }
        return tag("$glLong", number.toString());
    }

    private static Object untag(Object value) {
        if (value instanceof Map && ((Map<?, ?>) value).size() == 1) {
            Object name = ((Map<?, ?>) value).keySet().iterator().next();
            Object content = ((Map<?, ?>) value).get(name);
            if (content instanceof String && ("$glInt".equals(name) || "$glLong".equals(name) || "$glDouble".equals(name))) {
                String text = (String) content;
                try {
                    return "$glDouble".equals(name) ? (Object) Double.valueOf(text) : (Object) Long.valueOf(text);
                } catch (NumberFormatException error) {
                    throw new GLDbException("Expected a number in {\"" + name + "\": ...}, got \"" + text + "\"");
                }
            }
        }
        return value;
    }

    public static Object readReal(Object value) {
        try {
            Object plain = untag(value);
            if (plain != null) {
                finite(plain);
            }
            return plain;
        } catch (GLDbException error) {
            throw GLDbException.decode(error.getMessage(), error);
        }
    }

    public static Object readWhole(Object value) {
        return readIntegral(value, 31);
    }

    public static Object readWide(Object value) {
        return readIntegral(value, 63);
    }

    private static Object readIntegral(Object value, int bits) {
        try {
            Object plain = untag(value);
            if (plain != null && integral(plain).bitLength() > bits) {
                throw new GLDbException(bits == 31
                        ? "Expected an integer between -2147483648 and 2147483647, got " + plain
                        : plain + " does not fit 64 bits");
            }
            return plain;
        } catch (GLDbException error) {
            throw GLDbException.decode(error.getMessage(), error);
        }
    }

    public static Object readOid(Object value) {
        return read("$glOid", value);
    }

    public static Object readDate(Object value) {
        return read("$glDate", value);
    }

    private static Object untagged(Object value) {
        try {
            return untag(value);
        } catch (GLDbException error) {
            throw GLDbException.decode(error.getMessage(), error);
        }
    }

    public static Object readDecimal(Object value) {
        value = untagged(value);
        if (value instanceof Double && !((Double) value).isNaN() && !((Double) value).isInfinite()) {
            return new BigDecimal(Double.toString((Double) value)).stripTrailingZeros().toPlainString();
        }
        if (value instanceof Integer || value instanceof Long) {
            return value.toString();
        }
        return read("$glDecimal", value);
    }

    public static Object readDay(Object value) {
        String date = read("$glDate", value);
        if (date == null) {
            return null;
        }
        if (date.length() < 10) {
            throw GLDbException.decode("Expected a date in the stored document, got " + date);
        }
        if (!date.matches("^\\d{4}-\\d{2}-\\d{2}T00:00:00(\\.0+)?Z$")) {
            throw GLDbException.decode("Expected a date at midnight UTC, got " + date);
        }
        return date.substring(0, 10);
    }

    /** Reads one field of a stored document: a value of the wrong type is reported with the field. */
    public static <T> T field(String path, Object value, Supplier<T> read) {
        try {
            return read.get();
        } catch (ClassCastException error) {
            throw GLDbException.decode(path + " is a " + (value == null ? "null" : value.getClass().getSimpleName())
                    + " in the stored document, which is not the type it declares", error);
        } catch (RuntimeException error) {
            throw GLDbException.decode(path + ": " + error.getMessage(), error);
        }
    }

    private static Map<String, Object> tag(String tag, Object value) {
        if (value == null) {
            return null;
        }
        Map<String, Object> map = new HashMap<>();
        map.put(tag, value);
        return map;
    }

    private static String read(String tag, Object value) {
        if (value == null) {
            return null;
        }
        if (value instanceof Map && ((Map<?, ?>) value).size() == 1) {
            Object content = ((Map<?, ?>) value).get(tag);
            if (content instanceof String) {
                return (String) content;
            }
        }
        throw GLDbException.decode("Expected {\"" + tag + "\": string} in the stored document, got " + value);
    }
}
''';

String kotlinStoreRuntime = r'''
object GLStore {
    fun flat(map: Map<String, Any?>): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>()
        for ((key, value) in map) {
            if (!key.startsWith(".columns.")) {
                out[key] = value
            } else if (value is Map<*, *>) {
                val prefix = key.substring(9)
                for ((inner, innerValue) in value) out[prefix + inner] = innerValue
            }
        }
        return out
    }

    fun columns(map: Map<String, Any?>, prefix: String): Map<String, Any?> =
        map.filterKeys { it.startsWith(prefix) }.mapKeys { it.key.substring(prefix.length) }

    fun columnsOrNull(map: Map<String, Any?>, prefix: String): Map<String, Any?>? =
        columns(map, prefix).takeIf { found -> found.values.any { it != null } }

    private val oidText = Regex("^[0-9a-fA-F]{24}$")
    private val dateText = Regex("^(\\d{4})-(\\d{2})-(\\d{2})T(\\d{2}):(\\d{2}):(\\d{2})(\\.\\d{1,3})?(Z|[+-](\\d{2}):(\\d{2}))$")
    private val dayText = Regex("^(\\d{4})-(\\d{2})-(\\d{2})$")
    private val decimalText = Regex("^[+-]?(\\d+(\\.\\d*)?|\\.\\d+)([eE][+-]?\\d+)?$")
    private val midnight = Regex("^\\d{4}-\\d{2}-\\d{2}T00:00:00(\\.0+)?Z$")
    private val timeText = Regex("^\\d{4}-\\d{2}-\\d{2}[Tt]\\d{2}:\\d{2}:\\d{2}(\\.\\d+)?([Zz]|[+-]\\d{2}:\\d{2})$")

    fun oid(value: Any?): Map<String, Any?>? {
        require(value == null || value is String && oidText.matches(value)) { "Expected an id of 24 hexadecimal digits, got \"$value\"" }
        return tag("\$glOid", value)
    }

    fun date(value: Any?): Map<String, Any?>? {
        val parts = (value as? String)?.let { dateText.matchEntire(it) }
        if (value != null && !(parts != null && inCalendar(parts) && inClock(parts) && inRange(parts))) {
            require(parts == null) { "\"$value\" is not a date in the calendar from 0001 to 9999 in UTC" }
            if (value is String && timeText.matches(value)) {
                require(!value.any { it == 't' || it == 'z' }) { "A date is written with T and Z in upper case, got \"$value\"" }
                throw GLDbException("A date holds milliseconds at most, got \"$value\"")
            }
            throw GLDbException("Expected a date as RFC 3339 with an offset (Z or +hh:mm), got \"$value\"")
        }
        return tag("\$glDate", value)
    }

    private fun inCalendar(parts: MatchResult): Boolean {
        val (year, month, day) = parts.groupValues.drop(1).take(3).map { it.toInt() }
        if (year < 1 || month < 1 || month > 12 || day < 1) return false
        val leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        val lengths = intArrayOf(31, if (leap) 29 else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31)
        return day <= lengths[month - 1]
    }

    private fun inRange(parts: MatchResult): Boolean {
        val g = parts.groupValues
        val first = g[1] == "0001" && g[2] == "01" && g[3] == "01"
        val last = g[1] == "9999" && g[2] == "12" && g[3] == "31"
        if (!first && !last) {
            return true
        }
        val sign = if (g[8].startsWith("-")) -1 else 1
        val offset = if (g[9].isEmpty()) 0 else sign * (g[9].toInt() * 60 + g[10].toInt())
        val utcMinutes = g[4].toInt() * 60 + g[5].toInt() - offset
        return if (first) utcMinutes >= 0 else utcMinutes < 1440
    }

    private fun inClock(parts: MatchResult): Boolean {
        val g = parts.groupValues
        if (g[4].toInt() > 23 || g[5].toInt() > 59 || g[6].toInt() > 59) return false
        return g[9].isEmpty() || (g[9].toInt() <= 23 && g[10].toInt() <= 59)
    }

    fun decimal(value: Any?): Map<String, Any?>? {
        require(value == null || value is String && decimalText.matches(value)) { "Expected a decimal number, got \"$value\"" }
        require(value == null || fitsDecimal128(value as String)) { "\"$value\" does not fit a 128-bit decimal (34 digits)" }
        return tag("\$glDecimal", value)
    }

    private val decimalParts = Regex("^[+-]?(\\d*)(?:\\.(\\d*))?(?:[eE]([+-]?\\d+))?$")

    private fun fitsDecimal128(text: String): Boolean {
        val match = decimalParts.matchEntire(text) ?: return false
        val fraction = match.groupValues[2]
        val digits = (match.groupValues[1] + fraction).trimStart('0')
        val exponent = if (match.groupValues[3].isEmpty()) 0L else match.groupValues[3].toLongOrNull() ?: return false
        val lastDigit = exponent - fraction.length
        return digits.length <= 34 && lastDigit >= -6176 && lastDigit <= 6111
    }

    fun day(value: Any?): Map<String, Any?>? {
        val parts = (value as? String)?.let { dayText.matchEntire(it) }
        require(value == null || parts != null && inCalendar(parts)) { "Expected a date as YYYY-MM-DD, got \"$value\"" }
        return tag("\$glDate", value?.let { "${it}T00:00:00Z" })
    }

    private fun nonFinite(value: Double): String = if (value.isNaN()) "NaN" else if (value < 0) "-Infinity" else "Infinity"

    private fun finite(value: Any?): Double {
        if (value !is Number) {
            throw GLDbException("Expected a number, got $value")
        }
        val number = value.toDouble()
        if (!number.isFinite()) {
            throw GLDbException("${nonFinite(number)} is not a Float")
        }
        return number
    }

    private fun integral(value: Any?): java.math.BigInteger {
        val exact = if (value is Number) value.toString().toBigDecimalOrNull() else null
        if (exact == null || (exact.signum() != 0 && exact.stripTrailingZeros().scale() > 0)) {
            throw GLDbException("Expected an integer, got ${if (value is String) "\"$value\"" else value}")
        }
        return exact.toBigInteger()
    }

    fun real(value: Any?): Any? = if (value == null) null else tag("\$glDouble", finite(value).toString())

    fun whole(value: Any?): Any? {
        if (value == null) {
            return null
        }
        val number = integral(value)
        if (number.bitLength() > 31) {
            throw GLDbException("Expected an integer between -2147483648 and 2147483647, got $value")
        }
        return tag("\$glInt", number.toString())
    }

    fun wide(value: Any?): Any? {
        if (value == null) {
            return null
        }
        val number = integral(value)
        if (number.bitLength() > 63) {
            throw GLDbException("$value does not fit 64 bits")
        }
        return tag("\$glLong", number.toString())
    }

    private fun untag(value: Any?): Any? {
        if (value !is Map<*, *> || value.size != 1) {
            return value
        }
        val name = value.keys.first()
        val text = value[name]
        if (text !is String || (name != "\$glInt" && name != "\$glLong" && name != "\$glDouble")) {
            return value
        }
        return (if (name == "\$glDouble") text.toDoubleOrNull() else text.toLongOrNull())
            ?: throw GLDbException("Expected a number in {\"$name\": ...}, got \"$text\"")
    }

    private inline fun <T> decoding(read: () -> T): T = try {
        read()
    } catch (error: GLDbException) {
        throw GLDbException.decode(error.message.orEmpty(), error)
    }

    private inline fun require(value: Boolean, lazyMessage: () -> Any) {
        if (!value) throw GLDbException(lazyMessage().toString())
    }

    fun readReal(value: Any?): Any? = decoding {
        val plain = untag(value)
        if (plain != null) {
            finite(plain)
        }
        plain
    }

    fun readWhole(value: Any?): Any? = readIntegral(value, 31)

    fun readWide(value: Any?): Any? = readIntegral(value, 63)

    private fun readIntegral(value: Any?, bits: Int): Any? = decoding {
        val plain = untag(value)
        if (plain != null && integral(plain).bitLength() > bits) {
            throw GLDbException(
                if (bits == 31) "Expected an integer between -2147483648 and 2147483647, got $plain" else "$plain does not fit 64 bits")
        }
        plain
    }

    fun readOid(value: Any?): Any? = read("\$glOid", value)

    fun readDate(value: Any?): Any? = read("\$glDate", value)

    fun readDecimal(value: Any?): Any? = readDecimalOf(decoding { untag(value) })

    private fun readDecimalOf(value: Any?): Any? = when {
        value is Double && value.isFinite() -> BigDecimal(value.toString()).stripTrailingZeros().toPlainString()
        value is Int || value is Long -> value.toString()
        else -> read("\$glDecimal", value)
    }

    fun readDay(value: Any?): Any? {
        val date = read("\$glDate", value) ?: return null
        if (date.length < 10) throw GLDbException.decode("Expected a date in the stored document, got $date")
        if (!midnight.matches(date)) throw GLDbException.decode("Expected a date at midnight UTC, got $date")
        return date.substring(0, 10)
    }

    /** Reads one field of a stored document: a value of the wrong type is reported with the field. */
    inline fun <T> field(path: String, value: Any?, read: () -> T): T {
        try {
            return read()
        } catch (error: ClassCastException) {
            throw GLDbException.decode(
                "$path is a ${value?.javaClass?.simpleName ?: "null"} in the stored document, which is not the type it declares", error)
        } catch (error: RuntimeException) {
            throw GLDbException.decode("$path: ${error.message}", error)
        }
    }

    private fun tag(tag: String, value: Any?): Map<String, Any?>? = value?.let { mapOf(tag to it) }

    private fun read(tag: String, value: Any?): String? {
        if (value == null) return null
        if (value is Map<*, *> && value.size == 1) {
            val content = value[tag]
            if (content is String) return content
        }
        throw GLDbException.decode("Expected {\"$tag\": string} in the stored document, got $value")
    }
}
''';

String typeScriptStoreRuntime = r'''
export enum GLDbErrorKind {
  INVALID_ARGUMENT = 'INVALID_ARGUMENT',
  DECODE = 'DECODE',
  DUPLICATE_KEY = 'DUPLICATE_KEY',
  DATABASE = 'DATABASE',
}

/** A refusal or a failure of the data layer; `kind` says which. `written` holds the ids a failed insertMany had already written, `cause` the error of the driver. */
export class GLDbException extends Error {
  constructor(message: string, readonly written: unknown[] = [], readonly kind: GLDbErrorKind = GLDbErrorKind.INVALID_ARGUMENT, readonly cause?: unknown) {
    super(message);
    this.name = 'GLDbException';
  }

  static decode(message: string): GLDbException {
    return new GLDbException(message, [], GLDbErrorKind.DECODE);
  }
}

function tag(name: string, value: unknown): Record<string, unknown> | null {
  return value === null || value === undefined ? null : { [name]: value };
}

function fitsDecimal128(text: string): boolean {
  const match = /^[+-]?(\d*)(?:\.(\d*))?(?:[eE]([+-]?\d+))?$/.exec(text);
  if (!match) return false;
  const fraction = match[2] ?? '';
  const digits = (match[1] + fraction).replace(/^0+/, '');
  const exponent = Number(match[3] ?? '0');
  const lastDigit = exponent - fraction.length;
  return digits.length <= 34 && Number.isFinite(lastDigit) && lastDigit >= -6176 && lastDigit <= 6111;
}

function inCalendar(parts: RegExpExecArray): boolean {
  const [year, month, day] = [Number(parts[1]), Number(parts[2]), Number(parts[3])];
  if (year < 1 || month < 1 || month > 12 || day < 1) return false;
  const leap = year % 4 === 0 && (year % 100 !== 0 || year % 400 === 0);
  const lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
  return day <= lengths[month - 1];
}

function inRange(parts: RegExpExecArray): boolean {
  const first = parts[1] === '0001' && parts[2] === '01' && parts[3] === '01';
  const last = parts[1] === '9999' && parts[2] === '12' && parts[3] === '31';
  if (!first && !last) {
    return true;
  }
  const sign = parts[8].startsWith('-') ? -1 : 1;
  const offset = parts[9] === undefined ? 0 : sign * (Number(parts[9]) * 60 + Number(parts[10]));
  const utcMinutes = Number(parts[4]) * 60 + Number(parts[5]) - offset;
  return first ? utcMinutes >= 0 : utcMinutes < 1440;
}

function inClock(parts: RegExpExecArray): boolean {
  if (Number(parts[4]) > 23 || Number(parts[5]) > 59 || Number(parts[6]) > 59) return false;
  return parts[9] === undefined || (Number(parts[9]) <= 23 && Number(parts[10]) <= 59);
}

function nonFinite(value: number): string {
  return Number.isNaN(value) ? 'NaN' : value < 0 ? '-Infinity' : 'Infinity';
}

function plainNumber(value: number): string {
  const text = String(value);
  const exponent = /^(-?)(\d)(?:\.(\d+))?e([+-]\d+)$/.exec(text);
  if (!exponent) return text;
  const digits = exponent[2] + (exponent[3] ?? '');
  const point = 1 + Number(exponent[4]);
  if (point <= 0) return `${exponent[1]}0.${'0'.repeat(-point)}${digits}`;
  return `${exponent[1]}${digits.padEnd(point, '0')}${digits.length > point ? '.' + digits.slice(point) : ''}`;
}

function unwrapNumber(value: unknown, path?: string): unknown {
  if (value !== null && typeof value === 'object' && !Array.isArray(value) && Object.keys(value as object).length === 1) {
    const [name, content] = Object.entries(value as Record<string, unknown>)[0];
    if (typeof content === 'string' && (name === '$glInt' || name === '$glLong' || name === '$glDouble')) {
      const number = Number(content);
      if (content.trim() === '' || Number.isNaN(number)) {
        throw GLDbException.decode(`${path ? path + ': ' : ''}Expected a number in {"${name}": ...}, got "${content}"`);
      }
      return number;
    }
  }
  return value;
}

function readInteger(value: unknown, path?: string): unknown {
  const plain = unwrapNumber(value, path);
  if (typeof plain === 'number' && !Number.isInteger(plain)) {
    throw GLDbException.decode(`${path ? path + ': ' : ''}Expected an integer, got ${plain}`);
  }
  return plain;
}

function read(name: string, value: unknown, path?: string): string | null {
  if (value === null || value === undefined) return null;
  if (typeof value === 'object' && !Array.isArray(value) && Object.keys(value as object).length === 1) {
    const content = (value as Record<string, unknown>)[name];
    if (typeof content === 'string') return content;
  }
  throw GLDbException.decode(`${path ? path + ': ' : ''}Expected {"${name}": string} in the stored document, got ${JSON.stringify(value)}`);
}

export const GLStore = {
  flat: (map: Record<string, unknown>): Record<string, unknown> => {
    const out: Record<string, unknown> = {};
    for (const [key, value] of Object.entries(map)) {
      if (!key.startsWith('.columns.')) {
        out[key] = value;
      } else if (value !== null && typeof value === 'object') {
        const prefix = key.substring(9);
        for (const [inner, innerValue] of Object.entries(value as Record<string, unknown>)) out[prefix + inner] = innerValue;
      }
    }
    return out;
  },
  columns: (map: Record<string, any>, prefix: string): Record<string, any> => {
    const out: Record<string, any> = {};
    for (const [key, value] of Object.entries(map)) {
      if (key.startsWith(prefix)) out[key.substring(prefix.length)] = value;
    }
    return out;
  },
  hasPrefix: (map: Record<string, any>, prefix: string): boolean => Object.keys(map).some((key) => key.startsWith(prefix)),
  columnsOrNull: (map: Record<string, any>, prefix: string): Record<string, any> | null => {
    const found = GLStore.columns(map, prefix);
    return Object.values(found).some((value) => value !== null && value !== undefined) ? found : null;
  },
  oid: (value: unknown) => {
    if (value != null && !(typeof value === 'string' && /^[0-9a-fA-F]{24}$/.test(value))) {
      throw new GLDbException(`Expected an id of 24 hexadecimal digits, got "${value}"`);
    }
    return tag('$glOid', value);
  },
  date: (value: unknown) => {
    const parts = typeof value === 'string' ? /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(\.\d{1,3})?(Z|[+-](\d{2}):(\d{2}))$/.exec(value) : null;
    if (value != null && !(parts && inCalendar(parts) && inClock(parts) && inRange(parts))) {
      if (parts) throw new GLDbException(`"${value}" is not a date in the calendar from 0001 to 9999 in UTC`);
      throw new GLDbException(typeof value === 'string' && /^\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}:\d{2}(\.\d+)?([Zz]|[+-]\d{2}:\d{2})$/.test(value)
        ? (/[tz]/.test(value) ? `A date is written with T and Z in upper case, got "${value}"` : `A date holds milliseconds at most, got "${value}"`)
        : `Expected a date as RFC 3339 with an offset (Z or +hh:mm), got "${value}"`);
    }
    return tag('$glDate', value);
  },
  decimal: (value: unknown) => {
    if (value != null && !(typeof value === 'string' && /^[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?$/.test(value))) {
      throw new GLDbException(`Expected a decimal number, got "${value}"`);
    }
    if (value != null && !fitsDecimal128(value as string)) {
      throw new GLDbException(`"${value}" does not fit a 128-bit decimal (34 digits)`);
    }
    return tag('$glDecimal', value);
  },
  day: (value: unknown) => {
    const parts = typeof value === 'string' ? /^(\d{4})-(\d{2})-(\d{2})$/.exec(value) : null;
    if (value != null && !(parts && inCalendar(parts))) throw new GLDbException(`Expected a date as YYYY-MM-DD, got "${value}"`);
    return tag('$glDate', value === null || value === undefined ? value : `${value}T00:00:00Z`);
  },
  real: (value: unknown): unknown => {
    if (value === null || value === undefined) {
      return value;
    }
    if (typeof value !== 'number') {
      throw new GLDbException(`Expected a number, got ${value}`);
    }
    if (!Number.isFinite(value)) {
      throw new GLDbException(`${nonFinite(value)} is not a Float`);
    }
    return tag('$glDouble', String(value));
  },
  whole: (value: unknown): unknown => {
    if (value === null || value === undefined) {
      return value;
    }
    if (typeof value !== 'number' || !Number.isInteger(value)) {
      throw new GLDbException(`Expected an integer, got ${typeof value === 'string' ? JSON.stringify(value) : value}`);
    }
    if (value < -2147483648 || value > 2147483647) {
      throw new GLDbException(`Expected an integer between -2147483648 and 2147483647, got ${value}`);
    }
    return tag('$glInt', String(value));
  },
  wide: (value: unknown): unknown => {
    if (value === null || value === undefined) return value;
    if (typeof value !== 'number' || !Number.isInteger(value)) throw new GLDbException(`Expected an integer, got ${typeof value === 'string' ? JSON.stringify(value) : value}`);
    if (!Number.isSafeInteger(value)) throw new GLDbException(`${value} is beyond 2^53 and would lose digits`);
    return tag('$glLong', String(value));
  },
  readWide: (value: unknown, path?: string): unknown => {
    const plain = readInteger(value, path);
    if (typeof plain === 'number' && !Number.isSafeInteger(plain)) {
      const shown = value !== null && typeof value === 'object' ? Object.values(value as Record<string, unknown>)[0] : plain;
      throw GLDbException.decode(`${path ? path + ': ' : ''}${shown} is beyond 2^53 and cannot be read exactly in TypeScript`);
    }
    return plain;
  },
  readReal: (value: unknown, path?: string): unknown => {
    const plain = unwrapNumber(value, path);
    if (typeof plain === 'number' && !Number.isFinite(plain)) {
      throw GLDbException.decode(`${path ? path + ': ' : ''}${nonFinite(plain)} is not a Float`);
    }
    return plain;
  },
  readWhole: (value: unknown, path?: string): unknown => {
    const plain = readInteger(value, path);
    if (typeof plain === 'number' && (plain < -2147483648 || plain > 2147483647)) {
      throw GLDbException.decode(`${path ? path + ': ' : ''}Expected an integer between -2147483648 and 2147483647, got ${plain}`);
    }
    return plain;
  },
  readOid: (value: unknown, path?: string): unknown => read('$glOid', value, path),
  readDate: (value: unknown, path?: string): unknown => read('$glDate', value, path),
  readDecimal: (value: unknown, path?: string): unknown => {
    value = unwrapNumber(value, path);
    if (typeof value === 'number' && Number.isFinite(value)) return plainNumber(value);
    return read('$glDecimal', value, path);
  },
  readDay: (value: unknown, path?: string): unknown => {
    const date = read('$glDate', value, path);
    if (date === null) return null;
    if (date.length < 10) throw GLDbException.decode(`${path ? path + ': ' : ''}Expected a date in the stored document, got ${date}`);
    if (!/^\d{4}-\d{2}-\d{2}T00:00:00(\.0+)?Z$/.test(date)) {
      throw GLDbException.decode(`${path ? path + ': ' : ''}Expected a date at midnight UTC, got ${date}`);
    }
    return date.substring(0, 10);
  },
};
''';

String pythonStoreRuntime = r'''
import decimal
import math
import re
from enum import Enum
from typing import Any, Dict, List, Optional


class GLDbErrorKind(str, Enum):
    INVALID_ARGUMENT = "INVALID_ARGUMENT"
    DECODE = "DECODE"
    DUPLICATE_KEY = "DUPLICATE_KEY"
    DATABASE = "DATABASE"


class GLDbException(ValueError):
    """A refusal or a failure of the data layer; `kind` says which. `written` holds the ids a failed insertMany had already
    written, and `cause` the error of the driver, when there is one."""

    def __init__(
        self,
        message: str,
        written: Optional[List[Any]] = None,
        kind: GLDbErrorKind = GLDbErrorKind.INVALID_ARGUMENT,
        cause: Optional[BaseException] = None,
    ) -> None:
        super().__init__(message)
        self.kind = kind
        self.written: List[Any] = written or []
        self.__cause__ = cause


def _decode(message: str) -> GLDbException:
    return GLDbException(message, kind=GLDbErrorKind.DECODE)


class GLStore:
    @staticmethod
    def flat(value: Dict[str, Any]) -> Dict[str, Any]:
        out: Dict[str, Any] = {}
        for key, item in value.items():
            if not key.startswith(".columns."):
                out[key] = item
            elif isinstance(item, dict):
                prefix = key[9:]
                for inner, inner_value in item.items():
                    out[prefix + inner] = inner_value
        return out

    @staticmethod
    def columns(value: Dict[str, Any], prefix: str) -> Dict[str, Any]:
        return {key[len(prefix):]: item for key, item in value.items() if key.startswith(prefix)}

    @staticmethod
    def has_prefix(value: Dict[str, Any], prefix: str) -> bool:
        return any(key.startswith(prefix) for key in value)

    @staticmethod
    def columns_or_null(value: Dict[str, Any], prefix: str) -> Optional[Dict[str, Any]]:
        found = GLStore.columns(value, prefix)
        return found if any(item is not None for item in found.values()) else None

    _OID_TEXT = re.compile(r"^[0-9a-fA-F]{24}$")
    _DATE_TEXT = re.compile(r"^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(\.\d{1,3})?(Z|[+-](\d{2}):(\d{2}))$")
    _DAY_TEXT = re.compile(r"^(\d{4})-(\d{2})-(\d{2})$")
    _DECIMAL_TEXT = re.compile(r"^[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?$")
    _TIME_TEXT = re.compile(r"^\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}:\d{2}(\.\d+)?([Zz]|[+-]\d{2}:\d{2})$")

    @staticmethod
    def oid(value: Any) -> Optional[Dict[str, Any]]:
        if value is not None and not (isinstance(value, str) and GLStore._OID_TEXT.match(value)):
            raise GLDbException(f'Expected an id of 24 hexadecimal digits, got "{value}"')
        return GLStore._tag("$glOid", value)

    @staticmethod
    def date(value: Any) -> Optional[Dict[str, Any]]:
        parts = GLStore._DATE_TEXT.match(value) if isinstance(value, str) else None
        if value is not None and not (parts and GLStore._in_calendar(parts) and GLStore._in_clock(parts) and GLStore._in_range(parts)):
            if parts:
                raise GLDbException(f'"{value}" is not a date in the calendar from 0001 to 9999 in UTC')
            if isinstance(value, str) and GLStore._TIME_TEXT.match(value):
                if "t" in value or "z" in value:
                    raise GLDbException(f'A date is written with T and Z in upper case, got "{value}"')
                raise GLDbException(f'A date holds milliseconds at most, got "{value}"')
            raise GLDbException(f'Expected a date as RFC 3339 with an offset (Z or +hh:mm), got "{value}"')
        return GLStore._tag("$glDate", value)

    @staticmethod
    def _in_calendar(parts: Any) -> bool:
        year, month, day = int(parts.group(1)), int(parts.group(2)), int(parts.group(3))
        if year < 1 or month < 1 or month > 12 or day < 1:
            return False
        leap = year % 4 == 0 and (year % 100 != 0 or year % 400 == 0)
        lengths = [31, 29 if leap else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return day <= lengths[month - 1]

    @staticmethod
    def _in_range(parts: Any) -> bool:
        first = parts.group(1, 2, 3) == ("0001", "01", "01")
        last = parts.group(1, 2, 3) == ("9999", "12", "31")
        if not first and not last:
            return True
        sign = -1 if parts.group(8).startswith("-") else 1
        offset = 0 if parts.group(9) is None else sign * (int(parts.group(9)) * 60 + int(parts.group(10)))
        utc_minutes = int(parts.group(4)) * 60 + int(parts.group(5)) - offset
        return utc_minutes >= 0 if first else utc_minutes < 1440

    @staticmethod
    def _in_clock(parts: Any) -> bool:
        if int(parts.group(4)) > 23 or int(parts.group(5)) > 59 or int(parts.group(6)) > 59:
            return False
        return parts.group(9) is None or (int(parts.group(9)) <= 23 and int(parts.group(10)) <= 59)

    @staticmethod
    def decimal(value: Any) -> Optional[Dict[str, Any]]:
        if value is not None and not (isinstance(value, str) and GLStore._DECIMAL_TEXT.match(value)):
            raise GLDbException(f'Expected a decimal number, got "{value}"')
        if value is not None and not GLStore._fits_decimal128(value):
            raise GLDbException(f'"{value}" does not fit a 128-bit decimal (34 digits)')
        return GLStore._tag("$glDecimal", value)

    _DECIMAL_PARTS = re.compile(r"^[+-]?(\d*)(?:\.(\d*))?(?:[eE]([+-]?\d+))?$")

    @staticmethod
    def _fits_decimal128(text: str) -> bool:
        match = GLStore._DECIMAL_PARTS.match(text)
        if match is None:
            return False
        fraction = match.group(2) or ""
        digits = ((match.group(1) or "") + fraction).lstrip("0")
        last_digit = int(match.group(3) or "0") - len(fraction)
        return len(digits) <= 34 and -6176 <= last_digit <= 6111

    @staticmethod
    def day(value: Any) -> Optional[Dict[str, Any]]:
        parts = GLStore._DAY_TEXT.match(value) if isinstance(value, str) else None
        if value is not None and not (parts and GLStore._in_calendar(parts)):
            raise GLDbException(f'Expected a date as YYYY-MM-DD, got "{value}"')
        return GLStore._tag("$glDate", None if value is None else f"{value}T00:00:00Z")

    @staticmethod
    def _non_finite(value: float) -> str:
        return "NaN" if math.isnan(value) else ("-Infinity" if value < 0 else "Infinity")

    @staticmethod
    def _finite(value: Any) -> float:
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            raise GLDbException(f"Expected a number, got {value!r}")
        try:
            number = float(value)
        except OverflowError:
            raise GLDbException(f"{value} does not fit a Float") from None
        if not math.isfinite(number):
            raise GLDbException(f"{GLStore._non_finite(number)} is not a Float")
        return number

    @staticmethod
    def _integral(value: Any) -> int:
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            raise GLDbException(f"Expected an integer, got {value!r}")
        if isinstance(value, float):
            if not (math.isfinite(value) and value == math.floor(value)):
                raise GLDbException(f"Expected an integer, got {value}")
            return int(value)
        return value

    @staticmethod
    def real(value: Any) -> Any:
        if value is None:
            return None
        return {"$glDouble": repr(GLStore._finite(value))}

    @staticmethod
    def whole(value: Any) -> Any:
        if value is None:
            return None
        number = GLStore._integral(value)
        if not -(2**31) <= number <= 2**31 - 1:
            raise GLDbException(f"Expected an integer between -2147483648 and 2147483647, got {value}")
        return {"$glInt": str(number)}

    @staticmethod
    def wide(value: Any) -> Any:
        if value is None:
            return None
        number = GLStore._integral(value)
        if not -(2**63) <= number <= 2**63 - 1:
            raise GLDbException(f"{value} does not fit 64 bits")
        return {"$glLong": str(number)}

    @staticmethod
    def _untag(value: Any) -> Any:
        if isinstance(value, dict) and len(value) == 1:
            (tag, text), = value.items()
            if tag in ("$glInt", "$glLong", "$glDouble") and isinstance(text, str):
                try:
                    return float(text) if tag == "$glDouble" else int(text)
                except ValueError:
                    raise GLDbException(f'Expected a number in {{"{tag}": ...}}, got {text!r}') from None
        return value

    @staticmethod
    def read_real(value: Any, path: Optional[str] = None) -> Any:
        try:
            plain = GLStore._untag(value)
            if plain is not None:
                GLStore._finite(plain)
            return plain
        except GLDbException as error:
            raise _decode(f"{path}: {error}" if path else str(error)) from None

    @staticmethod
    def read_whole(value: Any, path: Optional[str] = None) -> Any:
        return GLStore._read_integral(value, path, 31)

    @staticmethod
    def read_wide(value: Any, path: Optional[str] = None) -> Any:
        return GLStore._read_integral(value, path, 63)

    @staticmethod
    def _read_integral(value: Any, path: Optional[str], bits: int) -> Any:
        try:
            plain = GLStore._untag(value)
            if plain is not None:
                number = GLStore._integral(plain)
                if not -(2**bits) <= number <= 2**bits - 1:
                    raise GLDbException(
                        "Expected an integer between -2147483648 and 2147483647, got " + str(plain) if bits == 31
                        else f"{plain} does not fit 64 bits")
            return plain
        except GLDbException as error:
            raise _decode(f"{path}: {error}" if path else str(error)) from None

    @staticmethod
    def read_oid(value: Any, path: Optional[str] = None) -> Any:
        return GLStore._read("$glOid", value, path)

    @staticmethod
    def read_date(value: Any, path: Optional[str] = None) -> Any:
        return GLStore._read("$glDate", value, path)

    @staticmethod
    def read_decimal(value: Any, path: Optional[str] = None) -> Any:
        try:
            value = GLStore._untag(value)
        except GLDbException as error:
            raise _decode(f"{path}: {error}" if path else str(error)) from None
        if isinstance(value, float) and math.isfinite(value):
            plain = format(decimal.Decimal(repr(value)), "f")
            return plain.rstrip("0").rstrip(".") if "." in plain else plain
        if isinstance(value, int) and not isinstance(value, bool):
            return str(value)
        return GLStore._read("$glDecimal", value, path)

    @staticmethod
    def read_day(value: Any, path: Optional[str] = None) -> Any:
        date = GLStore._read("$glDate", value, path)
        if date is None:
            return None
        if len(date) < 10:
            raise _decode(f"{path + ': ' if path else ''}Expected a date in the stored document, got {date}")
        if not re.match(r"^\d{4}-\d{2}-\d{2}T00:00:00(\.0+)?Z$", date):
            raise _decode(f"{path + ': ' if path else ''}Expected a date at midnight UTC, got {date}")
        return date[:10]

    @staticmethod
    def _tag(tag: str, value: Any) -> Optional[Dict[str, Any]]:
        return None if value is None else {tag: value}

    @staticmethod
    def _read(tag: str, value: Any, path: Optional[str] = None) -> Optional[str]:
        if value is None:
            return None
        if isinstance(value, dict) and len(value) == 1 and isinstance(value.get(tag), str):
            return value[tag]
        raise _decode(f'{path + ": " if path else ""}Expected {{"{tag}": string}} in the stored document, got {value!r}')
''';

const swiftDbException = '''
public enum GLDbErrorKind: String, Sendable {
    case invalidArgument = "INVALID_ARGUMENT"
    case decode = "DECODE"
    case duplicateKey = "DUPLICATE_KEY"
    case database = "DATABASE"
}

public struct GLDbException: Error, Sendable, CustomStringConvertible {
    public let message: String
    public let kind: GLDbErrorKind

    public init(_ message: String, kind: GLDbErrorKind = .decode) {
        self.message = message
        self.kind = kind
    }

    public var description: String { message }
}

public typealias GraphLinkDecodeError = GLDbException
''';

String swiftStoreRuntime = r'''
public enum GLStore {
    public static func flat(_ map: [String: Any?]) -> [String: Any?] {
        var out: [String: Any?] = [:]
        for (key, value) in map {
            if !key.hasPrefix(".columns.") {
                out.updateValue(value, forKey: key)
            } else if let inner = glPresent(value) as? [String: Any?] {
                let prefix = String(key.dropFirst(9))
                for (innerKey, innerValue) in inner { out.updateValue(innerValue, forKey: prefix + innerKey) }
            }
        }
        return out
    }

    public static func columns(_ map: [String: Any?], _ prefix: String) -> [String: Any?] {
        var out: [String: Any?] = [:]
        for (key, value) in map where key.hasPrefix(prefix) {
            out.updateValue(value, forKey: String(key.dropFirst(prefix.count)))
        }
        return out
    }

    public static func columnsOrNull(_ map: [String: Any?], _ prefix: String) -> [String: Any?]? {
        let found = columns(map, prefix)
        return found.values.contains { glPresent($0) != nil } ? found : nil
    }

    private static let oidText = try! NSRegularExpression(pattern: "^[0-9a-fA-F]{24}$")
    private static let dateText = try! NSRegularExpression(
        pattern: "^(\\d{4})-(\\d{2})-(\\d{2})T(\\d{2}):(\\d{2}):(\\d{2})(\\.\\d{1,3})?(Z|[+-](\\d{2}):(\\d{2}))$")
    private static let timeText = try! NSRegularExpression(
        pattern: "^\\d{4}-\\d{2}-\\d{2}[Tt]\\d{2}:\\d{2}:\\d{2}(\\.\\d+)?([Zz]|[+-]\\d{2}:\\d{2})$")
    private static let dayText = try! NSRegularExpression(pattern: "^(\\d{4})-(\\d{2})-(\\d{2})$")
    private static let decimalText = try! NSRegularExpression(pattern: "^[+-]?(\\d+(\\.\\d*)?|\\.\\d+)([eE][+-]?\\d+)?$")
    private static let decimalParts = try! NSRegularExpression(pattern: "^[+-]?(\\d*)(?:\\.(\\d*))?(?:[eE]([+-]?\\d+))?$")
    private static let midnightText = try! NSRegularExpression(pattern: "^\\d{4}-\\d{2}-\\d{2}T00:00:00(\\.0+)?Z$")

    private static func groups(_ regex: NSRegularExpression, _ text: String) -> [String]? {
        let whole = NSRange(text.startIndex..., in: text)
        guard let found = regex.firstMatch(in: text, range: whole), found.range == whole else { return nil }
        return (0..<found.numberOfRanges).map { index in
            let range = found.range(at: index)
            return range.location == NSNotFound ? "" : String(text[Range(range, in: text)!])
        }
    }

    private static func inCalendar(_ parts: [String]) -> Bool {
        let year = Int(parts[1])!, month = Int(parts[2])!, day = Int(parts[3])!
        if year < 1 || month < 1 || month > 12 || day < 1 { return false }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return day <= lengths[month - 1]
    }

    private static func inRange(_ parts: [String]) -> Bool {
        let first = parts[1] == "0001" && parts[2] == "01" && parts[3] == "01"
        let last = parts[1] == "9999" && parts[2] == "12" && parts[3] == "31"
        if !first && !last { return true }
        let sign = parts[8].hasPrefix("-") ? -1 : 1
        let offset = parts[9].isEmpty ? 0 : sign * (Int(parts[9])! * 60 + Int(parts[10])!)
        let utcMinutes = Int(parts[4])! * 60 + Int(parts[5])! - offset
        return first ? utcMinutes >= 0 : utcMinutes < 1440
    }

    private static func inClock(_ parts: [String]) -> Bool {
        if Int(parts[4])! > 23 || Int(parts[5])! > 59 || Int(parts[6])! > 59 { return false }
        return parts[9].isEmpty || (Int(parts[9])! <= 23 && Int(parts[10])! <= 59)
    }

    private static func fitsDecimal128(_ text: String) -> Bool {
        guard let parts = groups(decimalParts, text) else { return false }
        let fraction = parts[2]
        let digits = (parts[1] + fraction).drop { $0 == "0" }
        let exponent = parts[3].isEmpty ? 0 : Int(parts[3])
        guard digits.count <= 34, let exponent = exponent else { return false }
        let lastDigit = exponent - fraction.count
        return lastDigit >= -6176 && lastDigit <= 6111
    }

    private static func refuse(_ message: String) -> GLDbException {
        GLDbException(message, kind: .invalidArgument)
    }

    public static func oid(_ value: Any??) throws -> [String: Any?]? {
        if let present = glPresent(value), !((present as? String).map { groups(oidText, $0) != nil } ?? false) {
            throw refuse("Expected an id of 24 hexadecimal digits, got \"\(present)\"")
        }
        return tag("$glOid", value)
    }

    public static func date(_ value: Any??) throws -> [String: Any?]? {
        if let present = glPresent(value) {
            let text = present as? String
            let parts = text.flatMap { groups(dateText, $0) }
            if !(parts.map { inCalendar($0) && inClock($0) && inRange($0) } ?? false) {
                if parts != nil { throw refuse("\"\(present)\" is not a date in the calendar from 0001 to 9999 in UTC") }
                if let text = text, groups(timeText, text) != nil {
                    if text.contains("t") || text.contains("z") {
                        throw refuse("A date is written with T and Z in upper case, got \"\(text)\"")
                    }
                    throw refuse("A date holds milliseconds at most, got \"\(text)\"")
                }
                throw refuse("Expected a date as RFC 3339 with an offset (Z or +hh:mm), got \"\(present)\"")
            }
        }
        return tag("$glDate", value)
    }

    public static func decimal(_ value: Any??) throws -> [String: Any?]? {
        if let present = glPresent(value) {
            guard let text = present as? String, groups(decimalText, text) != nil else {
                throw refuse("Expected a decimal number, got \"\(present)\"")
            }
            if !fitsDecimal128(text) { throw refuse("\"\(text)\" does not fit a 128-bit decimal (34 digits)") }
        }
        return tag("$glDecimal", value)
    }

    public static func day(_ value: Any??) throws -> [String: Any?]? {
        guard let present = glPresent(value) else { return nil }
        guard let text = present as? String, let parts = groups(dayText, text), inCalendar(parts) else {
            throw refuse("Expected a date as YYYY-MM-DD, got \"\(present)\"")
        }
        return ["$glDate": "\(text)T00:00:00Z"]
    }

    private static func integral(_ present: Any) throws -> Int {
        if let number = present as? Int { return number }
        if let number = present as? Int64 { return Int(number) }
        if let number = present as? Int32 { return Int(number) }
        if let number = present as? UInt64 {
            guard number <= UInt64(Int.max) else { throw refuse("\(number) does not fit 64 bits") }
            return Int(number)
        }
        if let number = present as? Double, number.isFinite, number == number.rounded(), abs(number) < 9.2e18 { return Int(number) }
        throw refuse("Expected an integer, got \(present is String ? "\"\(present)\"" : "\(present)")")
    }

    public static func real(_ value: Any??) throws -> Any? {
        guard let present = glPresent(value) else { return nil }
        guard let number = (present as? Double) ?? (present as? Float).map(Double.init) ?? (present as? Int).map(Double.init) else {
            throw refuse("Expected a number, got \(present)")
        }
        guard number.isFinite else { throw refuse("\(nonFinite(number)) is not a Float") }
        return ["$glDouble": "\(number)"]
    }

    private static func nonFinite(_ number: Double) -> String { number.isNaN ? "NaN" : (number < 0 ? "-Infinity" : "Infinity") }

    public static func whole(_ value: Any??) throws -> Any? {
        guard let present = glPresent(value) else { return nil }
        let number = try integral(present)
        guard number >= -2147483648 && number <= 2147483647 else {
            throw refuse("Expected an integer between -2147483648 and 2147483647, got \(present)")
        }
        return ["$glInt": "\(number)"]
    }

    public static func wide(_ value: Any??) throws -> Any? {
        guard let present = glPresent(value) else { return nil }
        return ["$glLong": "\(try integral(present))"]
    }

    public static func readReal(_ value: Any??) throws -> Any? {
        let plain = try readNumber(value)
        if let number = plain as? Double, !number.isFinite {
            throw GLDbException("\(nonFinite(number)) is not a Float")
        }
        return plain
    }

    public static func readWhole(_ value: Any??) throws -> Any? {
        let plain = try readNumber(value)
        if let present = plain, let number = (present as? Int) ?? (present as? Double).flatMap({ $0 == $0.rounded() && abs($0) < 9.2e18 ? Int($0) : nil }),
           number < -2147483648 || number > 2147483647 {
            throw GLDbException("Expected an integer between -2147483648 and 2147483647, got \(present)")
        }
        return plain
    }

    public static func readWide(_ value: Any??) throws -> Any? { try readNumber(value) }

    private static func readNumber(_ value: Any??) throws -> Any? {
        guard let present = glPresent(value) else { return nil }
        if let map = present as? [String: Any?], map.count == 1, let (name, content) = map.first,
           ["$glInt", "$glLong", "$glDouble"].contains(name), let text = glPresent(content) as? String {
            let number: Any? = name == "$glDouble" ? Double(text) : Int(text)
            guard let parsed = number else {
                throw GLDbException("Expected a number in {\"\(name)\": ...}, got \"\(text)\"")
            }
            return parsed
        }
        return present
    }

    public static func readOid(_ value: Any??) throws -> Any? { try read("$glOid", value) }

    public static func readDate(_ value: Any??) throws -> Any? { try read("$glDate", value) }

    public static func readDecimal(_ value: Any??) throws -> Any? {
        let value = try readNumber(value)
        if let present = glPresent(value), !(present is Bool) {
            if let number = present as? Int { return "\(number)" }
            if let number = present as? Double, number.isFinite { return Decimal(string: "\(number)")?.description }
        }
        return try read("$glDecimal", value)
    }

    public static func readDay(_ value: Any??) throws -> Any? {
        guard let date = try read("$glDate", value) else { return nil }
        guard date.count >= 10 else { throw GLDbException("Expected a date in the stored document, got \(date)") }
        guard groups(midnightText, date) != nil else { throw GLDbException("Expected a date at midnight UTC, got \(date)") }
        return String(date.prefix(10))
    }

    private static func tag(_ name: String, _ value: Any??) -> [String: Any?]? {
        glPresent(value).map { [name: $0] }
    }

    private static func read(_ name: String, _ value: Any??) throws -> String? {
        guard let present = glPresent(value) else { return nil }
        if let map = present as? [String: Any?], map.count == 1, let content = glPresent(map[name]) as? String {
            return content
        }
        throw GLDbException("Expected {\"\(name)\": string} in the stored document, got \(present)")
    }
}
''';

String goStoreRuntime = r'''
type GLDbErrorKind string

const (
	GLDbInvalidArgument GLDbErrorKind = "INVALID_ARGUMENT"
	GLDbDecode          GLDbErrorKind = "DECODE"
	GLDbDuplicateKey    GLDbErrorKind = "DUPLICATE_KEY"
	GLDbDatabase        GLDbErrorKind = "DATABASE"
)

// GLDbError is a refusal or a failure of the data layer; Kind says which. Written holds the ids a failed insertMany had
// already written, and Cause the error it comes from (see through it with As and Is).
type GLDbError struct {
	Kind    GLDbErrorKind
	Message string
	Written []any
	Cause   error
}

func (e *GLDbError) Error() string { return e.Message }

func (e *GLDbError) Unwrap() error { return e.Cause }

func glInvalid(format string, args ...any) error {
	return &GLDbError{Kind: GLDbInvalidArgument, Message: fmt.Sprintf(format, args...)}
}

func glDecode(format string, args ...any) error {
	return &GLDbError{Kind: GLDbDecode, Message: fmt.Sprintf(format, args...)}
}

// glDecodeErr is err as a decode error, the same message with err as its cause.
func glDecodeErr(err error) error {
	if err == nil {
		return nil
	}
	return &GLDbError{Kind: GLDbDecode, Message: err.Error(), Cause: err}
}

func glInvalidErr(err error) error {
	if err == nil {
		return nil
	}
	return &GLDbError{Kind: GLDbInvalidArgument, Message: err.Error(), Cause: err}
}

func glStoreFieldError(owner, key string, err error) error {
	return glDecodeErr(glFieldError(owner, key, err))
}

func GLStoreSetColumns(m *JsonObject, prefix string, value any) {
	object, ok := value.(JsonObject)
	if !ok {
		return
	}
	for _, key := range object.Keys() {
		m.Set(prefix+key, object.Get(key))
	}
}

func GLStoreColumns(m map[string]any, prefix string) any {
	found := map[string]any{}
	for key, value := range m {
		if strings.HasPrefix(key, prefix) {
			found[key[len(prefix):]] = value
		}
	}
	return found
}

func GLStoreColumnsOrNull(m map[string]any, prefix string) any {
	found := GLStoreColumns(m, prefix).(map[string]any)
	for _, value := range found {
		if value != nil {
			return found
		}
	}
	return nil
}

var glOidText = regexp.MustCompile(`^[0-9a-fA-F]{24}$`)
var glDateText = regexp.MustCompile(`^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(\.\d{1,3})?(Z|[+-](\d{2}):(\d{2}))$`)
var glDayText = regexp.MustCompile(`^(\d{4})-(\d{2})-(\d{2})$`)
var glMidnightText = regexp.MustCompile(`^\d{4}-\d{2}-\d{2}T00:00:00(\.0+)?Z$`)
var glDecimalText = regexp.MustCompile(`^[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?$`)
var glDecimalParts = regexp.MustCompile(`^[+-]?(\d*)(?:\.(\d*))?(?:[eE]([+-]?\d+))?$`)

func glFitsDecimal128(text string) bool {
	match := glDecimalParts.FindStringSubmatch(text)
	if match == nil {
		return false
	}
	digits := strings.TrimLeft(match[1]+match[2], "0")
	exponent := int64(0)
	if match[3] != "" {
		parsed, err := strconv.ParseInt(match[3], 10, 64)
		if err != nil {
			return false
		}
		exponent = parsed
	}
	lastDigit := exponent - int64(len(match[2]))
	return len(digits) <= 34 && lastDigit >= -6176 && lastDigit <= 6111
}

func glInCalendar(parts []string) bool {
	year, _ := strconv.Atoi(parts[1])
	month, _ := strconv.Atoi(parts[2])
	day, _ := strconv.Atoi(parts[3])
	if year < 1 || month < 1 || month > 12 || day < 1 {
		return false
	}
	leap := year%4 == 0 && (year%100 != 0 || year%400 == 0)
	lengths := []int{31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31}
	if leap {
		lengths[1] = 29
	}
	return day <= lengths[month-1]
}

func glInRange(parts []string) bool {
	first := parts[1] == "0001" && parts[2] == "01" && parts[3] == "01"
	last := parts[1] == "9999" && parts[2] == "12" && parts[3] == "31"
	if !first && !last {
		return true
	}
	offset := 0
	if parts[9] != "" {
		hours, _ := strconv.Atoi(parts[9])
		minutes, _ := strconv.Atoi(parts[10])
		offset = hours*60 + minutes
		if strings.HasPrefix(parts[8], "-") {
			offset = -offset
		}
	}
	hour, _ := strconv.Atoi(parts[4])
	minute, _ := strconv.Atoi(parts[5])
	utcMinutes := hour*60 + minute - offset
	if first {
		return utcMinutes >= 0
	}
	return utcMinutes < 1440
}

func glInClock(parts []string) bool {
	hour, _ := strconv.Atoi(parts[4])
	minute, _ := strconv.Atoi(parts[5])
	second, _ := strconv.Atoi(parts[6])
	if hour > 23 || minute > 59 || second > 59 {
		return false
	}
	if parts[9] == "" {
		return true
	}
	offsetHour, _ := strconv.Atoi(parts[9])
	offsetMinute, _ := strconv.Atoi(parts[10])
	return offsetHour <= 23 && offsetMinute <= 59
}
var glTimeText = regexp.MustCompile(`^\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}:\d{2}(\.\d+)?([Zz]|[+-]\d{2}:\d{2})$`)

func GLStoreOid(value any) (any, error) {
	if value != nil {
		if text, ok := value.(string); !ok || !glOidText.MatchString(text) {
			return nil, glInvalid("expected an id of 24 hexadecimal digits, got %q", value)
		}
	}
	return glTagValue("$glOid", value)
}

func GLStoreDate(value any) (any, error) {
	if value != nil {
		text, ok := value.(string)
		var parts []string
		if ok {
			parts = glDateText.FindStringSubmatch(text)
		}
		if parts == nil || !glInCalendar(parts) || !glInClock(parts) || !glInRange(parts) {
			if parts != nil {
				return nil, glInvalid("%q is not a date in the calendar from 0001 to 9999 in UTC", text)
			}
			if ok && glTimeText.MatchString(text) {
				if strings.ContainsAny(text, "tz") {
					return nil, glInvalid("a date is written with T and Z in upper case, got %q", text)
				}
				return nil, glInvalid("a date holds milliseconds at most, got %q", text)
			}
			return nil, glInvalid("expected a date as RFC 3339 with an offset (Z or +hh:mm), got %q", value)
		}
	}
	return glTagValue("$glDate", value)
}

func GLStoreDecimal(value any) (any, error) {
	if value != nil {
		if text, ok := value.(string); !ok || !glDecimalText.MatchString(text) {
			return nil, glInvalid("expected a decimal number, got %q", value)
		}
		if !glFitsDecimal128(value.(string)) {
			return nil, glInvalid("%q does not fit a 128-bit decimal (34 digits)", value)
		}
	}
	return glTagValue("$glDecimal", value)
}

func GLStoreDay(value any) (any, error) {
	if value == nil {
		return nil, nil
	}
	date, ok := value.(string)
	if !ok {
		return nil, glInvalid("expected a date string, got %T", value)
	}
	if parts := glDayText.FindStringSubmatch(date); parts == nil || !glInCalendar(parts) {
		return nil, glInvalid("expected a date as YYYY-MM-DD, got %q", date)
	}
	return glTagValue("$glDate", date+"T00:00:00Z")
}

func glNonFinite(value float64) string {
	if math.IsNaN(value) {
		return "NaN"
	}
	if value < 0 {
		return "-Infinity"
	}
	return "Infinity"
}

func glFinite(value any) (float64, error) {
	if text, ok := value.(interface{ String() string }); ok && reflect.ValueOf(value).Kind() == reflect.String {
		parsed, err := strconv.ParseFloat(text.String(), 64)
		if err != nil {
			return 0, glInvalid("expected a number, got %v", glShown(value))
		}
		value = parsed
	}
	reflected := reflect.ValueOf(value)
	var number float64
	switch reflected.Kind() {
	case reflect.Float32, reflect.Float64:
		number = reflected.Float()
	case reflect.Int, reflect.Int8, reflect.Int16, reflect.Int32, reflect.Int64:
		number = float64(reflected.Int())
	case reflect.Uint, reflect.Uint8, reflect.Uint16, reflect.Uint32, reflect.Uint64:
		number = float64(reflected.Uint())
	default:
		return 0, glInvalid("expected a number, got %v", glShown(value))
	}
	if math.IsNaN(number) || math.IsInf(number, 0) {
		return 0, glInvalid("%s is not a Float", glNonFinite(number))
	}
	return number, nil
}

func glShown(value any) any {
	if text, ok := value.(string); ok {
		return strconv.Quote(text)
	}
	return value
}

func glIntegral(value any) (*big.Int, error) {
	if number, ok := value.(*big.Int); ok && number != nil {
		return number, nil
	}
	if text, ok := value.(interface{ String() string }); ok && reflect.ValueOf(value).Kind() == reflect.String {
		if number, ok := new(big.Int).SetString(text.String(), 10); ok {
			return number, nil
		}
		if parsed, err := strconv.ParseFloat(text.String(), 64); err == nil {
			value = parsed
		}
	}
	reflected := reflect.ValueOf(value)
	switch reflected.Kind() {
	case reflect.Int, reflect.Int8, reflect.Int16, reflect.Int32, reflect.Int64:
		return big.NewInt(reflected.Int()), nil
	case reflect.Uint, reflect.Uint8, reflect.Uint16, reflect.Uint32, reflect.Uint64:
		return new(big.Int).SetUint64(reflected.Uint()), nil
	case reflect.Float32, reflect.Float64:
		number := reflected.Float()
		if math.IsNaN(number) || math.IsInf(number, 0) || number != math.Trunc(number) {
			return nil, glInvalid("expected an integer, got %v", number)
		}
		integer, _ := new(big.Float).SetFloat64(number).Int(nil)
		return integer, nil
	}
	return nil, glInvalid("expected an integer, got %v", glShown(value))
}

func GLStoreReal(value any) (any, error) {
	if value == nil {
		return nil, nil
	}
	number, err := glFinite(value)
	if err != nil {
		return nil, err
	}
	return glTagValue("$glDouble", strconv.FormatFloat(number, 'g', -1, 64))
}

func GLStoreWhole(value any) (any, error) {
	if value == nil {
		return nil, nil
	}
	number, err := glIntegral(value)
	if err != nil {
		return nil, err
	}
	if !number.IsInt64() || number.Int64() < math.MinInt32 || number.Int64() > math.MaxInt32 {
		return nil, glInvalid("expected an integer between -2147483648 and 2147483647, got %v", value)
	}
	return glTagValue("$glInt", number.String())
}

func GLStoreWide(value any) (any, error) {
	if value == nil {
		return nil, nil
	}
	number, err := glIntegral(value)
	if err != nil {
		return nil, err
	}
	if !number.IsInt64() {
		return nil, glInvalid("%v does not fit 64 bits", value)
	}
	return glTagValue("$glLong", number.String())
}

func glUntagNumber(value any) (any, error) {
	if m, ok := value.(map[string]any); ok && len(m) == 1 {
		for tag, content := range m {
			text, isText := content.(string)
			if !isText || (tag != "$glInt" && tag != "$glLong" && tag != "$glDouble") {
				break
			}
			if tag == "$glDouble" {
				number, err := strconv.ParseFloat(text, 64)
				if err != nil {
					return nil, glDecode("expected a number in {%q: ...}, got %q", tag, text)
				}
				return number, nil
			}
			number, err := strconv.ParseInt(text, 10, 64)
			if err != nil {
				return nil, glDecode("expected a number in {%q: ...}, got %q", tag, text)
			}
			return number, nil
		}
	}
	return value, nil
}

func GLStoreReadReal(value any) (any, error) {
	plain, err := glUntagNumber(value)
	if err != nil || plain == nil {
		return plain, err
	}
	if _, err := glFinite(plain); err != nil {
		return nil, glDecodeErr(err)
	}
	return plain, nil
}

func glReadIntegral(value any, bits int) (any, error) {
	plain, err := glUntagNumber(value)
	if err != nil || plain == nil {
		return plain, err
	}
	number, err := glIntegral(plain)
	if err != nil {
		return nil, glDecodeErr(err)
	}
	limit := new(big.Int).Lsh(big.NewInt(1), uint(bits))
	if number.Cmp(limit) >= 0 || number.Cmp(new(big.Int).Neg(limit)) < 0 {
		if bits == 31 {
			return nil, glDecode("expected an integer between -2147483648 and 2147483647, got %v", plain)
		}
		return nil, glDecode("%v does not fit 64 bits", plain)
	}
	return plain, nil
}

func GLStoreReadWhole(value any) (any, error) { return glReadIntegral(value, 31) }

func GLStoreReadWide(value any) (any, error) { return glReadIntegral(value, 63) }

func GLStoreReadOid(value any) (any, error) { return glUntagValue("$glOid", value) }

func GLStoreReadDate(value any) (any, error) { return glUntagValue("$glDate", value) }

func GLStoreReadDecimal(value any) (any, error) {
	value, err := glUntagNumber(value)
	if err != nil {
		return nil, err
	}
	switch number := value.(type) {
	case float64:
		if !math.IsNaN(number) && !math.IsInf(number, 0) {
			return strconv.FormatFloat(number, 'f', -1, 64), nil
		}
	case float32:
		if !math.IsNaN(float64(number)) && !math.IsInf(float64(number), 0) {
			return strconv.FormatFloat(float64(number), 'f', -1, 32), nil
		}
	case int:
		return strconv.FormatInt(int64(number), 10), nil
	case int32:
		return strconv.FormatInt(int64(number), 10), nil
	case int64:
		return strconv.FormatInt(number, 10), nil
	case interface{ String() string }:
		if reflect.ValueOf(value).Kind() == reflect.String {
			if parsed, err := strconv.ParseFloat(number.String(), 64); err == nil && !math.IsInf(parsed, 0) {
				return strconv.FormatFloat(parsed, 'f', -1, 64), nil
			}
		}
	}
	return glUntagValue("$glDecimal", value)
}

func GLStoreReadDay(value any) (any, error) {
	date, err := glUntagValue("$glDate", value)
	if err != nil || date == nil {
		return nil, err
	}
	text := date.(string)
	if len(text) < 10 {
		return nil, glDecode("expected a date in the stored document, got %q", text)
	}
	if !glMidnightText.MatchString(text) {
		return nil, glDecode("expected a date at midnight UTC, got %q", text)
	}
	return text[:10], nil
}

func glTagValue(tag string, value any) (any, error) {
	if value == nil {
		return nil, nil
	}
	return map[string]any{tag: value}, nil
}

func glUntagValue(tag string, value any) (any, error) {
	if value == nil {
		return nil, nil
	}
	if m, ok := value.(map[string]any); ok && len(m) == 1 {
		if content, ok := m[tag].(string); ok {
			return content, nil
		}
	}
	return nil, glDecode("expected {%q: string} in the stored document, got %v", tag, value)
}

func glStoreWrite[T any](write func(any) (any, error), encode func(T) (any, error)) func(T) (any, error) {
	return func(v T) (any, error) {
		value, err := encode(v)
		if err != nil {
			return nil, err
		}
		return write(value)
	}
}

func glStoreRead[T any](read func(any) (any, error), decode func(any) (T, error)) func(any) (T, error) {
	return func(v any) (T, error) {
		value, err := read(v)
		if err != nil {
			var zero T
			return zero, err
		}
		return decode(value)
	}
}

func glEncSelf[T any](v T) (any, error) { return v, nil }

func glEncStoreEnum[T interface{ ToStore() (string, error) }](v T) (any, error) {
	s, err := v.ToStore()
	if err != nil {
		return nil, err
	}
	return s, nil
}

func glEncStore[T interface{ ToStore() (JsonObject, error) }](v T) (any, error) {
	if any(v) == nil {
		return nil, nil
	}
	m, err := v.ToStore()
	if err != nil {
		return nil, err
	}
	return m, nil
}
''';

/// The value checks of the Python client, raising the data layer's error: a stored value of the wrong type is a decode error.
final tsStoreJsonChecks = "import { GLDbException } from './graph-link-store.js';\n\n${_replaced(tsJsonChecks, 'throw new TypeError(`\${path}: expected \${expected}, got \${describe(value)}`);', 'throw GLDbException.decode(`\${path}: expected \${expected}, got \${describe(value)}`);')}";

final pythonStoreJsonChecks = _replaced(
  _replaced(
    pythonJsonChecks,
    'from typing import Any, Dict, List\n',
    'from typing import Any, Dict, List\n\nfrom .graph_link_store import GLDbErrorKind, GLDbException\n',
  ),
  'raise TypeError(f"{path}: expected {expected}, got {_describe(value)}")',
  'raise GLDbException(f"{path}: expected {expected}, got {_describe(value)}", kind=GLDbErrorKind.DECODE)',
);

String _replaced(String text, String from, String to) {
  if (!text.contains(from)) throw StateError('The Python JSON checks changed: "$from" is gone');
  return text.replaceFirst(from, to);
}

String javaDbException = r'''
import java.util.ArrayList;
import java.util.List;

/**
 * A refusal or a failure of the data layer; {@link #getKind()} says which. {@code written} holds the ids a failed
 * insertMany had already written, and the cause is the error of the driver, when there is one.
 */
public class GLDbException extends IllegalArgumentException {
    private final List<Object> written;
    private final GLDbErrorKind kind;

    public GLDbException(String message) {
        this(message, new ArrayList<>(), GLDbErrorKind.INVALID_ARGUMENT, null);
    }

    public GLDbException(String message, List<Object> written) {
        this(message, written, GLDbErrorKind.INVALID_ARGUMENT, null);
    }

    public GLDbException(String message, GLDbErrorKind kind, Throwable cause) {
        this(message, new ArrayList<>(), kind, cause);
    }

    public GLDbException(String message, List<Object> written, GLDbErrorKind kind, Throwable cause) {
        super(message, cause);
        this.written = written;
        this.kind = kind;
    }

    public static GLDbException decode(String message, Throwable cause) {
        return new GLDbException(message, GLDbErrorKind.DECODE, cause);
    }

    public static GLDbException decode(String message) {
        return decode(message, null);
    }

    public GLDbErrorKind getKind() {
        return kind;
    }

    public List<Object> getWritten() {
        return written;
    }
}
''';

const javaDbErrorKind = '''
public enum GLDbErrorKind {
    INVALID_ARGUMENT,
    DECODE,
    DUPLICATE_KEY,
    DATABASE
}
''';

String kotlinDbException = r'''
enum class GLDbErrorKind { INVALID_ARGUMENT, DECODE, DUPLICATE_KEY, DATABASE }

/**
 * A refusal or a failure of the data layer; [kind] says which. [written] holds the ids a failed insertMany had already
 * written, and the cause is the error of the driver, when there is one.
 */
open class GLDbException(
    message: String,
    val written: List<Any?> = emptyList(),
    val kind: GLDbErrorKind = GLDbErrorKind.INVALID_ARGUMENT,
    cause: Throwable? = null,
) : IllegalArgumentException(message, cause) {
    companion object {
        fun decode(message: String, cause: Throwable? = null): GLDbException = GLDbException(message, kind = GLDbErrorKind.DECODE, cause = cause)
    }
}
''';
