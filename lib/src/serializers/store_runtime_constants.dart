/// The static runtime behind `toStore` / `fromStore`, one per language. Typed values travel as Extended JSON tags:
/// `{"$oid": hex}`, `{"$date": ISO-8601}` and `{"$numberDecimal": string}`. A null value is never tagged. Readers accept
/// exactly the tag they expect and fail on anything else.
library;

String dartStoreRuntime = r'''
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
  static final _dateText = RegExp(r'^\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}:\d{2}(\.\d{1,3}0*)?([Zz]|[+-]\d{2}:\d{2})$');
  static final _timeText = RegExp(r'^\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}:\d{2}(\.\d+)?([Zz]|[+-]\d{2}:\d{2})$');

  static Map<String, dynamic>? oid(Object? value) {
    if (value != null && !(value is String && _oidText.hasMatch(value))) {
      throw FormatException('Expected an id of 24 hexadecimal digits, got "$value"');
    }
    return _tag(r'$oid', value);
  }

  static Map<String, dynamic>? date(Object? value) {
    if (value != null && !(value is String && _dateText.hasMatch(value))) {
      throw FormatException(value is String && _timeText.hasMatch(value)
          ? 'A date holds milliseconds at most, got "$value"'
          : 'Expected a date as RFC 3339 with an offset (Z or +hh:mm), got "$value"');
    }
    return _tag(r'$date', value);
  }

  static Map<String, dynamic>? decimal(Object? value) => _tag(r'$numberDecimal', value);

  static Map<String, dynamic>? day(Object? value) => _tag(r'$date', value == null ? null : '${value}T00:00:00Z');

  static dynamic readOid(Object? value) => _read(r'$oid', value);

  static dynamic readDate(Object? value) => _read(r'$date', value);

  static dynamic readDecimal(Object? value) => _read(r'$numberDecimal', value);

  static dynamic readDay(Object? value) {
    final date = _read(r'$date', value);
    if (date == null) return null;
    if (date.length < 10) throw FormatException('Expected a date in the stored document, got $date');
    return date.substring(0, 10);
  }

  /// Reads one field of a stored document: a value of the wrong type is reported with the field.
  static T field<T>(String path, Object? value, T Function() read) {
    try {
      return read();
    } on TypeError {
      throw FormatException('$path is a ${value.runtimeType} in the stored document, which is not the type it declares');
    } on _Mismatch catch (e) {
      throw FormatException('$path: ${e.message}');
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
    throw FormatException('Expected {"$tag": string} in the stored document, got $value');
  }
}

class _Mismatch extends FormatException {
  _Mismatch(String message) : super(message);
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
            throw new IllegalArgumentException("Unexpected null element in a non-null list of the stored document");
        }
        return value;
    }

    private static final java.util.regex.Pattern OID_TEXT = java.util.regex.Pattern.compile("^[0-9a-fA-F]{24}$");
    private static final java.util.regex.Pattern DATE_TEXT = java.util.regex.Pattern.compile(
            "^\\d{4}-\\d{2}-\\d{2}[Tt]\\d{2}:\\d{2}:\\d{2}(\\.\\d{1,3}0*)?([Zz]|[+-]\\d{2}:\\d{2})$");
    private static final java.util.regex.Pattern TIME_TEXT = java.util.regex.Pattern.compile(
            "^\\d{4}-\\d{2}-\\d{2}[Tt]\\d{2}:\\d{2}:\\d{2}(\\.\\d+)?([Zz]|[+-]\\d{2}:\\d{2})$");

    public static Map<String, Object> oid(Object value) {
        if (value != null && !(value instanceof String && OID_TEXT.matcher((String) value).matches())) {
            throw new IllegalArgumentException("Expected an id of 24 hexadecimal digits, got \"" + value + "\"");
        }
        return tag("$oid", value);
    }

    public static Map<String, Object> date(Object value) {
        if (value != null && !(value instanceof String && DATE_TEXT.matcher((String) value).matches())) {
            if (value instanceof String && TIME_TEXT.matcher((String) value).matches()) {
                throw new IllegalArgumentException("A date holds milliseconds at most, got \"" + value + "\"");
            }
            throw new IllegalArgumentException("Expected a date as RFC 3339 with an offset (Z or +hh:mm), got \"" + value + "\"");
        }
        return tag("$date", value);
    }

    public static Map<String, Object> decimal(Object value) {
        return tag("$numberDecimal", value);
    }

    public static Map<String, Object> day(Object value) {
        return tag("$date", value == null ? null : value + "T00:00:00Z");
    }

    public static Object readOid(Object value) {
        return read("$oid", value);
    }

    public static Object readDate(Object value) {
        return read("$date", value);
    }

    public static Object readDecimal(Object value) {
        return read("$numberDecimal", value);
    }

    public static Object readDay(Object value) {
        String date = read("$date", value);
        if (date == null) {
            return null;
        }
        if (date.length() < 10) {
            throw new IllegalArgumentException("Expected a date in the stored document, got " + date);
        }
        return date.substring(0, 10);
    }

    /** Reads one field of a stored document: a value of the wrong type is reported with the field. */
    public static <T> T field(String path, Object value, java.util.function.Supplier<T> read) {
        try {
            return read.get();
        } catch (ClassCastException error) {
            throw new IllegalArgumentException(path + " is a " + (value == null ? "null" : value.getClass().getSimpleName())
                    + " in the stored document, which is not the type it declares", error);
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
        throw new IllegalArgumentException("Expected {\"" + tag + "\": string} in the stored document, got " + value);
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
    private val dateText = Regex("^\\d{4}-\\d{2}-\\d{2}[Tt]\\d{2}:\\d{2}:\\d{2}(\\.\\d{1,3}0*)?([Zz]|[+-]\\d{2}:\\d{2})$")
    private val timeText = Regex("^\\d{4}-\\d{2}-\\d{2}[Tt]\\d{2}:\\d{2}:\\d{2}(\\.\\d+)?([Zz]|[+-]\\d{2}:\\d{2})$")

    fun oid(value: Any?): Map<String, Any?>? {
        require(value == null || value is String && oidText.matches(value)) { "Expected an id of 24 hexadecimal digits, got \"$value\"" }
        return tag("\$oid", value)
    }

    fun date(value: Any?): Map<String, Any?>? {
        if (value != null && !(value is String && dateText.matches(value))) {
            require(!(value is String && timeText.matches(value))) { "A date holds milliseconds at most, got \"$value\"" }
            throw IllegalArgumentException("Expected a date as RFC 3339 with an offset (Z or +hh:mm), got \"$value\"")
        }
        return tag("\$date", value)
    }

    fun decimal(value: Any?): Map<String, Any?>? = tag("\$numberDecimal", value)

    fun day(value: Any?): Map<String, Any?>? = tag("\$date", value?.let { "${it}T00:00:00Z" })

    fun readOid(value: Any?): Any? = read("\$oid", value)

    fun readDate(value: Any?): Any? = read("\$date", value)

    fun readDecimal(value: Any?): Any? = read("\$numberDecimal", value)

    fun readDay(value: Any?): Any? {
        val date = read("\$date", value) ?: return null
        require(date.length >= 10) { "Expected a date in the stored document, got $date" }
        return date.substring(0, 10)
    }

    /** Reads one field of a stored document: a value of the wrong type is reported with the field. */
    inline fun <T> field(path: String, value: Any?, read: () -> T): T {
        try {
            return read()
        } catch (error: ClassCastException) {
            throw IllegalArgumentException(
                "$path is a ${value?.javaClass?.simpleName ?: "null"} in the stored document, which is not the type it declares", error)
        }
    }

    private fun tag(tag: String, value: Any?): Map<String, Any?>? = value?.let { mapOf(tag to it) }

    private fun read(tag: String, value: Any?): String? {
        if (value == null) return null
        if (value is Map<*, *> && value.size == 1) {
            val content = value[tag]
            if (content is String) return content
        }
        throw IllegalArgumentException("Expected {\"$tag\": string} in the stored document, got $value")
    }
}
''';

