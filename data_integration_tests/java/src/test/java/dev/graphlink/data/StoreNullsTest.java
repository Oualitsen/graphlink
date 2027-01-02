package dev.graphlink.data;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import dev.graphlink.data.nulls.types.Appointment;
import dev.graphlink.data.nulls.types.Customer;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.TestFactory;

import java.io.File;
import java.io.IOException;
import java.math.BigDecimal;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.stream.Collectors;
import java.util.stream.Stream;
import java.util.stream.StreamSupport;

import static org.junit.jupiter.api.Assertions.assertEquals;

class StoreNullsTest {
    private static final ObjectMapper MAPPER = new ObjectMapper();

    @TestFactory
    Stream<DynamicTest> toStoreWritesTheNullsToJsonLeavesOut() throws IOException {
        JsonNode table = MAPPER.readTree(new File("../fixtures/store_nulls_cases.json"));
        return StreamSupport.stream(table.get("cases").spliterator(), false).map(c -> DynamicTest.dynamicTest(c.get("name").asText(), () -> {
            Map<String, Object> stored;
            Map<String, Object> json;
            if (c.get("type").asText().equals("Customer")) {
                Customer value = Customer.fromStore(map(c.get("store")));
                stored = value.toStore();
                json = value.toJson();
            } else {
                Appointment value = Appointment.fromStore(map(c.get("store")));
                stored = value.toStore();
                json = value.toJson();
            }
            assertEquals(wire(map(c.get("toStore"))), wire(stored), "toStore");
            assertEquals(wire(map(c.get("toJson"))), wire(json), "toJson");
        }));
    }

    @SuppressWarnings("unchecked")
    private static Map<String, Object> map(JsonNode node) {
        return MAPPER.convertValue(node, Map.class);
    }

    /** Through JSON text; a number tag reads as its number, and numbers compare by value. */
    private static Object wire(Map<String, Object> value) throws IOException {
        return plain(MAPPER.readValue(MAPPER.writeValueAsString(value), Map.class));
    }

    private static Object plain(Object value) {
        if (value instanceof List) {
            return ((List<?>) value).stream().map(StoreNullsTest::plain).collect(Collectors.toList());
        }
        if (value instanceof Map) {
            Map<?, ?> map = (Map<?, ?>) value;
            for (String tag : Arrays.asList("$glLong", "$glInt", "$glDouble")) {
                if (map.size() == 1 && map.get(tag) instanceof String) {
                    return plain(new BigDecimal((String) map.get(tag)));
                }
            }
            Map<Object, Object> out = new LinkedHashMap<>();
            map.forEach((key, inner) -> out.put(key, plain(inner)));
            return out;
        }
        if (value instanceof Number) {
            return new BigDecimal(value.toString()).stripTrailingZeros();
        }
        return value;
    }
}
