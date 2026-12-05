/// The static files of the Java database client. `GLQuery` writes MongoDB filters.
const javaDataRuntime = <String, String>{
  'GLDbAdapter': r'''
import java.util.Map;

/** Runs a command and returns its result. Values that JSON lacks are Extended JSON tags, such as {"$oid": "..."}. */
public interface GLDbAdapter {
    Map<String, Object> execute(Map<String, Object> command);
}
''',
  'GLDoc': r'''
import java.util.LinkedHashMap;
import java.util.Map;

public final class GLDoc {
    private GLDoc() {
    }

    public static Map<String, Object> of(Object... entries) {
        Map<String, Object> map = new LinkedHashMap<>();
        for (int i = 0; i < entries.length; i += 2) {
            map.put((String) entries[i], entries[i + 1]);
        }
        return map;
    }
}
''',
  'GLDbBinder': r'''
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** Fills the slots of a command template. A slot bound to null removes its key, and a parent left empty with it. */
public final class GLDbBinder {
    private static final String SLOT = "$gl";

    private GLDbBinder() {
    }

    public static Map<String, Object> bind(Map<String, Object> template, Map<String, Object> variables) {
        Map<String, Object> command = new LinkedHashMap<>();
        for (Map.Entry<String, Object> entry : template.entrySet()) {
            Object value = entry.getValue();
            if (value instanceof Map) {
                Map<?, ?> node = (Map<?, ?>) value;
                if (node.containsKey(SLOT)) {
                    value = lookup(variables, (String) node.get(SLOT));
                } else {
                    @SuppressWarnings("unchecked")
                    Map<String, Object> nested = (Map<String, Object>) value;
                    Map<String, Object> bound = bind(nested, variables);
                    value = bound.isEmpty() && !nested.isEmpty() ? null : bound;
                }
            }
            if (value != null) {
                command.put(entry.getKey(), value);
            }
        }
        return command;
    }

    private static Object lookup(Map<String, Object> variables, String path) {
        Object value = variables;
        for (String part : path.split("\\.")) {
            if (value == null) {
                return null;
            }
            value = ((Map<?, ?>) value).get(part);
        }
        return value;
    }

    @SuppressWarnings("unchecked")
    public static List<Map<String, Object>> documents(Map<String, Object> result) {
        return (List<Map<String, Object>>) result.get("documents");
    }
}
''',
  'GLQuery': r'''
import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.function.Function;
import java.util.stream.Collectors;

/** Collects the conditions of a filter. */
public final class GLQuery {
    private final Map<String, Object> conditions = new LinkedHashMap<>();
    private final List<Map<String, Object>> and = new ArrayList<>();
    private final List<Map<String, Object>> nor = new ArrayList<>();

    public static <T> List<Object> list(List<T> values, Function<T, Object> encode) {
        return values.stream().map(value -> {
            if (value == null) {
                throw new IllegalArgumentException("A filter list cannot hold null");
            }
            return encode.apply(value);
        }).collect(Collectors.toList());
    }

    /** An equality, operators on the same field, or both, which are AND-ed. */
    public void field(String key, Object equal, Map<String, Object> operators) {
        if (operators == null) {
            if (equal != null) {
                put(key, equal);
            }
            return;
        }
        if (equal == null) {
            put(key, operators);
            return;
        }
        if (operators.containsKey("$eq")) {
            put(key, operators);
            and.add(Collections.singletonMap(key, equal));
            return;
        }
        Map<String, Object> merged = new LinkedHashMap<>();
        merged.put("$eq", equal);
        merged.putAll(operators);
        put(key, merged);
    }

    public void elementMatch(String key, String operator, Map<String, Object> filter) {
        if (!filter.isEmpty()) {
            put(key, Collections.singletonMap(operator, filter));
        }
    }

    public void and(List<Map<String, Object>> filters) {
        and.addAll(filters);
    }

    /** No alternative matches nothing. */
    public void or(List<Map<String, Object>> filters) {
        Map<String, Object> any = new LinkedHashMap<>();
        if (filters.isEmpty()) {
            any.put("_id", Collections.singletonMap("$in", Collections.emptyList()));
        } else {
            any.put("$or", filters);
        }
        and.add(any);
    }

    public void not(Map<String, Object> filter) {
        nor.add(filter);
    }

    private void put(String key, Object value) {
        if (conditions.containsKey(key)) {
            and.add(Collections.singletonMap(key, value));
        } else {
            conditions.put(key, value);
        }
    }

    public Map<String, Object> toMap() {
        Map<String, Object> query = new LinkedHashMap<>(conditions);
        List<Map<String, Object>> rest = new ArrayList<>();
        for (Map<String, Object> condition : and) {
            Map.Entry<String, Object> only = condition.size() == 1 ? condition.entrySet().iterator().next() : null;
            if (only != null && only.getKey().equals("$or") && !query.containsKey("$or")) {
                query.put("$or", only.getValue());
            } else {
                rest.add(condition);
            }
        }
        if (!rest.isEmpty()) {
            query.put("$and", rest);
        }
        if (!nor.isEmpty()) {
            query.put("$nor", new ArrayList<>(nor));
        }
        return query;
    }
}
''',
  'GraphLinkDataClient': r'''
public class GraphLinkDataClient {
    public final GraphLinkDataQueries queries;

    public GraphLinkDataClient(GLDbAdapter adapter) {
        this.queries = new GraphLinkDataQueries(adapter);
    }
}
''',
};

