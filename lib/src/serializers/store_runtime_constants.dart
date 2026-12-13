/// The static runtime behind `toStore` / `fromStore`, one per language. Typed values travel as Extended JSON tags:
/// `{"$oid": hex}`, `{"$date": ISO-8601}` and `{"$numberDecimal": string}`. A null value is never tagged. Readers accept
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

  static Map<String, dynamic>? columnsOrNull(Map<String, dynamic> map, String prefix) {
    final found = columns(map, prefix);
    return found.values.any((value) => value != null) ? found : null;
  }

  static final _oidText = RegExp(r'^[0-9a-fA-F]{24}$');
  static final _dateText =
      RegExp(r'^(\d{4})-(\d{2})-(\d{2})[Tt](\d{2}):(\d{2}):(\d{2})(\.\d{1,3}0*)?([Zz]|[+-](\d{2}):(\d{2}))$');
  static final _dayText = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');
  static final _decimalText = RegExp(r'^[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?$');
  static final _timeText = RegExp(r'^\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}:\d{2}(\.\d+)?([Zz]|[+-]\d{2}:\d{2})$');

  static Map<String, dynamic>? oid(Object? value) {
    if (value != null && !(value is String && _oidText.hasMatch(value))) {
      throw GLDbException('Expected an id of 24 hexadecimal digits, got "$value"');
    }
    return _tag(r'$oid', value);
  }

  static Map<String, dynamic>? date(Object? value) {
    final parts = value is String ? _dateText.firstMatch(value) : null;
    if (value != null && !(parts != null && _inCalendar(parts, 3) && _inClock(parts))) {
      throw GLDbException(parts != null
          ? '"$value" is not a date in the calendar'
          : value is String && _timeText.hasMatch(value)
              ? 'A date holds milliseconds at most, got "$value"'
              : 'Expected a date as RFC 3339 with an offset (Z or +hh:mm), got "$value"');
    }
    return _tag(r'$date', value);
  }

  static bool _inCalendar(Match parts, int count) {
    final year = int.parse(parts[1]!), month = int.parse(parts[2]!), day = int.parse(parts[3]!);
    if (month < 1 || month > 12 || day < 1) return false;
    final leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
    const lengths = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
    return day <= (month == 2 && leap ? 29 : lengths[month - 1]);
  }

  static bool _inClock(Match parts) {
    if (int.parse(parts[4]!) > 23 || int.parse(parts[5]!) > 59 || int.parse(parts[6]!) > 59) return false;
    return parts[9] == null || (int.parse(parts[9]!) <= 23 && int.parse(parts[10]!) <= 59);
  }

  static Map<String, dynamic>? decimal(Object? value) {
    if (value != null && !(value is String && _decimalText.hasMatch(value))) {
      throw GLDbException('Expected a decimal number, got "$value"');
    }
    return _tag(r'$numberDecimal', value);
  }

  static Map<String, dynamic>? day(Object? value) {
    final parts = value is String ? _dayText.firstMatch(value) : null;
    if (value != null && !(parts != null && _inCalendar(parts, 3))) {
      throw GLDbException('Expected a date as YYYY-MM-DD, got "$value"');
    }
    return _tag(r'$date', value == null ? null : '${value}T00:00:00Z');
  }

  static String _nonFinite(double value) => value.isNaN ? 'NaN' : (value.isNegative ? '-Infinity' : 'Infinity');

  static dynamic real(Object? value) {
    if (value == null) {
      return null;
    }
    return {r'$numberDouble': _finite(value).toString()};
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
    throw GLDbException('Expected an integer, got $value');
  }

  static dynamic whole(Object? value) {
    if (value == null) {
      return null;
    }
    final number = _integral(value);
    if (number.bitLength > 31) {
      throw GLDbException('Expected an integer between -2147483648 and 2147483647, got $value');
    }
    return {r'$numberInt': number.toString()};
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
    return {r'$numberLong': number.toString()};
  }

  static Object? _untagged(String tag, Object? value, num Function(String) parse) {
    if (value is Map && value.length == 1 && value[tag] is String) {
      try {
        return parse(value[tag] as String);
      } on FormatException {
        throw GLDbException('Expected a number in {"$tag": ...}, got "${value[tag]}"');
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
        final plain = _untagged(r'$numberDouble', value, double.parse);
        if (plain != null) {
          _finite(plain);
        }
        return plain;
      });

  static dynamic readWhole(Object? value) => _decoding(() => _readIntegral(r'$numberInt', value));

  static dynamic readWide(Object? value) => _decoding(() => _readIntegral(r'$numberLong', value));

  static Object? _readIntegral(String tag, Object? value) {
    final plain = _untagged(tag, value, int.parse);
    if (plain != null) {
      _integral(plain);
    }
    return plain;
  }

  static dynamic readOid(Object? value) => _read(r'$oid', value);

  static dynamic readDate(Object? value) => _read(r'$date', value);

  static dynamic readDecimal(Object? value) {
    if (value is double && value.isFinite) return _plain(value);
    if (value is int) return value.toString();
    return _read(r'$numberDecimal', value);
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
    final date = _read(r'$date', value);
    if (date == null) return null;
    if (date.length < 10) throw GLDbException.decode('Expected a date in the stored document, got $date');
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
            "^(\\d{4})-(\\d{2})-(\\d{2})[Tt](\\d{2}):(\\d{2}):(\\d{2})(\\.\\d{1,3}0*)?([Zz]|[+-](\\d{2}):(\\d{2}))$");
    private static final Pattern DAY_TEXT = Pattern.compile("^(\\d{4})-(\\d{2})-(\\d{2})$");
    private static final Pattern DECIMAL_TEXT = Pattern.compile(
            "^[+-]?(\\d+(\\.\\d*)?|\\.\\d+)([eE][+-]?\\d+)?$");
    private static final Pattern TIME_TEXT = Pattern.compile(
            "^\\d{4}-\\d{2}-\\d{2}[Tt]\\d{2}:\\d{2}:\\d{2}(\\.\\d+)?([Zz]|[+-]\\d{2}:\\d{2})$");

    public static Map<String, Object> oid(Object value) {
        if (value != null && !(value instanceof String && OID_TEXT.matcher((String) value).matches())) {
            throw new GLDbException("Expected an id of 24 hexadecimal digits, got \"" + value + "\"");
        }
        return tag("$oid", value);
    }

    public static Map<String, Object> date(Object value) {
        Matcher parts = value instanceof String ? DATE_TEXT.matcher((String) value) : null;
        if (value != null && !(parts != null && parts.matches() && inCalendar(parts) && inClock(parts))) {
            if (parts != null && parts.matches()) {
                throw new GLDbException("\"" + value + "\" is not a date in the calendar");
            }
            if (value instanceof String && TIME_TEXT.matcher((String) value).matches()) {
                throw new GLDbException("A date holds milliseconds at most, got \"" + value + "\"");
            }
            throw new GLDbException("Expected a date as RFC 3339 with an offset (Z or +hh:mm), got \"" + value + "\"");
        }
        return tag("$date", value);
    }

    private static boolean inCalendar(Matcher parts) {
        int year = Integer.parseInt(parts.group(1));
        int month = Integer.parseInt(parts.group(2));
        int day = Integer.parseInt(parts.group(3));
        if (month < 1 || month > 12 || day < 1) {
            return false;
        }
        boolean leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
        int[] lengths = {31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
        return day <= lengths[month - 1];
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
        return tag("$numberDecimal", value);
    }

    public static Map<String, Object> day(Object value) {
        Matcher parts = value instanceof String ? DAY_TEXT.matcher((String) value) : null;
        if (value != null && !(parts.matches() && inCalendar(parts))) {
            throw new GLDbException("Expected a date as YYYY-MM-DD, got \"" + value + "\"");
        }
        return tag("$date", value == null ? null : value + "T00:00:00Z");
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
            throw new GLDbException("Expected an integer, got " + value);
        }
        return exact.toBigInteger();
    }

    public static Object real(Object value) {
        return value == null ? null : tag("$numberDouble", Double.toString(finite(value)));
    }

    public static Object whole(Object value) {
        if (value == null) {
            return null;
        }
        java.math.BigInteger number = integral(value);
        if (number.bitLength() > 31) {
            throw new GLDbException("Expected an integer between -2147483648 and 2147483647, got " + value);
        }
        return tag("$numberInt", number.toString());
    }

    public static Object wide(Object value) {
        if (value == null) {
            return null;
        }
        java.math.BigInteger number = integral(value);
        if (number.bitLength() > 63) {
            throw new GLDbException(value + " does not fit 64 bits");
        }
        return tag("$numberLong", number.toString());
    }

    private static Object untag(String name, Object value) {
        if (value instanceof Map && ((Map<?, ?>) value).size() == 1 && ((Map<?, ?>) value).get(name) instanceof String) {
            String text = (String) ((Map<?, ?>) value).get(name);
            try {
                return "$numberDouble".equals(name) ? (Object) Double.valueOf(text) : (Object) Long.valueOf(text);
            } catch (NumberFormatException error) {
                throw new GLDbException("Expected a number in {\"" + name + "\": ...}, got \"" + text + "\"");
            }
        }
        return value;
    }

    public static Object readReal(Object value) {
        try {
            Object plain = untag("$numberDouble", value);
            if (plain != null) {
                finite(plain);
            }
            return plain;
        } catch (GLDbException error) {
            throw GLDbException.decode(error.getMessage(), error);
        }
    }

    public static Object readWhole(Object value) {
        return readIntegral("$numberInt", value);
    }

    public static Object readWide(Object value) {
        return readIntegral("$numberLong", value);
    }

    private static Object readIntegral(String name, Object value) {
        try {
            Object plain = untag(name, value);
            if (plain != null) {
                integral(plain);
            }
            return plain;
        } catch (GLDbException error) {
            throw GLDbException.decode(error.getMessage(), error);
        }
    }

    public static Object readOid(Object value) {
        return read("$oid", value);
    }

    public static Object readDate(Object value) {
        return read("$date", value);
    }

    public static Object readDecimal(Object value) {
        if (value instanceof Double && !((Double) value).isNaN() && !((Double) value).isInfinite()) {
            return new BigDecimal(Double.toString((Double) value)).stripTrailingZeros().toPlainString();
        }
        if (value instanceof Integer || value instanceof Long) {
            return value.toString();
        }
        return read("$numberDecimal", value);
    }

    public static Object readDay(Object value) {
        String date = read("$date", value);
        if (date == null) {
            return null;
        }
        if (date.length() < 10) {
            throw GLDbException.decode("Expected a date in the stored document, got " + date);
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
    private val dateText = Regex("^(\\d{4})-(\\d{2})-(\\d{2})[Tt](\\d{2}):(\\d{2}):(\\d{2})(\\.\\d{1,3}0*)?([Zz]|[+-](\\d{2}):(\\d{2}))$")
    private val dayText = Regex("^(\\d{4})-(\\d{2})-(\\d{2})$")
    private val decimalText = Regex("^[+-]?(\\d+(\\.\\d*)?|\\.\\d+)([eE][+-]?\\d+)?$")
    private val timeText = Regex("^\\d{4}-\\d{2}-\\d{2}[Tt]\\d{2}:\\d{2}:\\d{2}(\\.\\d+)?([Zz]|[+-]\\d{2}:\\d{2})$")

    fun oid(value: Any?): Map<String, Any?>? {
        require(value == null || value is String && oidText.matches(value)) { "Expected an id of 24 hexadecimal digits, got \"$value\"" }
        return tag("\$oid", value)
    }

    fun date(value: Any?): Map<String, Any?>? {
        val parts = (value as? String)?.let { dateText.matchEntire(it) }
        if (value != null && !(parts != null && inCalendar(parts) && inClock(parts))) {
            require(parts == null) { "\"$value\" is not a date in the calendar" }
            require(!(value is String && timeText.matches(value))) { "A date holds milliseconds at most, got \"$value\"" }
            throw GLDbException("Expected a date as RFC 3339 with an offset (Z or +hh:mm), got \"$value\"")
        }
        return tag("\$date", value)
    }

    private fun inCalendar(parts: MatchResult): Boolean {
        val (year, month, day) = parts.groupValues.drop(1).take(3).map { it.toInt() }
        if (month < 1 || month > 12 || day < 1) return false
        val leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        val lengths = intArrayOf(31, if (leap) 29 else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31)
        return day <= lengths[month - 1]
    }

    private fun inClock(parts: MatchResult): Boolean {
        val g = parts.groupValues
        if (g[4].toInt() > 23 || g[5].toInt() > 59 || g[6].toInt() > 59) return false
        return g[9].isEmpty() || (g[9].toInt() <= 23 && g[10].toInt() <= 59)
    }

    fun decimal(value: Any?): Map<String, Any?>? {
        require(value == null || value is String && decimalText.matches(value)) { "Expected a decimal number, got \"$value\"" }
        return tag("\$numberDecimal", value)
    }

    fun day(value: Any?): Map<String, Any?>? {
        val parts = (value as? String)?.let { dayText.matchEntire(it) }
        require(value == null || parts != null && inCalendar(parts)) { "Expected a date as YYYY-MM-DD, got \"$value\"" }
        return tag("\$date", value?.let { "${it}T00:00:00Z" })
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
            throw GLDbException("Expected an integer, got $value")
        }
        return exact.toBigInteger()
    }

    fun real(value: Any?): Any? = if (value == null) null else tag("\$numberDouble", finite(value).toString())

    fun whole(value: Any?): Any? {
        if (value == null) {
            return null
        }
        val number = integral(value)
        if (number.bitLength() > 31) {
            throw GLDbException("Expected an integer between -2147483648 and 2147483647, got $value")
        }
        return tag("\$numberInt", number.toString())
    }

    fun wide(value: Any?): Any? {
        if (value == null) {
            return null
        }
        val number = integral(value)
        if (number.bitLength() > 63) {
            throw GLDbException("$value does not fit 64 bits")
        }
        return tag("\$numberLong", number.toString())
    }

    private fun untag(name: String, value: Any?): Any? {
        val text = if (value is Map<*, *> && value.size == 1) value[name] else null
        if (text !is String) {
            return value
        }
        return (if (name == "\$numberDouble") text.toDoubleOrNull() else text.toLongOrNull())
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
        val plain = untag("\$numberDouble", value)
        if (plain != null) {
            finite(plain)
        }
        plain
    }

    fun readWhole(value: Any?): Any? = readIntegral("\$numberInt", value)

    fun readWide(value: Any?): Any? = readIntegral("\$numberLong", value)

    private fun readIntegral(name: String, value: Any?): Any? = decoding {
        val plain = untag(name, value)
        if (plain != null) {
            integral(plain)
        }
        plain
    }

    fun readOid(value: Any?): Any? = read("\$oid", value)

    fun readDate(value: Any?): Any? = read("\$date", value)

    fun readDecimal(value: Any?): Any? = when {
        value is Double && value.isFinite() -> BigDecimal(value.toString()).stripTrailingZeros().toPlainString()
        value is Int || value is Long -> value.toString()
        else -> read("\$numberDecimal", value)
    }

    fun readDay(value: Any?): Any? {
        val date = read("\$date", value) ?: return null
        if (date.length < 10) throw GLDbException.decode("Expected a date in the stored document, got $date")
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

function inCalendar(parts: RegExpExecArray): boolean {
  const [year, month, day] = [Number(parts[1]), Number(parts[2]), Number(parts[3])];
  if (month < 1 || month > 12 || day < 1) return false;
  const leap = year % 4 === 0 && (year % 100 !== 0 || year % 400 === 0);
  const lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
  return day <= lengths[month - 1];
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

function unwrapNumber(name: string, value: unknown, path?: string): unknown {
  if (value !== null && typeof value === 'object' && !Array.isArray(value) && Object.keys(value as object).length === 1) {
    const content = (value as Record<string, unknown>)[name];
    if (typeof content === 'string') {
      const number = Number(content);
      if (content.trim() === '' || Number.isNaN(number)) {
        throw GLDbException.decode(`${path ? path + ': ' : ''}Expected a number in {"${name}": ...}, got "${content}"`);
      }
      return number;
    }
  }
  return value;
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
  columnsOrNull: (map: Record<string, any>, prefix: string): Record<string, any> | null => {
    const found = GLStore.columns(map, prefix);
    return Object.values(found).some((value) => value !== null && value !== undefined) ? found : null;
  },
  oid: (value: unknown) => {
    if (value != null && !(typeof value === 'string' && /^[0-9a-fA-F]{24}$/.test(value))) {
      throw new GLDbException(`Expected an id of 24 hexadecimal digits, got "${value}"`);
    }
    return tag('$oid', value);
  },
  date: (value: unknown) => {
    const parts = typeof value === 'string' ? /^(\d{4})-(\d{2})-(\d{2})[Tt](\d{2}):(\d{2}):(\d{2})(\.\d{1,3}0*)?([Zz]|[+-](\d{2}):(\d{2}))$/.exec(value) : null;
    if (value != null && !(parts && inCalendar(parts) && inClock(parts))) {
      if (parts) throw new GLDbException(`"${value}" is not a date in the calendar`);
      throw new GLDbException(typeof value === 'string' && /^\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}:\d{2}(\.\d+)?([Zz]|[+-]\d{2}:\d{2})$/.test(value)
        ? `A date holds milliseconds at most, got "${value}"`
        : `Expected a date as RFC 3339 with an offset (Z or +hh:mm), got "${value}"`);
    }
    return tag('$date', value);
  },
  decimal: (value: unknown) => {
    if (value != null && !(typeof value === 'string' && /^[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?$/.test(value))) {
      throw new GLDbException(`Expected a decimal number, got "${value}"`);
    }
    return tag('$numberDecimal', value);
  },
  day: (value: unknown) => {
    const parts = typeof value === 'string' ? /^(\d{4})-(\d{2})-(\d{2})$/.exec(value) : null;
    if (value != null && !(parts && inCalendar(parts))) throw new GLDbException(`Expected a date as YYYY-MM-DD, got "${value}"`);
    return tag('$date', value === null || value === undefined ? value : `${value}T00:00:00Z`);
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
    return tag('$numberDouble', String(value));
  },
  whole: (value: unknown): unknown => {
    if (value === null || value === undefined) {
      return value;
    }
    if (typeof value !== 'number' || !Number.isInteger(value)) {
      throw new GLDbException(`Expected an integer, got ${value}`);
    }
    if (value < -2147483648 || value > 2147483647) {
      throw new GLDbException(`Expected an integer between -2147483648 and 2147483647, got ${value}`);
    }
    return tag('$numberInt', String(value));
  },
  wide: (value: unknown): unknown => {
    if (value === null || value === undefined) return value;
    if (typeof value !== 'number' || !Number.isInteger(value)) throw new GLDbException(`Expected an integer, got ${value}`);
    if (!Number.isSafeInteger(value)) throw new GLDbException(`${value} is beyond 2^53 and would lose digits`);
    return tag('$numberLong', String(value));
  },
  readWide: (value: unknown, path?: string): unknown => {
    const long = value !== null && typeof value === 'object' ? (value as Record<string, unknown>)['$numberLong'] : undefined;
    if (typeof long === 'string') {
      throw GLDbException.decode(`${path ? path + ': ' : ''}${long} is beyond 2^53 and cannot be read exactly in TypeScript`);
    }
    return GLStore.readWhole(value, path);
  },
  readReal: (value: unknown, path?: string): unknown => {
    const plain = unwrapNumber('$numberDouble', value, path);
    if (typeof plain === 'number' && !Number.isFinite(plain)) {
      throw GLDbException.decode(`${path ? path + ': ' : ''}${nonFinite(plain)} is not a Float`);
    }
    return plain;
  },
  readWhole: (value: unknown, path?: string): unknown => {
    const plain = unwrapNumber('$numberInt', value, path);
    if (typeof plain === 'number' && !Number.isInteger(plain)) {
      throw GLDbException.decode(`${path ? path + ': ' : ''}Expected an integer, got ${plain}`);
    }
    return plain;
  },
  readOid: (value: unknown, path?: string): unknown => read('$oid', value, path),
  readDate: (value: unknown, path?: string): unknown => read('$date', value, path),
  readDecimal: (value: unknown, path?: string): unknown => {
    if (typeof value === 'number' && Number.isFinite(value)) return plainNumber(value);
    return read('$numberDecimal', value, path);
  },
  readDay: (value: unknown, path?: string): unknown => {
    const date = read('$date', value, path);
    if (date === null) return null;
    if (date.length < 10) throw GLDbException.decode(`${path ? path + ': ' : ''}Expected a date in the stored document, got ${date}`);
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
    def columns_or_null(value: Dict[str, Any], prefix: str) -> Optional[Dict[str, Any]]:
        found = GLStore.columns(value, prefix)
        return found if any(item is not None for item in found.values()) else None

    _OID_TEXT = re.compile(r"^[0-9a-fA-F]{24}$")
    _DATE_TEXT = re.compile(r"^(\d{4})-(\d{2})-(\d{2})[Tt](\d{2}):(\d{2}):(\d{2})(\.\d{1,3}0*)?([Zz]|[+-](\d{2}):(\d{2}))$")
    _DAY_TEXT = re.compile(r"^(\d{4})-(\d{2})-(\d{2})$")
    _DECIMAL_TEXT = re.compile(r"^[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?$")
    _TIME_TEXT = re.compile(r"^\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}:\d{2}(\.\d+)?([Zz]|[+-]\d{2}:\d{2})$")

    @staticmethod
    def oid(value: Any) -> Optional[Dict[str, Any]]:
        if value is not None and not (isinstance(value, str) and GLStore._OID_TEXT.match(value)):
            raise GLDbException(f'Expected an id of 24 hexadecimal digits, got "{value}"')
        return GLStore._tag("$oid", value)

    @staticmethod
    def date(value: Any) -> Optional[Dict[str, Any]]:
        parts = GLStore._DATE_TEXT.match(value) if isinstance(value, str) else None
        if value is not None and not (parts and GLStore._in_calendar(parts) and GLStore._in_clock(parts)):
            if parts:
                raise GLDbException(f'"{value}" is not a date in the calendar')
            if isinstance(value, str) and GLStore._TIME_TEXT.match(value):
                raise GLDbException(f'A date holds milliseconds at most, got "{value}"')
            raise GLDbException(f'Expected a date as RFC 3339 with an offset (Z or +hh:mm), got "{value}"')
        return GLStore._tag("$date", value)

    @staticmethod
    def _in_calendar(parts: Any) -> bool:
        year, month, day = int(parts.group(1)), int(parts.group(2)), int(parts.group(3))
        if month < 1 or month > 12 or day < 1:
            return False
        leap = year % 4 == 0 and (year % 100 != 0 or year % 400 == 0)
        lengths = [31, 29 if leap else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return day <= lengths[month - 1]

    @staticmethod
    def _in_clock(parts: Any) -> bool:
        if int(parts.group(4)) > 23 or int(parts.group(5)) > 59 or int(parts.group(6)) > 59:
            return False
        return parts.group(9) is None or (int(parts.group(9)) <= 23 and int(parts.group(10)) <= 59)

    @staticmethod
    def decimal(value: Any) -> Optional[Dict[str, Any]]:
        if value is not None and not (isinstance(value, str) and GLStore._DECIMAL_TEXT.match(value)):
            raise GLDbException(f'Expected a decimal number, got "{value}"')
        return GLStore._tag("$numberDecimal", value)

    @staticmethod
    def day(value: Any) -> Optional[Dict[str, Any]]:
        parts = GLStore._DAY_TEXT.match(value) if isinstance(value, str) else None
        if value is not None and not (parts and GLStore._in_calendar(parts)):
            raise GLDbException(f'Expected a date as YYYY-MM-DD, got "{value}"')
        return GLStore._tag("$date", None if value is None else f"{value}T00:00:00Z")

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
        return {"$numberDouble": repr(GLStore._finite(value))}

    @staticmethod
    def whole(value: Any) -> Any:
        if value is None:
            return None
        number = GLStore._integral(value)
        if not -(2**31) <= number <= 2**31 - 1:
            raise GLDbException(f"Expected an integer between -2147483648 and 2147483647, got {value}")
        return {"$numberInt": str(number)}

    @staticmethod
    def wide(value: Any) -> Any:
        if value is None:
            return None
        number = GLStore._integral(value)
        if not -(2**63) <= number <= 2**63 - 1:
            raise GLDbException(f"{value} does not fit 64 bits")
        return {"$numberLong": str(number)}

    @staticmethod
    def _untag(tag: str, value: Any, parse: Any) -> Any:
        if isinstance(value, dict) and len(value) == 1 and isinstance(value.get(tag), str):
            try:
                return parse(value[tag])
            except ValueError:
                raise GLDbException(f'Expected a number in {{"{tag}": ...}}, got {value[tag]!r}') from None
        return value

    @staticmethod
    def read_real(value: Any, path: Optional[str] = None) -> Any:
        try:
            plain = GLStore._untag("$numberDouble", value, float)
            if plain is not None:
                GLStore._finite(plain)
            return plain
        except GLDbException as error:
            raise _decode(f"{path}: {error}" if path else str(error)) from None

    @staticmethod
    def read_whole(value: Any, path: Optional[str] = None) -> Any:
        return GLStore._read_integral("$numberInt", value, path)

    @staticmethod
    def read_wide(value: Any, path: Optional[str] = None) -> Any:
        return GLStore._read_integral("$numberLong", value, path)

    @staticmethod
    def _read_integral(tag: str, value: Any, path: Optional[str]) -> Any:
        try:
            plain = GLStore._untag(tag, value, int)
            if plain is not None:
                GLStore._integral(plain)
            return plain
        except GLDbException as error:
            raise _decode(f"{path}: {error}" if path else str(error)) from None

    @staticmethod
    def read_oid(value: Any, path: Optional[str] = None) -> Any:
        return GLStore._read("$oid", value, path)

    @staticmethod
    def read_date(value: Any, path: Optional[str] = None) -> Any:
        return GLStore._read("$date", value, path)

    @staticmethod
    def read_decimal(value: Any, path: Optional[str] = None) -> Any:
        if isinstance(value, float) and math.isfinite(value):
            plain = format(decimal.Decimal(repr(value)), "f")
            return plain.rstrip("0").rstrip(".") if "." in plain else plain
        if isinstance(value, int) and not isinstance(value, bool):
            return str(value)
        return GLStore._read("$numberDecimal", value, path)

    @staticmethod
    def read_day(value: Any, path: Optional[str] = None) -> Any:
        date = GLStore._read("$date", value, path)
        if date is None:
            return None
        if len(date) < 10:
            raise _decode(f"{path + ': ' if path else ''}Expected a date in the stored document, got {date}")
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

    public static func oid(_ value: Any??) -> [String: Any?]? { tag("$oid", value) }

    public static func date(_ value: Any??) -> [String: Any?]? { tag("$date", value) }

    public static func decimal(_ value: Any??) -> [String: Any?]? { tag("$numberDecimal", value) }

    public static func day(_ value: Any??) -> [String: Any?]? {
        glPresent(value).map { ["$date": "\($0)T00:00:00Z"] }
    }

    public static func real(_ value: Any??) -> Any? { tag("$numberDouble", glPresent(value).map { "\($0)" }) }

    public static func whole(_ value: Any??) -> Any? { tag("$numberInt", glPresent(value).map { "\($0)" }) }

    public static func wide(_ value: Any??) -> Any? { tag("$numberLong", glPresent(value).map { "\($0)" }) }

    public static func readReal(_ value: Any??) throws -> Any? { try readNumber("$numberDouble", value) { Double($0) } }

    public static func readWhole(_ value: Any??) throws -> Any? { try readNumber("$numberInt", value) { Int($0) } }

    public static func readWide(_ value: Any??) throws -> Any? { try readNumber("$numberLong", value) { Int($0) } }

    private static func readNumber(_ name: String, _ value: Any??, _ parse: (String) -> Any?) throws -> Any? {
        guard let present = glPresent(value) else { return nil }
        if let map = present as? [String: Any?], map.count == 1, let text = glPresent(map[name]) as? String {
            guard let number = parse(text) else {
                throw GraphLinkDecodeError("Expected a number in {\"\(name)\": ...}, got \"\(text)\"")
            }
            return number
        }
        return present
    }

    public static func readOid(_ value: Any??) throws -> Any? { try read("$oid", value) }

    public static func readDate(_ value: Any??) throws -> Any? { try read("$date", value) }

    public static func readDecimal(_ value: Any??) throws -> Any? { try read("$numberDecimal", value) }

    public static func readDay(_ value: Any??) throws -> Any? {
        guard let date = try read("$date", value) else { return nil }
        guard date.count >= 10 else { throw GraphLinkDecodeError("Expected a date in the stored document, got \(date)") }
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
        throw GraphLinkDecodeError("Expected {\"\(name)\": string} in the stored document, got \(present)")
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
var glDateText = regexp.MustCompile(`^(\d{4})-(\d{2})-(\d{2})[Tt](\d{2}):(\d{2}):(\d{2})(\.\d{1,3}0*)?([Zz]|[+-](\d{2}):(\d{2}))$`)
var glDayText = regexp.MustCompile(`^(\d{4})-(\d{2})-(\d{2})$`)
var glDecimalText = regexp.MustCompile(`^[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?$`)

func glInCalendar(parts []string) bool {
	year, _ := strconv.Atoi(parts[1])
	month, _ := strconv.Atoi(parts[2])
	day, _ := strconv.Atoi(parts[3])
	if month < 1 || month > 12 || day < 1 {
		return false
	}
	leap := year%4 == 0 && (year%100 != 0 || year%400 == 0)
	lengths := []int{31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31}
	if leap {
		lengths[1] = 29
	}
	return day <= lengths[month-1]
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
	return glTagValue("$oid", value)
}

func GLStoreDate(value any) (any, error) {
	if value != nil {
		text, ok := value.(string)
		var parts []string
		if ok {
			parts = glDateText.FindStringSubmatch(text)
		}
		if parts == nil || !glInCalendar(parts) || !glInClock(parts) {
			if parts != nil {
				return nil, glInvalid("%q is not a date in the calendar", text)
			}
			if ok && glTimeText.MatchString(text) {
				return nil, glInvalid("a date holds milliseconds at most, got %q", text)
			}
			return nil, glInvalid("expected a date as RFC 3339 with an offset (Z or +hh:mm), got %q", value)
		}
	}
	return glTagValue("$date", value)
}

func GLStoreDecimal(value any) (any, error) {
	if value != nil {
		if text, ok := value.(string); !ok || !glDecimalText.MatchString(text) {
			return nil, glInvalid("expected a decimal number, got %q", value)
		}
	}
	return glTagValue("$numberDecimal", value)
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
	return glTagValue("$date", date+"T00:00:00Z")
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
			return 0, glInvalid("expected a number, got %v", value)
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
		return 0, glInvalid("expected a number, got %v", value)
	}
	if math.IsNaN(number) || math.IsInf(number, 0) {
		return 0, glInvalid("%s is not a Float", glNonFinite(number))
	}
	return number, nil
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
	return nil, glInvalid("expected an integer, got %v", value)
}

func GLStoreReal(value any) (any, error) {
	if value == nil {
		return nil, nil
	}
	number, err := glFinite(value)
	if err != nil {
		return nil, err
	}
	return glTagValue("$numberDouble", strconv.FormatFloat(number, 'g', -1, 64))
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
	return glTagValue("$numberInt", number.String())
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
	return glTagValue("$numberLong", number.String())
}

func glUntagNumber(tag string, value any) (any, error) {
	if m, ok := value.(map[string]any); ok && len(m) == 1 {
		if content, ok := m[tag].(string); ok {
			if tag == "$numberDouble" {
				number, err := strconv.ParseFloat(content, 64)
				if err != nil {
					return nil, glDecode("expected a number in {%q: ...}, got %q", tag, content)
				}
				return number, nil
			}
			number, err := strconv.ParseInt(content, 10, 64)
			if err != nil {
				return nil, glDecode("expected a number in {%q: ...}, got %q", tag, content)
			}
			return number, nil
		}
	}
	return value, nil
}

func GLStoreReadReal(value any) (any, error) {
	plain, err := glUntagNumber("$numberDouble", value)
	if err != nil || plain == nil {
		return plain, err
	}
	if _, err := glFinite(plain); err != nil {
		return nil, glDecodeErr(err)
	}
	return plain, nil
}

func glReadIntegral(tag string, value any) (any, error) {
	plain, err := glUntagNumber(tag, value)
	if err != nil || plain == nil {
		return plain, err
	}
	if _, err := glIntegral(plain); err != nil {
		return nil, glDecodeErr(err)
	}
	return plain, nil
}

func GLStoreReadWhole(value any) (any, error) { return glReadIntegral("$numberInt", value) }

func GLStoreReadWide(value any) (any, error) { return glReadIntegral("$numberLong", value) }

func GLStoreReadOid(value any) (any, error) { return glUntagValue("$oid", value) }

func GLStoreReadDate(value any) (any, error) { return glUntagValue("$date", value) }

func GLStoreReadDecimal(value any) (any, error) { return glUntagValue("$numberDecimal", value) }

func GLStoreReadDay(value any) (any, error) {
	date, err := glUntagValue("$date", value)
	if err != nil || date == nil {
		return nil, err
	}
	text := date.(string)
	if len(text) < 10 {
		return nil, glDecode("expected a date in the stored document, got %q", text)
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
