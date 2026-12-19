package dev.graphlink.data;

import java.util.Arrays;
import com.mongodb.MongoException;
import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoDatabase;
import dev.graphlink.data.complex.enums.OrderState;
import dev.graphlink.data.complex.inputs.CounterInput;
import dev.graphlink.data.complex.inputs.GlLineEdit;
import dev.graphlink.data.complex.inputs.GlLineInputListRequiredUpdate;
import dev.graphlink.data.complex.inputs.LineFilter;
import dev.graphlink.data.complex.inputs.LineInput;
import dev.graphlink.data.complex.inputs.LinePatch;
import dev.graphlink.data.complex.inputs.OrderFilter;
import dev.graphlink.data.complex.inputs.OrderInput;
import dev.graphlink.data.complex.inputs.OrderPatch;
import dev.graphlink.data.users.client.GLDbErrorKind;
import dev.graphlink.data.users.client.GLDbException;
import dev.graphlink.data.users.client.GLStore;
import dev.graphlink.data.users.inputs.UserFilter;
import dev.graphlink.data.users.inputs.UserPatch;
import org.bson.Document;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.math.BigInteger;
import java.util.Collections;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** Every refusal and failure of the data layer is a GLDbException with a kind. */
class ErrorsTest {
    private static MongoClient mongo;
    private static MongoDatabase database;
    private static dev.graphlink.data.users.client.GraphLinkDataClient users;
    private static dev.graphlink.data.complex.client.GraphLinkDataClient complex;
    private static dev.graphlink.data.nativew.client.GraphLinkDataClient natives;

    @BeforeAll
    static void connect() {
        mongo = MongoClients.create(System.getenv().getOrDefault("MONGO_URI", "mongodb://127.0.0.1:27917"));
        database = mongo.getDatabase("graphlink_java_errors");
        users = new dev.graphlink.data.users.client.GraphLinkDataClient(
                new dev.graphlink.data.users.adapters.GLMongoAdapter(database));
        complex = new dev.graphlink.data.complex.client.GraphLinkDataClient(
                new dev.graphlink.data.complex.adapters.GLMongoAdapter(database));
        natives = new dev.graphlink.data.nativew.client.GraphLinkDataClient(
                new dev.graphlink.data.nativew.adapters.GLMongoAdapter(database));
    }

    @AfterAll
    static void close() {
        mongo.close();
    }

    @BeforeEach
    void empty() {
        database.drop();
    }

    @Test
    void aDuplicateKeyIsDuplicateKeyWithTheDriverErrorAsCause() {
        complex.mutations.createCounter(CounterInput.builder().id(1).hits(1L).build());
        dev.graphlink.data.complex.client.GLDbException error = assertThrows(dev.graphlink.data.complex.client.GLDbException.class,
                () -> complex.mutations.createCounter(CounterInput.builder().id(1).hits(2L).build()));
        assertEquals(dev.graphlink.data.complex.client.GLDbErrorKind.DUPLICATE_KEY, error.getKind());
        assertTrue(error.getCause() instanceof MongoException);
    }

    @Test
    void aRefusedArgumentIsInvalidArgument() {
        GLDbException emptied = assertThrows(GLDbException.class,
                () -> users.mutations.banUsers(UserFilter.builder().build(), UserPatch.builder().name("x").build()));
        assertEquals(GLDbErrorKind.INVALID_ARGUMENT, emptied.getKind());
        GLDbException bad = assertThrows(GLDbException.class, () -> GLStore.oid("not an id"));
        assertEquals(GLDbErrorKind.INVALID_ARGUMENT, bad.getKind());
    }

    @Test
    void anUndecodableStoredDocumentIsDecode() {
        database.getCollection("users").insertOne(new Document("user_name", "x").append("tags", Collections.emptyList())
                .append("createdAt", "2026-01-01T00:00:00Z"));
        GLDbException error = assertThrows(GLDbException.class, () -> users.queries.findUsers(null));
        assertEquals(GLDbErrorKind.DECODE, error.getKind());
        assertEquals(GLDbErrorKind.DECODE, assertThrows(GLDbException.class, () -> GLStore.readOid("not a tag")).getKind());
    }

