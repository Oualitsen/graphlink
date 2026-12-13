package dev.graphlink.data;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import dev.graphlink.data.generated.client.GLDbErrorKind;
import dev.graphlink.data.generated.client.GLDbException;
import dev.graphlink.data.generated.types.Appointment;
import dev.graphlink.data.generated.types.Counter;
import dev.graphlink.data.generated.types.Customer;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.TestFactory;

import java.io.File;
import java.io.IOException;
import java.math.BigDecimal;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.function.Function;
import java.util.stream.Stream;
import java.util.stream.StreamSupport;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

class StoreSerializationTest {
    private static final ObjectMapper MAPPER = new ObjectMapper();

    private static final class Model {
        final Function<Map<String, Object>, Object> fromStore;
        final Function<Object, Map<String, Object>> toStore;
        final Function<Object, Map<String, Object>> toJson;
        final Function<Map<String, Object>, Object> fromJson;

        @SuppressWarnings("unchecked")
        <T> Model(Function<Map<String, Object>, T> fromStore, Function<T, Map<String, Object>> toStore,
                  Function<Map<String, Object>, T> fromJson, Function<T, Map<String, Object>> toJson) {
            this.fromStore = fromStore::apply;
            this.toStore = value -> toStore.apply((T) value);
            this.fromJson = fromJson::apply;
            this.toJson = value -> toJson.apply((T) value);
        }
    }

    private static final Map<String, Model> MODELS = new LinkedHashMap<>();

    static {
        MODELS.put("Customer", new Model(Customer::fromStore, Customer::toStore, Customer::fromJson, Customer::toJson));
        MODELS.put("Appointment", new Model(Appointment::fromStore, Appointment::toStore, Appointment::fromJson, Appointment::toJson));
        MODELS.put("Counter", new Model(Counter::fromStore, Counter::toStore, Counter::fromJson, Counter::toJson));
    }

    private static Stream<JsonNode> cases(String section) throws IOException {
        JsonNode table = MAPPER.readTree(new File(System.getenv().getOrDefault("FIXTURES", "../fixtures/store_cases.json")));
        return StreamSupport.stream(table.get(section).spliterator(), false);
    }

    @TestFactory
    Stream<DynamicTest> documentsRoundTrip() throws IOException {
        return cases("cases").map(c -> DynamicTest.dynamicTest(c.get("name").asText(), () -> {
            Model model = MODELS.get(c.get("type").asText());
            Object value = model.fromStore.apply(map(c.get("store")));
            Object expectedStore = normalize(map(c.has("toStore") ? c.get("toStore") : c.get("store")));
            Object expectedJson = normalize(map(c.get("json")));

            assertEquals(expectedStore, normalize(wire(model.toStore.apply(value))), "toStore");
            assertEquals(expectedJson, normalize(wire(model.toJson.apply(value))), "toJson");

            Object again = model.fromStore.apply(wire(model.toStore.apply(value)));
            assertEquals(expectedStore, normalize(wire(model.toStore.apply(again))), "toStore twice");
            Object fromJson = model.fromJson.apply(wire(model.toJson.apply(value)));
            assertEquals(expectedStore, normalize(wire(model.toStore.apply(fromJson))), "toStore after fromJson");
        }));
    }

    @TestFactory
    Stream<DynamicTest> unknownEnumValuesFromTheApiCannotBeStored() throws IOException {
        return cases("unwritable").map(c -> DynamicTest.dynamicTest(c.get("name").asText(), () -> {
            Model model = MODELS.get(c.get("type").asText());
            if (c.has("fromJsonMayRefuse")) {
                assertThrows(RuntimeException.class, () -> model.toStore.apply(model.fromJson.apply(map(c.get("json")))));
                return;
            }
            Object value = model.fromJson.apply(map(c.get("json")));
            GLDbException error = assertThrows(GLDbException.class, () -> model.toStore.apply(value));
            assertEquals(GLDbErrorKind.INVALID_ARGUMENT, error.getKind());
        }));
    }

    @TestFactory
    Stream<DynamicTest> edgeValuesCanBeStored() throws IOException {
        return cases("writable").map(c -> DynamicTest.dynamicTest(c.get("name").asText(), () -> {
            Model model = MODELS.get(c.get("type").asText());
            model.toStore.apply(model.fromJson.apply(map(c.get("json"))));
        }));
    }

    @TestFactory
    Stream<DynamicTest> invalidDocumentsAreRejected() throws IOException {
        return cases("invalid").map(c -> DynamicTest.dynamicTest(c.get("name").asText(), () -> {
            Model model = MODELS.get(c.get("type").asText());
            Map<String, Object> document = map(c.get("store"));
            GLDbException error = assertThrows(GLDbException.class, () -> model.fromStore.apply(document));
            assertEquals(GLDbErrorKind.DECODE, error.getKind());
        }));
    }

    @SuppressWarnings("unchecked")
    private static Map<String, Object> map(JsonNode node) {
        return MAPPER.convertValue(node, Map.class);
    }

    /** Through JSON text, as an adapter or an API would see the map; a number tag reads as its number, as the driver returns it. */
    @SuppressWarnings("unchecked")
    private static Map<String, Object> wire(Map<String, Object> map) {
        try {
            return (Map<String, Object>) untagLong(MAPPER.readValue(MAPPER.writeValueAsString(map), Map.class));
        } catch (IOException e) {
            throw new IllegalStateException(e);
        }
    }

    private static Object untagLong(Object value) {
        if (value instanceof List) {
            List<Object> list = new ArrayList<>();
            for (Object item : (List<?>) value) {
                list.add(untagLong(item));
            }
            return list;
        }
        if (value instanceof Map) {
            Map<?, ?> map = (Map<?, ?>) value;
            if (map.size() == 1 && map.get("$numberLong") instanceof String) {
                return Long.parseLong((String) map.get("$numberLong"));
            }
            if (map.size() == 1 && map.get("$numberInt") instanceof String) {
                return Long.parseLong((String) map.get("$numberInt"));
            }
            if (map.size() == 1 && map.get("$numberDouble") instanceof String) {
                return Double.parseDouble((String) map.get("$numberDouble"));
            }
            Map<Object, Object> result = new LinkedHashMap<>();
            for (Map.Entry<?, ?> entry : map.entrySet()) {
                result.put(entry.getKey(), untagLong(entry.getValue()));
            }
            return result;
        }
        return value;
    }

    /** A missing key equals a null one, and numbers compare by value. */
    private static Object normalize(Object value) {
        if (value instanceof Number) {
            return new BigDecimal(value.toString()).stripTrailingZeros();
        }
        if (value instanceof List) {
            List<Object> list = new ArrayList<>();
            for (Object item : (List<?>) value) {
                list.add(normalize(item));
            }
            return list;
        }
        if (value instanceof Map) {
            Map<Object, Object> map = new LinkedHashMap<>();
            for (Map.Entry<?, ?> entry : ((Map<?, ?>) value).entrySet()) {
                if (entry.getValue() != null) {
                    map.put(entry.getKey(), normalize(entry.getValue()));
                }
            }
            return map;
        }
        return value;
    }
}
