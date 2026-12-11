package dev.graphlink.data;

import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoDatabase;
import org.bson.Document;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.TestFactory;

import java.io.IOException;
import java.math.BigDecimal;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.stream.Stream;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;

class CommandContractTest {
    private static final String ANY = "*";
    private static MongoClient client;
    private static MongoDatabase database;

    @BeforeAll
    static void connect() {
        String uri = System.getenv("MONGO_URI");
        assertNotNull(uri, "MONGO_URI is not set: run 'make java' from data_integration_tests");
        client = MongoClients.create(uri);
        database = client.getDatabase("glink_data_it");
    }

    @AfterAll
    static void close() {
        if (client != null) {
            client.close();
        }
    }

    @TestFactory
    Stream<DynamicTest> expectedCommandsBehaveOnARealDatabase() throws IOException {
        Document cases = Document.parse(new String(
                Files.readAllBytes(Paths.get("../cases/binder_cases.json")), StandardCharsets.UTF_8));
        Document seed = cases.get("seed", Document.class);
        return cases.getList("commands", Document.class).stream()
                .map(c -> DynamicTest.dynamicTest(c.getString("name"), () -> run(seed, c)));
    }

    private void run(Document seed, Document testCase) {
        database.drop();
        for (String collection : seed.keySet()) {
            database.getCollection(collection).insertMany(seed.getList(collection, Document.class));
        }
        Document expected = testCase.get("result", Document.class);
        Document actual = new OracleAdapter(database).execute(testCase.get("command", Document.class));
        if (ANY.equals(expected.get("upsertedId"))) {
            assertNotNull(actual.get("upsertedId"));
            actual.put("upsertedId", ANY);
        }
        if (ANY.equals(expected.get("insertedId"))) {
            assertNotNull(actual.get("insertedId"));
            actual.put("insertedId", ANY);
        }
        assertEquals(comparable(expected), comparable(actual));
        if (testCase.containsKey("after")) {
            List<Document> stored = database.getCollection(testCase.get("collection", "users")).find()
                    .sort(new Document("_id", 1)).into(new ArrayList<>());
            assertEquals(comparable(testCase.get("after")), comparable(stored));
        }
    }

    /** Compares numbers by value: the driver returns Long or Double where the case table says 2. */
    private static Object comparable(Object value) {
        if (value instanceof Number) {
            return new BigDecimal(value.toString()).stripTrailingZeros();
        }
        if (value instanceof List) {
            List<Object> list = new ArrayList<>();
            for (Object item : (List<?>) value) {
                list.add(comparable(item));
            }
            return list;
        }
        if (value instanceof Map) {
            Map<Object, Object> map = new LinkedHashMap<>();
            for (Map.Entry<?, ?> entry : ((Map<?, ?>) value).entrySet()) {
                map.put(entry.getKey(), comparable(entry.getValue()));
            }
            return map;
        }
        return value;
    }
}
