/// The static runtime behind `toStore` / `fromStore`, one per language. Typed values travel as Extended JSON tags:
/// `{"$oid": hex}`, `{"$date": ISO-8601}` and `{"$numberDecimal": string}`. A null value is never tagged. Readers accept
/// exactly the tag they expect and fail on anything else.
library;

String dartStoreRuntime = r'''
class GLStore {
  static Map<String, dynamic>? oid(Object? value) => _tag(r'$oid', value);

  static Map<String, dynamic>? date(Object? value) => _tag(r'$date', value);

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
''';

String javaStoreRuntime = r'''
public final class GLStore {
    private GLStore() {
    }

    public static <T> T element(T value) {
        if (value == null) {
            throw new IllegalArgumentException("Unexpected null element in a non-null list of the stored document");
        }
        return value;
    }

    public static Map<String, Object> oid(Object value) {
        return tag("$oid", value);
    }

    public static Map<String, Object> date(Object value) {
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
    fun oid(value: Any?): Map<String, Any?>? = tag("\$oid", value)

    fun date(value: Any?): Map<String, Any?>? = tag("\$date", value)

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
  oid: (value: unknown) => tag('$oid', value),
  date: (value: unknown) => tag('$date', value),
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
from typing import Any, Dict, Optional


class GLStore:
    @staticmethod
    def oid(value: Any) -> Optional[Dict[str, Any]]:
        return GLStore._tag("$oid", value)

    @staticmethod
    def date(value: Any) -> Optional[Dict[str, Any]]:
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
    public static func known<E: Equatable>(_ value: E, unless unknown: E) throws -> E {
        guard value != unknown else { throw GraphLinkDecodeError("Unknown enum value in the stored document") }
        return value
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
func GLStoreOid(value any) (any, error) { return glTagValue("$oid", value) }

func GLStoreDate(value any) (any, error) { return glTagValue("$date", value) }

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