String typeScriptStoreRuntime = r'''
function tag(name: string, value: unknown): Record<string, unknown> | null {
  return value === null || value === undefined ? null : { [name]: value };
}

function read(name: string, value: unknown): string | null {
  if (value === null || value === undefined) return null;
  if (typeof value === 'object' && !Array.isArray(value) && Object.keys(value as object).length === 1) {
    const content = (value as Record<string, unknown>)[name];
    if (typeof content === 'string') return content;
  }
  throw new Error(`Expected {"${name}": string} in the stored document, got ${JSON.stringify(value)}`);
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
      throw new Error(`Expected an id of 24 hexadecimal digits, got "${value}"`);
    }
    return tag('$oid', value);
  },
  date: (value: unknown) => {
    if (value != null && !(typeof value === 'string' && /^\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}:\d{2}(\.\d{1,3}0*)?([Zz]|[+-]\d{2}:\d{2})$/.test(value))) {
      throw new Error(typeof value === 'string' && /^\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}:\d{2}(\.\d+)?([Zz]|[+-]\d{2}:\d{2})$/.test(value)
        ? `A date holds milliseconds at most, got "${value}"`
        : `Expected a date as RFC 3339 with an offset (Z or +hh:mm), got "${value}"`);
    }
    return tag('$date', value);
  },
  decimal: (value: unknown) => tag('$numberDecimal', value),
  day: (value: unknown) => tag('$date', value === null || value === undefined ? value : `${value}T00:00:00Z`),
  readOid: (value: unknown): unknown => read('$oid', value),
  readDate: (value: unknown): unknown => read('$date', value),
  readDecimal: (value: unknown): unknown => read('$numberDecimal', value),
  readDay: (value: unknown): unknown => {
    const date = read('$date', value);
    if (date === null) return null;
    if (date.length < 10) throw new Error(`Expected a date in the stored document, got ${date}`);
    return date.substring(0, 10);
  },
};
''';