    @Test
    void aFailureOfTheDatabaseIsDatabaseWithTheDriverErrorAsCause() {
        try (MongoClient unreachable = MongoClients.create(
                "mongodb://127.0.0.1:1/?serverSelectionTimeoutMS=200&connectTimeoutMS=200")) {
            dev.graphlink.data.users.client.GraphLinkDataClient client = new dev.graphlink.data.users.client.GraphLinkDataClient(
                    new dev.graphlink.data.users.adapters.GLMongoAdapter(unreachable.getDatabase("x")));
            GLDbException error = assertThrows(GLDbException.class, () -> client.queries.findUsers(null));
            assertEquals(GLDbErrorKind.DATABASE, error.getKind());
            assertTrue(error.getCause() instanceof MongoException);
        }
    }

    @Test
    void everyRefusalIsAGLDbException() {
        dev.graphlink.data.nativew.client.GLDbException emptyFilter = assertThrows(
                dev.graphlink.data.nativew.client.GLDbException.class, () -> natives.mutations.purgeBefore(null));
        assertEquals(dev.graphlink.data.nativew.client.GLDbErrorKind.INVALID_ARGUMENT, emptyFilter.getKind());

        String id = complex.mutations.createOrder(OrderInput.builder().customerId("65f100000000000000000001")
                .createdAt("2026-01-01T10:00:00Z").state(OrderState.DRAFT)
                .lines(Collections.singletonList(LineInput.builder().sku("A1").qty(1).price("10.00").build())).build());
        OrderPatch emptyElementPatch = OrderPatch.builder().linesUpdate(
                GlLineInputListRequiredUpdate.builder().update(new GlLineEdit(LineFilter.builder().sku("A1").build(), LinePatch.builder().build())).build()).build();
        dev.graphlink.data.complex.client.GLDbException emptyPatch = assertThrows(
                dev.graphlink.data.complex.client.GLDbException.class,
                () -> complex.mutations.updateOrders(OrderFilter.builder().id(id).build(), emptyElementPatch));
        assertEquals(dev.graphlink.data.complex.client.GLDbErrorKind.INVALID_ARGUMENT, emptyPatch.getKind());

        database.getCollection("users").insertMany(java.util.Arrays.asList(new Document(), new Document()));
        GLDbException twoResults = assertThrows(GLDbException.class, () -> users.queries.findUser(UserFilter.builder().build()));
        assertEquals(GLDbErrorKind.DECODE, twoResults.getKind());
    }

    @Test
    void aLongBeyond64BitsIsRefused() {
        BigInteger beyond = BigInteger.ONE.shiftLeft(63);
        assertEquals(GLDbErrorKind.INVALID_ARGUMENT, assertThrows(GLDbException.class, () -> GLStore.wide(beyond)).getKind());
        assertEquals(GLDbErrorKind.INVALID_ARGUMENT,
                assertThrows(GLDbException.class, () -> GLStore.wide(beyond.negate().subtract(BigInteger.ONE))).getKind());
    }

    @Test
    void aFailedNativeWriteIsDatabase() {
        database.getCollection("counters").insertOne(new Document("_id", 1).append("hits", "many"));
        dev.graphlink.data.complex.client.GLDbException error = assertThrows(
                dev.graphlink.data.complex.client.GLDbException.class, () -> complex.mutations.incCounterHitsLiteral(1));
        assertEquals(dev.graphlink.data.complex.client.GLDbErrorKind.DATABASE, error.getKind());
        assertTrue(error.getCause() instanceof MongoException);
    }

    @Test
    void aDecimalBeyond34DigitsIsRefused() {
        for (String value : new String[] {"1.0000000000000000000000000000000000001", "12345678901234567890123456789012345", "1e7000", "1e-7000"}) {
            assertEquals(GLDbErrorKind.INVALID_ARGUMENT, assertThrows(GLDbException.class, () -> GLStore.decimal(value)).getKind());
        }
        assertEquals(1, GLStore.decimal("1.000000000000000000000000000000000").size());
    }

