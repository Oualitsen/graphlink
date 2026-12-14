package dev.graphlink.data;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoDatabase;
import org.bson.Document;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.TestFactory;

import dev.graphlink.data.users.adapters.GLMongoAdapter;
import dev.graphlink.data.users.client.GLDbBinder;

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

    private static String casesText() throws IOException {
        return new String(Files.readAllBytes(Paths.get("../cases/binder_cases.json")), StandardCharsets.UTF_8);
    }

    private static String mongoNames(String text) {
        return text.replace("\"$glOid\"", "\"$oid\"").replace("\"$glDate\"", "\"$date\"")
                .replace("\"$glDecimal\"", "\"$numberDecimal\"").replace("\"$glLong\"", "\"$numberLong\"")
                .replace("\"$glInt\"", "\"$numberInt\"").replace("\"$glDouble\"", "\"$numberDouble\"");
    }

    @SuppressWarnings("unchecked")
    private static List<Map<String, Object>> plainCommands() throws IOException {
        return (List<Map<String, Object>>) new ObjectMapper().readValue(casesText(), Map.class).get("commands");
    }

    @TestFactory
    Stream<DynamicTest> expectedCommandsBehaveOnARealDatabase() throws IOException {
        Document cases = Document.parse(mongoNames(casesText()));
        Document seed = cases.get("seed", Document.class);
        List<Map<String, Object>> plain = plainCommands();
        List<Document> commands = cases.getList("commands", Document.class);
        List<DynamicTest> tests = new ArrayList<>();
        for (int i = 0; i < commands.size(); i++) {
            Document c = commands.get(i);
            Map<String, Object> p = plain.get(i);
            if (!c.containsKey("error") && !c.get("command", Document.class).containsKey("native")) {
                tests.add(DynamicTest.dynamicTest(c.getString("name") + " (oracle)", () -> run(seed, c)));
            }
            tests.add(DynamicTest.dynamicTest(c.getString("name") + " (generated)", () -> runGenerated(seed, p)));
        }
        return tests.stream();
    }

    @TestFactory
    Stream<DynamicTest> planAndVarsBindToTheCommand() throws IOException {
        return plainCommands().stream().map(c -> DynamicTest.dynamicTest((String) c.get("name"), () -> {
            @SuppressWarnings("unchecked")
            Map<String, Object> bound = GLDbBinder.bind((Map<String, Object>) c.get("plan"), (Map<String, Object>) c.get("vars"));
            assertEquals(comparable(c.get("command")), comparable(bound));
        }));
    }

    @SuppressWarnings("unchecked")
    private void runGenerated(Document seed, Map<String, Object> testCase) {
        database.drop();
        for (String collection : seed.keySet()) {
            database.getCollection(collection).insertMany(seed.getList(collection, Document.class));
        }
        GLMongoAdapter adapter = new GLMongoAdapter(database);
        if (testCase.containsKey("error")) {
            dev.graphlink.data.users.client.GLDbException failure = org.junit.jupiter.api.Assertions.assertThrows(
                    dev.graphlink.data.users.client.GLDbException.class, () -> adapter.execute((Map<String, Object>) testCase.get("command")));
            assertEquals(testCase.get("error"), failure.getKind().name());
            return;
        }
        Map<String, Object> expected = (Map<String, Object>) testCase.get("result");
        Map<String, Object> actual = new LinkedHashMap<>(adapter.execute((Map<String, Object>) testCase.get("command")));
        for (String key : new String[] {"upsertedId", "insertedId"}) {
            if (ANY.equals(expected.get(key))) {
                assertNotNull(actual.get(key));
                actual.put(key, ANY);
            }
        }
        assertEquals(comparable(expected), comparable(actual));
        String collection = (String) testCase.getOrDefault("collection", "users");
        if (testCase.containsKey("after")) {
            Map<String, Object> find = new LinkedHashMap<>();
            find.put("find", collection);
            find.put("sort", java.util.Collections.singletonList(java.util.Arrays.<Object>asList("_id", 1)));
            assertEquals(comparable(testCase.get("after")), comparable(adapter.execute(find).get("documents")));
        }
        Map<String, Object> types = (Map<String, Object>) ((Map<String, Object>) testCase.getOrDefault("types", java.util.Collections.emptyMap()))
                .getOrDefault(collection, java.util.Collections.emptyMap());
        for (Map.Entry<String, Object> type : types.entrySet()) {
            long wrong = database.getCollection(collection).countDocuments(new Document(type.getKey(),
                    new Document("$exists", true).append("$not", new Document("$type", type.getValue()))));
            assertEquals(0, wrong, collection + "." + type.getKey() + " is not of type " + type.getValue());
        }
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
        if (value instanceof Map && ((Map<?, ?>) value).size() == 1 && ((Map<?, ?>) value).containsKey("$glLong")) {
            return comparable(Long.parseLong((String) ((Map<?, ?>) value).get("$glLong")));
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
