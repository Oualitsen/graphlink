/// The static files of the Java database client. `GLQuery` writes MongoDB filters.
const javaDataRuntime = <String, String>{
  'GLDbAdapter': r'''
import java.util.Map;

/**
 * Runs a command and returns its result. Values that JSON lacks are Extended JSON tags, such as {"$oid": "..."}.
 * A command written in the schema arrives as {"native": <command>} in MongoDB's own words; an adapter you write must
 * handle it too. find and aggregate return {"documents": [...]}, distinct {"values": [...]}, count {"n": ...}, update
 * {"matched", "modified", "upsertedId"}, delete {"deleted"} and findAndModify {"document"}.
 */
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
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** Fills the slots of a command template. A slot bound to null removes its key, and a parent left empty with it. */
public final class GLDbBinder {
    private static final String SLOT = "$gl";
    private static final String LITERAL = "$glLiteral";
    private static final Object ABSENT = new Object();

    private GLDbBinder() {
    }

    public static Map<String, Object> bind(Map<String, Object> template, Map<String, Object> variables) {
        Map<String, Object> command = new LinkedHashMap<>();
        for (Map.Entry<String, Object> entry : template.entrySet()) {
            Object value = resolve(entry.getValue(), variables);
            if (value != ABSENT) {
                command.put(entry.getKey(), value);
            }
        }
        return command;
    }

    @SuppressWarnings("unchecked")
    private static Object resolve(Object value, Map<String, Object> variables) {
        if (value instanceof Map) {
            Map<?, ?> node = (Map<?, ?>) value;
            if (node.containsKey(SLOT)) {
                Object found = lookup(variables, (String) node.get(SLOT));
                if (found == null) {
                    return ABSENT;
                }
                return node.containsKey(LITERAL) ? Collections.singletonMap("$literal", found) : found;
            }
            Map<String, Object> bound = bind((Map<String, Object>) value, variables);
            return bound.isEmpty() && !node.isEmpty() ? ABSENT : bound;
        }
        if (value instanceof List) {
            List<?> items = (List<?>) value;
            List<Object> bound = new ArrayList<>();
            for (Object item : items) {
                Object resolved = resolve(item, variables);
                if (resolved != ABSENT) {
                    bound.add(resolved);
                }
            }
            return bound.isEmpty() && !items.isEmpty() ? ABSENT : bound;
        }
        return value;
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

    /** A part of a write: in its one statement under statements, or in the command itself when statements is null. */
    public static Object part(Map<String, Object> command, String statements, String key) {
        Object holder = command;
        if (statements != null) {
            List<?> list = (List<?>) command.get(statements);
            holder = list == null ? null : list.get(0);
        }
        return holder == null ? null : ((Map<?, ?>) holder).get(key);
    }

    public static void requireFilter(Object filter, String operation) {
        if (filter == null || GLQuery.matchesAll((Map<?, ?>) filter)) {
            throw new GLDbException(operation + ": the filter is empty or matches every document");
        }
    }

    /** Empty: no update at all, no stage, or only operators without a field. */
    public static void requireUpdate(Object update, String operation) {
        boolean empty = update == null
                || update instanceof List && ((List<?>) update).isEmpty()
                || update instanceof Map && ((Map<?, ?>) update).values().stream()
                        .allMatch(value -> value instanceof Map && ((Map<?, ?>) value).isEmpty());
        if (empty) {
            throw new GLDbException(operation + ": the update changes nothing");
        }
    }

    /**
     * The options of a read, refused when a limit or a skip is negative or the time zone is empty. A sort, or a page
     * without one, ends with the tie breakers: equal sort keys have no order of their own, so pages would overlap.
     */
    public static Map<String, Object> options(Map<String, Object> store, List<?> tieBreakers) {
        if (store == null) {
            return null;
        }
        for (String name : new String[] {"limit", "skip"}) {
            Object value = store.get(name);
            if (value != null && ((Number) value).longValue() < 0) {
                throw new GLDbException("options." + name + " cannot be negative");
            }
        }
        if ("".equals(store.get("timezone"))) {
            throw new GLDbException("options.timezone cannot be empty");
        }
        List<Object> ordered = new ArrayList<>();
        if (store.get("sort") instanceof List) {
            ordered.addAll((List<?>) store.get("sort"));
        }
        if (ordered.isEmpty() && store.get("limit") == null && store.get("skip") == null) {
            return store;
        }
        Set<Object> used = new HashSet<>();
        for (Object pair : ordered) {
            used.add(((List<?>) pair).get(0));
        }
        for (Object tie : tieBreakers) {
            if (!used.contains(((List<?>) tie).get(0))) {
                ordered.add(tie);
            }
        }
        Map<String, Object> result = new LinkedHashMap<>(store);
        result.put("sort", ordered);
        return result;
    }

    public static boolean noRows(Map<String, Object> store) {
        return store != null && store.get("limit") != null && ((Number) store.get("limit")).longValue() == 0;
    }

    /**
     * An upsert may insert: the document it inserts must hold the required paths, or no read can decode it. A path is
     * held when the update writes it or a path under it, or the filter says it equals a value.
     */
    public static void requireInsertable(Map<String, Object> filter, Map<String, Object> update, List<?> required, String operation) {
        Set<String> removing = new HashSet<>(Arrays.asList("$unset", "$pull", "$pullAll", "$pop"));
        Set<String> written = new HashSet<>();
        equalities(filter, written);
        for (Map.Entry<String, Object> entry : update.entrySet()) {
            if (!removing.contains(entry.getKey()) && entry.getValue() instanceof Map) {
                for (Object key : ((Map<?, ?>) entry.getValue()).keySet()) {
                    written.add((String) key);
                }
            }
        }
        List<String> missing = new ArrayList<>();
        for (Object requiredPath : required) {
            String path = (String) requiredPath;
            boolean held = false;
            for (String key : written) {
                held = held || key.equals(path) || key.startsWith(path + ".");
            }
            if (!held) {
                missing.add(path);
            }
        }
        if (!missing.isEmpty()) {
            throw new GLDbException(operation + ": an inserted document would miss " + String.join(", ", missing));
        }
    }

    private static void equalities(Map<?, ?> filter, Set<String> out) {
        if (filter == null) {
            return;
        }
        for (Map.Entry<?, ?> entry : filter.entrySet()) {
            String key = (String) entry.getKey();
            Object value = entry.getValue();
            if (key.equals("$and")) {
                for (Object part : (List<?>) value) {
                    equalities((Map<?, ?>) part, out);
                }
            } else if (!key.startsWith("$")) {
                boolean tag = value instanceof Map && ((Map<?, ?>) value).size() == 1
                        && Arrays.asList("$oid", "$date", "$numberDecimal", "$numberLong", "$numberInt", "$numberDouble").contains(((Map<?, ?>) value).keySet().iterator().next());
                boolean operators = value instanceof Map && !tag && !((Map<?, ?>) value).isEmpty()
                        && ((Map<?, ?>) value).keySet().stream().allMatch(name -> ((String) name).startsWith("$"));
                if (!operators || ((Map<?, ?>) value).get("$eq") != null) {
                    out.add(key);
                }
            }
        }
    }

    public static Object sortDocument(Object pairs) {
        if (!(pairs instanceof List)) {
            return null;
        }
        Map<String, Object> sorted = new LinkedHashMap<>();
        for (Object pair : (List<?>) pairs) {
            List<?> entry = (List<?>) pair;
            sorted.put((String) entry.get(0), entry.get(1));
        }
        return sorted.isEmpty() ? null : sorted;
    }

    @SuppressWarnings("unchecked")
    public static Map<String, Object> document(Map<String, Object> result) {
        return (Map<String, Object>) result.get("document");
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
import java.util.stream.Stream;

/** Collects the conditions of a filter. */
public final class GLQuery {
    private final Map<String, Object> conditions = new LinkedHashMap<>();
    private final List<Map<String, Object>> and = new ArrayList<>();
    private final List<Map<String, Object>> nor = new ArrayList<>();

    public static <T> List<Object> list(List<T> values, Function<T, Object> encode) {
        return values.stream().map(value -> {
            if (value == null) {
                throw new GLDbException("A filter list cannot hold null");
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
        for (Map<String, Object> filter : filters) {
            if (!filter.isEmpty()) {
                and.add(filter);
            }
        }
    }

    /** No alternative matches nothing; an alternative without conditions matches everything, so nothing is added. */
    public void or(List<Map<String, Object>> filters) {
        if (filters.stream().anyMatch(Map::isEmpty)) {
            return;
        }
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

    /** True when the conditions alone show that every document matches: none at all, or such as {"$nin": []}. */
    public static boolean matchesAll(Map<?, ?> filter) {
        return filter.entrySet().stream().allMatch(entry -> alwaysTrue((String) entry.getKey(), entry.getValue()));
    }

    private static boolean matchesNone(Map<?, ?> filter) {
        return filter.entrySet().stream().anyMatch(entry -> alwaysFalse((String) entry.getKey(), entry.getValue()));
    }

    private static boolean alwaysTrue(String key, Object value) {
        switch (key) {
            case "$and":
                return filters(value).allMatch(GLQuery::matchesAll);
            case "$or":
                return filters(value).anyMatch(GLQuery::matchesAll);
            case "$nor":
                return filters(value).allMatch(GLQuery::matchesNone);
            default:
                if (!(value instanceof Map) || ((Map<?, ?>) value).isEmpty()) {
                    return false;
                }
                return ((Map<?, ?>) value).entrySet().stream()
                        .allMatch(operator -> operator.getKey().equals("$nin") && isEmptyList(operator.getValue()));
        }
    }

    private static boolean alwaysFalse(String key, Object value) {
        switch (key) {
            case "$and":
                return filters(value).anyMatch(GLQuery::matchesNone);
            case "$or":
                return filters(value).allMatch(GLQuery::matchesNone);
            case "$nor":
                return filters(value).anyMatch(GLQuery::matchesAll);
            default:
                return value instanceof Map
                        && (isEmptyList(((Map<?, ?>) value).get("$in")) || isEmptyList(((Map<?, ?>) value).get("$all")));
        }
    }

    private static Stream<Map<?, ?>> filters(Object value) {
        return ((List<?>) value).stream().map(filter -> (Map<?, ?>) filter);
    }

    private static boolean isEmptyList(Object value) {
        return value instanceof List && ((List<?>) value).isEmpty();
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
  'GLUpdate': r'''
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.function.Consumer;
import java.util.stream.Collectors;

/** Collects the changes of a patch. One patch changes a field once. */
public final class GLUpdate {
    private final Map<String, Map<String, Object>> operators = new LinkedHashMap<>();
    private final Set<String> paths = new HashSet<>();
    private final List<Map<String, Object>> arrayFilters = new ArrayList<>();
    private final List<String> lists = new ArrayList<>();
    private String edited;
    private int elements;
    private int changes;

    public void add(String operator, String path, Object value) {
        if (elements > 0 && operator.equals("$setOnInsert")) {
            throw new GLDbException("setOnInsert cannot change an element of '" + path + "'");
        }
        claim(path);
        changes++;
        operators.computeIfAbsent(operator, key -> new LinkedHashMap<>()).put(path, value);
    }

    private void claim(String path) {
        if (!paths.add(path)) {
            throw new GLDbException("The patch changes '" + path + "' twice");
        }
    }

    /** Changes the elements of the list at path that match the filter. */
    public void edit(String path, Map<String, Object> filter, Consumer<String> patch) {
        if (GLQuery.matchesAll(filter)) {
            throw new GLDbException(
                    "The element filter of '" + path + "' is empty or matches every element: use updateAll");
        }
        claim(path);
        if (edited == null) edited = path;
        String identifier = "e" + arrayFilters.size();
        arrayFilters.add(prefixed(filter, identifier + "."));
        element(path, path + ".$[" + identifier + "].", patch);
    }

    /** Changes every element of the list at path. */
    public void editAll(String path, Consumer<String> patch) {
        claim(path);
        if (edited == null) edited = path;
        String identifier = "e" + arrayFilters.size();
        arrayFilters.add(Collections.singletonMap(identifier, Collections.singletonMap("$type", "object")));
        element(path, path + ".$[" + identifier + "].", patch);
    }

    /** An upsert may insert, and an insert has no element to change. */
    public void refuseInsert(String operation) {
        if (edited != null) {
            throw new GLDbException(operation + ": an element edit cannot be inserted; use an update for '" + edited + "'");
        }
    }

    /** The list at path is optional: a document or an element without it has nothing to change, and is not matched. */
    public void requireList(String path) {
        int at = path.lastIndexOf(".$[");
        if (at < 0) {
            lists.add(path);
            return;
        }
        int end = path.indexOf(']', at);
        String identifier = path.substring(at + 3, end);
        int index = Integer.parseInt(identifier.substring(1));
        Map<String, Object> condition = Collections.singletonMap(
                identifier + "." + path.substring(end + 2), Collections.singletonMap("$type", "array"));
        arrayFilters.set(index, Collections.singletonMap("$and", Arrays.asList(arrayFilters.get(index), condition)));
    }

    /** The filter of the document, with the lists it must hold. */
    public Map<String, Object> guard(Map<String, Object> filter) {
        List<Object> parts = new ArrayList<>();
        if (filter != null && !filter.isEmpty()) {
            parts.add(filter);
        }
        for (String list : lists) {
            parts.add(Collections.singletonMap(list, Collections.singletonMap("$type", "array")));
        }
        if (parts.isEmpty()) {
            return filter;
        }
        @SuppressWarnings("unchecked")
        Map<String, Object> only = parts.size() == 1 ? (Map<String, Object>) parts.get(0) : null;
        return only != null ? only : Collections.singletonMap("$and", parts);
    }

    private void element(String path, String prefix, Consumer<String> patch) {
        int before = changes;
        elements++;
        patch.accept(prefix);
        elements--;
        if (changes == before) {
            throw new GLDbException("The element patch of '" + path + "' changes nothing");
        }
    }

    /** The keys of a filter name fields of the element; the logical operators hold more filters. */
    private static Map<String, Object> prefixed(Map<?, ?> filter, String prefix) {
        Map<String, Object> result = new LinkedHashMap<>();
        filter.forEach((key, value) -> {
            String name = (String) key;
            if (name.startsWith("$")) {
                result.put(name, ((List<?>) value).stream()
                        .map(child -> prefixed((Map<?, ?>) child, prefix))
                        .collect(Collectors.toList()));
            } else {
                result.put(prefix + name, value);
            }
        });
        return result;
    }

    /** One filter per edit, in the order of their identifiers; null when there is none. */
    public List<Map<String, Object>> arrayFilters() {
        return arrayFilters.isEmpty() ? null : arrayFilters;
    }

    /** Writes the columns of an object: the ones the document holds are set, the others are removed. */
    public void replace(String set, String unset, String prefix, Map<String, Object> document, String[] columns) {
        for (String column : columns) {
            if (document.containsKey(column)) {
                add(set, prefix + column, document.get(column));
            } else {
                add(unset, prefix + column, "");
            }
        }
    }

    public void addEach(String operator, String path, List<Object> values) {
        add(operator, path, Collections.singletonMap("$each", values));
    }

    public Map<String, Object> toMap() {
        if (operators.isEmpty()) {
            throw new GLDbException("The patch changes nothing");
        }
        return new LinkedHashMap<String, Object>(operators);
    }
}
''',
};

/// Written only when the client calls resolvers.
const javaResolverRuntime = <String, String>{
  'GLDbContext': r'''
/**
 * What a resolver gets besides the keys. Read with `rows`, which resolves nothing. `client` is for a value computed from
 * resolved fields. `selection` says what the operation selects under the field.
 */
public final class GLDbContext {
    public final GraphLinkDataClient client;
    public final GraphLinkDataRows rows;
    public final GLSelection selection;

    public GLDbContext(GraphLinkDataClient client, GraphLinkDataRows rows, GLSelection selection) {
        this.client = client;
        this.rows = rows;
        this.selection = selection;
    }
}
''',
  'GLSelection': r'''
import java.util.Collection;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.stream.Collectors;

/** The selected paths, each with its stored path: null for what is not stored with the target. */
public final class GLSelection {
    private final Map<String, String> paths = new LinkedHashMap<>();

    public GLSelection(Map<String, Object> paths) {
        paths.forEach((path, stored) -> this.paths.put(path, (String) stored));
    }

    public Collection<String> paths() {
        return Collections.unmodifiableSet(paths.keySet());
    }

    public List<String> storePaths() {
        return paths.values().stream().filter(Objects::nonNull).collect(Collectors.toList());
    }

    public String storeName(String path) {
        return paths.get(path);
    }

    public boolean contains(String path) {
        return paths.containsKey(path);
    }
}
''',
  'GLResolveException': r'''
/** A resolved field could not be filled. */
public class GLResolveException extends RuntimeException {
    public GLResolveException(String message) {
        super(message);
    }
}
''',
  'GLResolutionPath': r'''
import java.util.ArrayList;
import java.util.Collection;
import java.util.Collections;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;

/** The resolved fields being filled above a read, with their keys. */
public final class GLResolutionPath {
    public static final GLResolutionPath NONE =
            new GLResolutionPath(Collections.<String>emptyList(), Collections.<Set<Object>>emptyList());

    private final List<String> fields;
    private final List<Set<Object>> keys;

    private GLResolutionPath(List<String> fields, List<Set<Object>> keys) {
        this.fields = fields;
        this.keys = keys;
    }

    public GLResolutionPath with(String field, Collection<?> asked) {
        List<String> nextFields = new ArrayList<>(fields);
        List<Set<Object>> nextKeys = new ArrayList<>(keys);
        nextFields.add(field);
        nextKeys.add(new LinkedHashSet<Object>(asked));
        return new GLResolutionPath(nextFields, nextKeys);
    }

    /** Fails when one of [asked] is already being resolved above: a resolver read it through the client. */
    public void check(String field, Collection<?> asked) {
        for (int i = 0; i < fields.size(); i++) {
            if (!fields.get(i).equals(field)) {
                continue;
            }
            for (Object key : asked) {
                if (keys.get(i).contains(key)) {
                    throw new GLResolveException(field + " resolves back into itself for key " + key + ": "
                            + describe(key) + ". Read with context.rows.");
                }
            }
        }
    }

    private String describe(Object key) {
        StringBuilder path = new StringBuilder();
        for (int i = 0; i < fields.size(); i++) {
            Object shown = keys.get(i).contains(key) || keys.get(i).isEmpty() ? key : keys.get(i).iterator().next();
            path.append(i == 0 ? "" : " → ").append(fields.get(i)).append('[').append(shown).append(']');
        }
        return path.toString();
    }
}
''',
  'GLResolving': r'''
import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.function.BiFunction;
import java.util.function.Function;

/** Fills resolved fields into stored documents: one call per field and level, with every distinct key. */
public final class GLResolving {
    private GLResolving() {
    }

    public static List<Map<String, Object>> copies(List<Map<String, Object>> documents) {
        List<Map<String, Object>> copies = new ArrayList<>(documents.size());
        for (Map<String, Object> document : documents) {
            copies.add(new LinkedHashMap<>(document));
        }
        return copies;
    }

    /** Returns the resolution path below the field. */
    public static <K> GLResolutionPath resolve(List<Map<String, Object>> documents, String field, String name,
            GLResolutionPath inherited, GLResolutionPath above, Function<Map<String, Object>, K> key,
            BiFunction<List<K>, GLResolutionPath, Map<K, ?>> resolver, Function<K, Object> missing) {
        List<K> keys = new ArrayList<>(documents.size());
        Set<K> distinct = new LinkedHashSet<>();
        for (Map<String, Object> document : documents) {
            K value = key.apply(document);
            keys.add(value);
            if (value != null) {
                distinct.add(value);
            }
        }
        inherited.check(name, distinct);
        GLResolutionPath below = above.with(name, distinct);
        Map<K, ?> found = distinct.isEmpty() ? Collections.<K, Object>emptyMap() : resolver.apply(new ArrayList<>(distinct), below);
        for (int i = 0; i < documents.size(); i++) {
            K value = keys.get(i);
            Object resolved = value == null ? null : found.get(value);
            documents.get(i).put(field, resolved == null ? missing.apply(value) : resolved);
        }
        return below;
    }

    /** The documents a resolved field holds, in whatever lists. */
    public static List<Map<String, Object>> documents(List<Map<String, Object>> parents, String field) {
        List<Map<String, Object>> found = new ArrayList<>();
        for (Map<String, Object> parent : parents) {
            addDocuments(parent.get(field), found);
        }
        return found;
    }

    @SuppressWarnings("unchecked")
    private static void addDocuments(Object value, List<Map<String, Object>> found) {
        if (value instanceof List) {
            for (Object element : (List<?>) value) {
                addDocuments(element, found);
            }
        } else if (value instanceof Map) {
            found.add((Map<String, Object>) value);
        }
    }

    public static <K, V> Map<K, Object> stored(Map<K, V> found, Function<V, Object> store) {
        Map<K, Object> stored = new LinkedHashMap<>();
        found.forEach((key, value) -> stored.put(key, value == null ? null : store.apply(value)));
        return stored;
    }

    @SuppressWarnings("unchecked")
    public static <K> Map<K, Object> groupMany(List<Map<String, Object>> rows, Function<Map<String, Object>, K> key) {
        Map<K, Object> found = new LinkedHashMap<>();
        for (Map<String, Object> row : rows) {
            ((List<Object>) found.computeIfAbsent(key.apply(row), k -> new ArrayList<>())).add(row);
        }
        return found;
    }

    public static <K> Map<K, Object> groupOne(List<Map<String, Object>> rows, Function<Map<String, Object>, K> key,
            String field) {
        Map<K, Object> found = new LinkedHashMap<>();
        for (Map<String, Object> row : rows) {
            K value = key.apply(row);
            if (found.put(value, row) != null) {
                throw new GLResolveException(field + " has more than one value for " + value);
            }
        }
        return found;
    }

    /** One call per key. */
    public static <K, V> Map<K, V> each(List<K> keys, Function<K, V> resolver) {
        Map<K, V> found = new LinkedHashMap<>();
        for (K key : keys) {
            found.put(key, resolver.apply(key));
        }
        return found;
    }

    public static <K> Function<K, Object> required(String field) {
        return key -> {
            throw new GLResolveException(field + (key == null ? " has a null key" : " has no value for " + key));
        };
    }
}
''',
};

const javaMongoAdapter = r'''
import com.mongodb.client.AggregateIterable;
import com.mongodb.client.FindIterable;
import com.mongodb.client.MongoCollection;
import com.mongodb.client.MongoDatabase;
import com.mongodb.ErrorCategory;
import com.mongodb.MongoBulkWriteException;
import com.mongodb.MongoException;
import com.mongodb.bulk.BulkWriteError;
import com.mongodb.client.model.CountOptions;
import com.mongodb.client.model.FindOneAndDeleteOptions;
import com.mongodb.client.model.FindOneAndUpdateOptions;
import com.mongodb.client.model.ReturnDocument;
import com.mongodb.client.model.UpdateOptions;
import com.mongodb.client.result.UpdateResult;
import org.bson.BsonDocument;
import org.bson.BsonValue;
import org.bson.Document;
import org.bson.codecs.DecoderContext;
import org.bson.codecs.DocumentCodec;
import org.bson.types.Decimal128;
import org.bson.types.ObjectId;

import java.math.BigDecimal;
import java.time.DateTimeException;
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
        try {
            return run(command);
        } catch (GLDbException error) {
            throw error;
        } catch (MongoException error) {
            throw new GLDbException(error.getMessage(), kind(error), error);
        } catch (IllegalArgumentException | DateTimeException | ClassCastException error) {
            throw new GLDbException(error.getMessage(), GLDbErrorKind.INVALID_ARGUMENT, error);
        } catch (RuntimeException error) {
            throw new GLDbException(String.valueOf(error.getMessage()), GLDbErrorKind.DATABASE, error);
        }
    }

    private static GLDbErrorKind kind(MongoException error) {
        if (error instanceof MongoBulkWriteException) {
            for (BulkWriteError failed : ((MongoBulkWriteException) error).getWriteErrors()) {
                if (failed.getCategory() == ErrorCategory.DUPLICATE_KEY) {
                    return GLDbErrorKind.DUPLICATE_KEY;
                }
            }
        }
        return ErrorCategory.fromErrorCode(error.getCode()) == ErrorCategory.DUPLICATE_KEY
                ? GLDbErrorKind.DUPLICATE_KEY : GLDbErrorKind.DATABASE;
    }

    @SuppressWarnings("unchecked")
    private Map<String, Object> run(Map<String, Object> command) {
        if (command.containsKey("native")) {
            return nativeCommand((Map<String, Object>) command.get("native"));
        }
        if (command.containsKey("find")) {
            return find(command);
        }
        if (command.containsKey("count")) {
            return result("n", collection(command, "count").countDocuments(filter(command)));
        }
        if (command.containsKey("insertOne")) {
            Document document = document((Map<?, ?>) command.get("document"));
            collection(command, "insertOne").insertOne(document);
            return result("insertedId", fromBson(document.get("_id")));
        }
        if (command.containsKey("insertMany")) {
            return insertMany(command);
        }
        if (command.containsKey("updateMany")) {
            return updateMany(command);
        }
        if (command.containsKey("deleteMany")) {
            return result("deleted", collection(command, "deleteMany").deleteMany(filter(command)).getDeletedCount());
        }
        if (command.containsKey("findOneAndUpdate")) {
            FindOneAndUpdateOptions options = new FindOneAndUpdateOptions().returnDocument(ReturnDocument.AFTER)
                    .sort(sort(command)).projection(projection(command));
            if (command.get("arrayFilters") != null) {
                options.arrayFilters(documents(command.get("arrayFilters")));
            }
            return one(collection(command, "findOneAndUpdate").findOneAndUpdate(filter(command), update(command), options));
        }
        if (command.containsKey("findOneAndDelete")) {
            FindOneAndDeleteOptions options = new FindOneAndDeleteOptions()
                    .sort(sort(command)).projection(projection(command));
            return one(collection(command, "findOneAndDelete").findOneAndDelete(filter(command), options));
        }
        throw new GLDbException("Unknown command: " + command.keySet());
    }

    private Map<String, Object> nativeCommand(Map<String, Object> command) {
        if (command.containsKey("findAndModify")) {
            return findAndModify(command);
        }
        if (command.containsKey("update")) {
            return nativeUpdate(command);
        }
        if (command.containsKey("delete")) {
            Map<?, ?> statement = (Map<?, ?>) ((List<?>) command.get("deletes")).get(0);
            MongoCollection<Document> collection = collection(command, "delete");
            Document filter = optional(statement.get("q"));
            boolean one = ((Number) statement.get("limit")).intValue() == 1;
            return result("deleted", (one ? collection.deleteOne(filter) : collection.deleteMany(filter)).getDeletedCount());
        }
        if (command.containsKey("find")) {
            FindIterable<Document> found = collection(command, "find").find(filter(command));
            if (command.get("sort") != null) {
                found.sort(document((Map<?, ?>) command.get("sort")));
            }
            found.projection(projection(command));
            if (command.containsKey("limit")) {
                found.limit(((Number) command.get("limit")).intValue());
            }
            if (command.containsKey("skip")) {
                found.skip(((Number) command.get("skip")).intValue());
            }
            return result("documents", rows(found));
        }
        if (command.containsKey("aggregate")) {
            List<Document> pipeline = new ArrayList<>();
            for (Object stage : (List<?>) command.get("pipeline")) {
                pipeline.add(document((Map<?, ?>) stage));
            }
            AggregateIterable<Document> aggregated = collection(command, "aggregate").aggregate(pipeline);
            if (Boolean.TRUE.equals(command.get("allowDiskUse"))) {
                aggregated.allowDiskUse(true);
            }
            return result("documents", rows(aggregated));
        }
        if (command.containsKey("distinct")) {
            List<Object> values = new ArrayList<>();
            for (BsonValue value : collection(command, "distinct")
                    .distinct((String) command.get("key"), query(command), BsonValue.class)) {
                values.add(fromBson(value(value)));
            }
            return result("values", values);
        }
        if (command.containsKey("count")) {
            CountOptions options = new CountOptions();
            if (command.containsKey("limit")) {
                options.limit(((Number) command.get("limit")).intValue());
            }
            if (command.containsKey("skip")) {
                options.skip(((Number) command.get("skip")).intValue());
            }
            return result("n", collection(command, "count").countDocuments(query(command), options));
        }
        throw new GLDbException("Unknown native command: " + command.keySet());
    }

    private Map<String, Object> nativeUpdate(Map<String, Object> command) {
        Map<?, ?> statement = (Map<?, ?>) ((List<?>) command.get("updates")).get(0);
        MongoCollection<Document> collection = collection(command, "update");
        Document filter = optional(statement.get("q"));
        boolean many = Boolean.TRUE.equals(statement.get("multi"));
        UpdateOptions options = new UpdateOptions().upsert(Boolean.TRUE.equals(statement.get("upsert")));
        if (statement.get("arrayFilters") != null) {
            options.arrayFilters(documents(statement.get("arrayFilters")));
        }
        Object update = statement.get("u");
        UpdateResult updated;
        if (update instanceof List) {
            List<Document> stages = documents(update);
            updated = many ? collection.updateMany(filter, stages, options) : collection.updateOne(filter, stages, options);
        } else {
            Document changes = optional(update);
            updated = many ? collection.updateMany(filter, changes, options) : collection.updateOne(filter, changes, options);
        }
        return updated(updated);
    }

    private Map<String, Object> findAndModify(Map<String, Object> command) {
        MongoCollection<Document> collection = collection(command, "findAndModify");
        Document filter = query(command);
        Document sort = command.get("sort") == null ? null : document((Map<?, ?>) command.get("sort"));
        Document fields = command.get("fields") == null ? null : document((Map<?, ?>) command.get("fields"));
        if (Boolean.TRUE.equals(command.get("remove"))) {
            return one(collection.findOneAndDelete(filter, new FindOneAndDeleteOptions().sort(sort).projection(fields)));
        }
        FindOneAndUpdateOptions options = new FindOneAndUpdateOptions().sort(sort).projection(fields)
                .upsert(Boolean.TRUE.equals(command.get("upsert")))
                .returnDocument(Boolean.TRUE.equals(command.get("new")) ? ReturnDocument.AFTER : ReturnDocument.BEFORE);
        if (command.get("arrayFilters") != null) {
            options.arrayFilters(documents(command.get("arrayFilters")));
        }
        Object update = command.get("update");
        return one(update instanceof List
                ? collection.findOneAndUpdate(filter, documents(update), options)
                : collection.findOneAndUpdate(filter, optional(update), options));
    }

    private static Document optional(Object map) {
        return map == null ? new Document() : document((Map<?, ?>) map);
    }

    private static List<Document> documents(Object maps) {
        List<Document> documents = new ArrayList<>();
        for (Object map : (List<?>) maps) {
            documents.add(document((Map<?, ?>) map));
        }
        return documents;
    }

    private static List<Object> rows(Iterable<Document> found) {
        List<Object> documents = new ArrayList<>();
        for (Document document : found) {
            documents.add(row(document));
        }
        return documents;
    }

    private static Document query(Map<String, Object> command) {
        Map<?, ?> query = (Map<?, ?>) command.get("query");
        return query == null ? new Document() : document(query);
    }

    private Map<String, Object> find(Map<String, Object> command) {
        FindIterable<Document> found = collection(command, "find").find(filter(command));
        found.sort(sort(command)).projection(projection(command));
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

    private Map<String, Object> insertMany(Map<String, Object> command) {
        List<Document> documents = new ArrayList<>();
        for (Object document : (List<?>) command.get("documents")) {
            documents.add(document((Map<?, ?>) document));
        }
        try {
            collection(command, "insertMany").insertMany(documents);
        } catch (MongoBulkWriteException error) {
            int written = error.getWriteResult().getInsertedCount();
            List<Object> writtenIds = new ArrayList<>();
            for (Document document : documents.subList(0, written)) {
                writtenIds.add(plainId(document.get("_id")));
            }
            throw new GLDbException("insertMany failed after " + written + " of " + documents.size() + " documents: " + error.getMessage(),
                    writtenIds, kind(error), error);
        }
        List<Object> ids = new ArrayList<>();
        for (Document document : documents) {
            ids.add(fromBson(document.get("_id")));
        }
        return result("insertedIds", ids);
    }

    private Map<String, Object> updateMany(Map<String, Object> command) {
        UpdateOptions options = new UpdateOptions().upsert(Boolean.TRUE.equals(command.get("upsert")));
        if (command.get("arrayFilters") != null) {
            options.arrayFilters(documents(command.get("arrayFilters")));
        }
        return updated(collection(command, "updateMany").updateMany(filter(command), update(command), options));
    }

    private static Map<String, Object> updated(UpdateResult updated) {
        Map<String, Object> result = result("matched", updated.getMatchedCount());
        result.put("modified", updated.getModifiedCount());
        if (updated.getUpsertedId() != null) {
            result.put("upsertedId", fromBson(value(updated.getUpsertedId())));
        }
        return result;
    }

    private static Object value(BsonValue value) {
        if (value == null || value.isNull()) {
            return null;
        }
        return new DocumentCodec()
                .decode(new BsonDocument("value", value).asBsonReader(), DecoderContext.builder().build())
                .get("value");
    }

    private static Map<String, Object> one(Document found) {
        return result("document", found == null ? null : row(found));
    }

    private static Document sort(Map<String, Object> command) {
        List<?> sort = (List<?>) command.get("sort");
        if (sort == null) {
            return null;
        }
        Document ordered = new Document();
        for (Object entry : sort) {
            List<?> pair = (List<?>) entry;
            ordered.append((String) pair.get(0), pair.get(1));
        }
        return ordered;
    }

    private static Document projection(Map<String, Object> command) {
        Map<?, ?> projection = (Map<?, ?>) command.get("projection");
        return projection == null ? null : document(projection);
    }

    private static Document update(Map<String, Object> command) {
        return document((Map<?, ?>) command.get("update"));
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
                if ("$numberLong".equals(only.getKey())) {
                    return Long.parseLong((String) only.getValue());
                }
                if ("$numberInt".equals(only.getKey())) {
                    return Integer.parseInt((String) only.getValue());
                }
                if ("$numberDouble".equals(only.getKey())) {
                    return Double.parseDouble((String) only.getValue());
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

    private static Object plainId(Object id) {
        return id instanceof ObjectId ? ((ObjectId) id).toHexString() : id;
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