String pythonStoreRuntime = r'''
import re
from typing import Any, Dict, Optional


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
    _DATE_TEXT = re.compile(r"^\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}:\d{2}(\.\d{1,3}0*)?([Zz]|[+-]\d{2}:\d{2})$")
    _TIME_TEXT = re.compile(r"^\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}:\d{2}(\.\d+)?([Zz]|[+-]\d{2}:\d{2})$")

    @staticmethod
    def oid(value: Any) -> Optional[Dict[str, Any]]:
        if value is not None and not (isinstance(value, str) and GLStore._OID_TEXT.match(value)):
            raise ValueError(f'Expected an id of 24 hexadecimal digits, got "{value}"')
        return GLStore._tag("$oid", value)

    @staticmethod
    def date(value: Any) -> Optional[Dict[str, Any]]:
        if value is not None and not (isinstance(value, str) and GLStore._DATE_TEXT.match(value)):
            if isinstance(value, str) and GLStore._TIME_TEXT.match(value):
                raise ValueError(f'A date holds milliseconds at most, got "{value}"')
            raise ValueError(f'Expected a date as RFC 3339 with an offset (Z or +hh:mm), got "{value}"')
        return GLStore._tag("$date", value)

    @staticmethod
    def decimal(value: Any) -> Optional[Dict[str, Any]]:
        return GLStore._tag("$numberDecimal", value)

    @staticmethod
    def day(value: Any) -> Optional[Dict[str, Any]]:
        return GLStore._tag("$date", None if value is None else f"{value}T00:00:00Z")

    @staticmethod
    def read_oid(value: Any) -> Any:
        return GLStore._read("$oid", value)

    @staticmethod
    def read_date(value: Any) -> Any:
        return GLStore._read("$date", value)

    @staticmethod
    def read_decimal(value: Any) -> Any:
        return GLStore._read("$numberDecimal", value)

    @staticmethod
    def read_day(value: Any) -> Any:
        date = GLStore._read("$date", value)
        if date is None:
            return None
        if len(date) < 10:
            raise ValueError(f"Expected a date in the stored document, got {date}")
        return date[:10]

    @staticmethod
    def _tag(tag: str, value: Any) -> Optional[Dict[str, Any]]:
        return None if value is None else {tag: value}

    @staticmethod
    def _read(tag: str, value: Any) -> Optional[str]:
        if value is None:
            return None
        if isinstance(value, dict) and len(value) == 1 and isinstance(value.get(tag), str):
            return value[tag]
        raise ValueError(f'Expected {{"{tag}": string}} in the stored document, got {value!r}')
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
var glDateText = regexp.MustCompile(`^\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}:\d{2}(\.\d{1,3}0*)?([Zz]|[+-]\d{2}:\d{2})$`)
var glTimeText = regexp.MustCompile(`^\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}:\d{2}(\.\d+)?([Zz]|[+-]\d{2}:\d{2})$`)

func GLStoreOid(value any) (any, error) {
	if value != nil {
		if text, ok := value.(string); !ok || !glOidText.MatchString(text) {
			return nil, fmt.Errorf("expected an id of 24 hexadecimal digits, got %q", value)
		}
	}
	return glTagValue("$oid", value)
}

func GLStoreDate(value any) (any, error) {
	if value != nil {
		text, ok := value.(string)
		if !ok || !glDateText.MatchString(text) {
			if ok && glTimeText.MatchString(text) {
				return nil, fmt.Errorf("a date holds milliseconds at most, got %q", text)
			}
			return nil, fmt.Errorf("expected a date as RFC 3339 with an offset (Z or +hh:mm), got %q", value)
		}
	}
	return glTagValue("$date", value)
}

func GLStoreDecimal(value any) (any, error) { return glTagValue("$numberDecimal", value) }

func GLStoreDay(value any) (any, error) {
	if value == nil {
		return nil, nil
	}
	date, ok := value.(string)
	if !ok {
		return nil, fmt.Errorf("expected a date string, got %T", value)
	}
	return glTagValue("$date", date+"T00:00:00Z")
}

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
		return nil, fmt.Errorf("expected a date in the stored document, got %q", text)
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
	return nil, fmt.Errorf("expected {%q: string} in the stored document, got %v", tag, value)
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