    @Test
    void aDateWithALowercaseTOrZIsRefused() {
        for (String value : new String[] {"2026-01-01t10:00:00Z", "2026-01-01T10:00:00z"}) {
            GLDbException error = assertThrows(GLDbException.class, () -> GLStore.date(value));
            assertEquals(GLDbErrorKind.INVALID_ARGUMENT, error.getKind());
            assertTrue(error.getMessage().contains("T and Z"));
        }
    }

    @Test
    void aMalformedTagSentToTheAdapterIsAnInvalidArgument() {
        java.util.Map<String, Object> command = new java.util.LinkedHashMap<>();
        command.put("find", "x");
        command.put("filter", Collections.singletonMap("at", Collections.singletonMap("$glDate", Collections.singletonMap("x", 1))));
        GLDbException error = assertThrows(GLDbException.class,
                () -> new dev.graphlink.data.users.adapters.GLMongoAdapter(database).execute(command));
        assertEquals(GLDbErrorKind.INVALID_ARGUMENT, error.getKind());
    }

    private static void seedTaken() {
        com.mongodb.client.MongoCollection<Document> collection = database.getCollection("users");
        collection.createIndex(new Document("user_name", 1), new com.mongodb.client.model.IndexOptions().unique(true));
        collection.insertMany(java.util.Arrays.asList(
                new Document("user_name", "ann").append("status", "ACTIVE").append("tags", Collections.emptyList())
                        .append("createdAt", new java.util.Date(0)),
                new Document("user_name", "bob").append("status", "ACTIVE").append("tags", Collections.emptyList())
                        .append("createdAt", new java.util.Date(0)).append("age", "old")));
    }

    @Test
    void aDuplicateKeyOnAnUpdateIsDuplicateKey() {
        seedTaken();
        GLDbException error = assertThrows(GLDbException.class,
                () -> users.mutations.banUsers(UserFilter.builder().name("ann").build(), UserPatch.builder().name("bob").build()));
        assertEquals(GLDbErrorKind.DUPLICATE_KEY, error.getKind());
    }

    @Test
    void aDuplicateKeyOnFindOneAndUpdateIsDuplicateKey() {
        seedTaken();
        GLDbException error = assertThrows(GLDbException.class,
                () -> users.mutations.renameUser(UserFilter.builder().name("ann").build(), UserPatch.builder().name("bob").build()));
        assertEquals(GLDbErrorKind.DUPLICATE_KEY, error.getKind());
    }

    @Test
    void aRefusedFindOneAndUpdateThrows() {
        seedTaken();
        GLDbException error = assertThrows(GLDbException.class, () -> users.mutations.renameUser(UserFilter.builder().name("bob").build(),
                UserPatch.builder().ageUpdate(dev.graphlink.data.users.inputs.GlFloatUpdate.builder().inc(1.0).build()).build()));
        assertEquals(GLDbErrorKind.DATABASE, error.getKind());
    }

    @Test
    void aRefusedCountIsDatabase() {
        GLDbException error = assertThrows(GLDbException.class, () -> users.queries.countUsers(
                UserFilter.builder().nameFilter(dev.graphlink.data.users.inputs.GlStringFilter.builder().regex("(").build()).build()));
        assertEquals(GLDbErrorKind.DATABASE, error.getKind());
    }

    @Test
    void aRefusedNativeDistinctIsDatabase() {
        dev.graphlink.data.nativeq.client.GraphLinkDataClient client = new dev.graphlink.data.nativeq.client.GraphLinkDataClient(
                new dev.graphlink.data.nativeq.adapters.GLMongoAdapter(database));
        dev.graphlink.data.nativeq.client.GLDbException error = assertThrows(
                dev.graphlink.data.nativeq.client.GLDbException.class, () -> client.queries.customersLike("("));
        assertEquals(dev.graphlink.data.nativeq.client.GLDbErrorKind.DATABASE, error.getKind());
    }

    @Test
    void aRefusedFindIsDatabase() {
        GLDbException error = assertThrows(GLDbException.class, () -> users.queries.findUsers(
                UserFilter.builder().nameFilter(dev.graphlink.data.users.inputs.GlStringFilter.builder().regex("(").build()).build(), null));
        assertEquals(GLDbErrorKind.DATABASE, error.getKind());
    }
}