const javaMongoAdapter = r'''
import com.mongodb.client.FindIterable;
import com.mongodb.client.MongoCollection;
import com.mongodb.client.MongoDatabase;
import org.bson.Document;
import org.bson.types.Decimal128;
import org.bson.types.ObjectId;

import java.math.BigDecimal;
import java.time.OffsetDateTime;
import java.util.ArrayList;
import java.util.Date;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** Runs the commands with the official synchronous driver. */
public class GLMongoAdapter implements GLDbAdapter {
    private final MongoDatabase database;

    public GLMongoAdapter(MongoDatabase database) {
        this.database = database;
    }

    @Override
    public Map<String, Object> execute(Map<String, Object> command) {
        if (command.containsKey("find")) {
            return find(command);
        }
        if (command.containsKey("count")) {
            return result("n", collection(command, "count").countDocuments(filter(command)));
        }
        throw new IllegalArgumentException("Unknown command: " + command.keySet());
    }

    private Map<String, Object> find(Map<String, Object> command) {
        FindIterable<Document> found = collection(command, "find").find(filter(command));
        List<?> sort = (List<?>) command.get("sort");
        if (sort != null) {
            Document ordered = new Document();
            for (Object entry : sort) {
                List<?> pair = (List<?>) entry;
                ordered.append((String) pair.get(0), pair.get(1));
            }
            found.sort(ordered);
        }
        if (command.containsKey("projection")) {
            found.projection(document((Map<?, ?>) command.get("projection")));
        }
        if (command.containsKey("limit")) {
            found.limit(((Number) command.get("limit")).intValue());
        }
        if (command.containsKey("skip")) {
            found.skip(((Number) command.get("skip")).intValue());
        }
        List<Object> documents = new ArrayList<>();
        for (Document document : found) {
            documents.add(row(document));
        }
        return result("documents", documents);
    }

    private static Map<String, Object> result(String key, Object value) {
        Map<String, Object> result = new LinkedHashMap<>();
        result.put(key, value);
        return result;
    }

    private MongoCollection<Document> collection(Map<String, Object> command, String name) {
        return database.getCollection((String) command.get(name));
    }

    private static Document filter(Map<String, Object> command) {
        Map<?, ?> filter = (Map<?, ?>) command.get("filter");
        return filter == null ? new Document() : document(filter);
    }

    private static Document document(Map<?, ?> map) {
        Document document = new Document();
        for (Map.Entry<?, ?> entry : map.entrySet()) {
            document.put((String) entry.getKey(), toBson(entry.getValue()));
        }
        return document;
    }

    private static Object toBson(Object value) {
        if (value instanceof Map) {
            Map<?, ?> map = (Map<?, ?>) value;
            if (map.size() == 1) {
                Map.Entry<?, ?> only = map.entrySet().iterator().next();
                if ("$oid".equals(only.getKey())) {
                    return new ObjectId((String) only.getValue());
                }
                if ("$date".equals(only.getKey())) {
                    return Date.from(OffsetDateTime.parse((String) only.getValue()).toInstant());
                }
                if ("$numberDecimal".equals(only.getKey())) {
                    return new Decimal128(new BigDecimal((String) only.getValue()));
                }
            }
            return document(map);
        }
        if (value instanceof List) {
            List<Object> list = new ArrayList<>();
            for (Object item : (List<?>) value) {
                list.add(toBson(item));
            }
            return list;
        }
        return value;
    }

    private static Object fromBson(Object value) {
        if (value instanceof ObjectId) {
            return result("$oid", ((ObjectId) value).toHexString());
        }
        if (value instanceof Date) {
            return result("$date", ((Date) value).toInstant().toString());
        }
        if (value instanceof Decimal128) {
            return result("$numberDecimal", value.toString());
        }
        if (value instanceof Map) {
            Map<String, Object> map = new LinkedHashMap<>();
            for (Map.Entry<?, ?> entry : ((Map<?, ?>) value).entrySet()) {
                map.put((String) entry.getKey(), fromBson(entry.getValue()));
            }
            return map;
        }
        if (value instanceof List) {
            List<Object> list = new ArrayList<>();
            for (Object item : (List<?>) value) {
                list.add(fromBson(item));
            }
            return list;
        }
        return value;
    }

    @SuppressWarnings("unchecked")
    private static Map<String, Object> row(Document document) {
        return (Map<String, Object>) fromBson(document);
    }
}
''';
