package dev.graphlink.data;

import com.mongodb.MongoException;
import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoDatabase;
import dev.graphlink.data.complex.inputs.CounterInput;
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

    @BeforeAll
    static void connect() {
        mongo = MongoClients.create(System.getenv().getOrDefault("MONGO_URI", "mongodb://127.0.0.1:27917"));
        database = mongo.getDatabase("graphlink_java_errors");
        users = new dev.graphlink.data.users.client.GraphLinkDataClient(
                new dev.graphlink.data.users.adapters.GLMongoAdapter(database));
        complex = new dev.graphlink.data.complex.client.GraphLinkDataClient(
                new dev.graphlink.data.complex.adapters.GLMongoAdapter(database));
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
                () -> users.mutations.banUsers(new UserFilter(), new UserPatch().name("x")));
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
}
