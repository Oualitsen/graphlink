package dev.graphlink.data;

import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoDatabase;
import dev.graphlink.data.nativew.adapters.GLMongoAdapter;
import dev.graphlink.data.nativew.client.GLDbAdapter;
import dev.graphlink.data.nativew.client.GraphLinkDataClient;
import dev.graphlink.data.nativew.enums.JobStatus;
import dev.graphlink.data.nativew.enums.OrderStatus;
import dev.graphlink.data.nativew.enums.Priority;
import dev.graphlink.data.nativew.inputs.ItemNoteInput;
import dev.graphlink.data.nativew.inputs.OrderItemInput;
import org.bson.Document;
import org.bson.types.ObjectId;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Date;
import java.util.List;
import java.util.Map;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** Writes whose command is written in the schema (`@glData(native: ...)`), against a real MongoDB. */
class NativeWritesTest {
    private static final String AT = "2026-04-01T10:00:00Z";
    private static MongoClient mongo;
    private static MongoDatabase database;
    private static GraphLinkDataClient client;
    private static final List<Map<String, Object>> sent = new ArrayList<>();
    private ObjectId first;

    @BeforeAll
    static void connect() {
        mongo = MongoClients.create(System.getenv().getOrDefault("MONGO_URI", "mongodb://127.0.0.1:27917"));
        database = mongo.getDatabase("graphlink_native_writes");
        GLDbAdapter adapter = new GLMongoAdapter(database);
        client = new GraphLinkDataClient(command -> {
            sent.add(command);
            return adapter.execute(command);
        });
    }

    @AfterAll
    static void close() {
        mongo.close();
    }

    private static Date date(String instant) {
        return Date.from(java.time.Instant.parse(instant));
    }

    private static Document order(ObjectId id, String status, String createdAt) {
        return new Document("_id", id).append("status", status).append("total", 10.0).append("createdAt", date(createdAt))
                .append("items", Arrays.asList(
                        new Document("s", "a").append("qty", 1).append("addedAt", date(createdAt)),
                        new Document("s", "b").append("qty", 2).append("addedAt", date(createdAt))));
    }

    @BeforeEach
    void seed() {
        database.drop();
        first = new ObjectId();
        database.getCollection("orders").insertMany(Arrays.asList(
                order(first, "NEW", "2026-01-01T00:00:00Z"),
                order(new ObjectId(), "NEW", "2026-02-01T00:00:00Z"),
                order(new ObjectId(), "PAID", "2026-03-01T00:00:00Z")));
        database.getCollection("jobs").insertMany(Arrays.asList(
                new Document("status", "PENDING").append("rank", 2),
                new Document("status", "PENDING").append("rank", 1).append("orderId", first.toHexString()),
                new Document("status", "DONE").append("rank", 0)));
        sent.clear();
    }

    private Document stored() {
        return database.getCollection("orders").find(new Document("_id", first)).first();
    }

    private List<Document> items() {
        return stored().getList("items", Document.class);
    }

    private long count(String status) {
        return database.getCollection("orders").countDocuments(new Document("status", status));
    }

    @Test
    void updatesOne() {
        assertEquals(1L, client.mutations.markPaid(first.toHexString(), AT).getModified());
        assertEquals("PAID", stored().getString("status"));
        assertEquals(date(AT), stored().getDate("paidAt"));
        assertEquals(2, count("PAID"));
    }

    @Test
    void updatesEveryMatchWithMulti() {
        assertEquals(2L, client.mutations.cancelAll(OrderStatus.NEW).getMatched());
        assertEquals(2, count("CANCELLED"));
    }

    @Test
    void editsAnElementOfAList() {
        client.mutations.setItemQty(first.toHexString(), "b", 9);
        assertEquals(Arrays.asList(1, 9), Arrays.asList(items().get(0).getInteger("qty"), items().get(1).getInteger("qty")));
    }

    @Test
    void pushesAnInputUnderItsStoredNames() {
        OrderItemInput item = OrderItemInput.builder().sku("c").qty(3).addedAt(AT).priority(Priority.HIGH)
                .note(ItemNoteInput.builder().text("gift").build()).build();
        client.mutations.addItem(first.toHexString(), item);
        assertEquals(new Document("s", "c").append("qty", 3).append("addedAt", date(AT)).append("priority", "HIGH")
                .append("note", new Document("t", "gift")), items().get(2));
        assertEquals("gift", client.queries.orderById(first.toHexString()).getItems().get(2).getNote().getText());
    }

    @Test
    void aDottedArgumentReadsARenamedInputField() {
        client.mutations.setFirstItem(first.toHexString(), OrderItemInput.builder().sku("z").qty(7).addedAt(AT)
                .note(ItemNoteInput.builder().text("n").build()).build());
        assertEquals(new Document("s", "z").append("qty", 7).append("addedAt", date(AT))
                .append("note", new Document("t", "n")), items().get(0));
        assertEquals("z", client.queries.orderById(first.toHexString()).getItems().get(0).getSku());
    }

    @Test
    void pushesEveryInputOfAList() {
        client.mutations.addItems(first.toHexString(), Arrays.asList(
                OrderItemInput.builder().sku("c").qty(3).addedAt(AT).build(),
                OrderItemInput.builder().sku("d").qty(4).addedAt(AT).build()));
        assertEquals(4, items().size());
        // A null field of an input is left out, not written as null.
        assertEquals(new Document("s", "d").append("qty", 4).append("addedAt", date(AT)), items().get(3));
    }

    @Test
    void runsAPipelineAndUpserts() {
        assertNull(client.mutations.saveTotals(first.toHexString(), 25.0).getUpsertedId());
        assertEquals(25.0, stored().getDouble("total"));
        assertNotNull(stored().getDate("paidAt"));

        String missing = new ObjectId().toHexString();
        assertEquals(missing, client.mutations.saveTotals(missing, 5.0).getUpsertedId());
        assertEquals(4, database.getCollection("orders").countDocuments());
    }

    @Test
    void leavesWhatANullArgumentNames() {
        client.mutations.rename(first.toHexString(), null, OrderStatus.PAID);
        assertEquals(10.0, stored().getDouble("total"));
        assertEquals("PAID", stored().getString("status"));
    }

    @Test
    void refusesAnUpdateLeftEmpty() {
        assertThrows(IllegalArgumentException.class, () -> client.mutations.rename(first.toHexString(), null, null));
        assertThrows(IllegalArgumentException.class, () -> client.mutations.recompute(first.toHexString(), null));
        assertTrue(sent.isEmpty());
    }

    @Test
    void deletesOneOrEveryMatch() {
        assertEquals(1L, client.mutations.purgeOne(OrderStatus.NEW).getDeleted());
        assertEquals(1, count("NEW"));
        assertEquals(2L, client.mutations.purgeBefore("2027-01-01T00:00:00Z").getDeleted());
    }

    @Test
    void refusesAFilterLeftEmpty() {
        assertThrows(IllegalArgumentException.class, () -> client.mutations.purgeBefore(null));
        assertThrows(IllegalArgumentException.class, () -> client.mutations.cancelAll(null));
        assertTrue(sent.isEmpty());
        assertEquals(3, database.getCollection("orders").countDocuments());
    }

    @Test
    void deletesEverythingWhenTheFieldAllowsAnEmptyFilter() {
        assertEquals(3L, client.mutations.wipe(null).getDeleted());
    }

    @Test
    void returnsTheDocumentAfterTheChangeAndResolvesIt() {
        dev.graphlink.data.nativew.types.Job claimed = client.mutations.claimNext("w1");
        assertEquals(1, claimed.getRank());
        assertEquals(JobStatus.RUNNING, claimed.getStatus());
        assertEquals("w1", claimed.getWorker());
        assertEquals(10.0, claimed.getOrder().getTotal());
    }

    @Test
    void returnsTheDocumentBeforeTheChange() {
        assertNull(client.mutations.peekNext("w1").getWorker());
        assertEquals("w1", client.mutations.peekNext("w2").getWorker());
    }

    @Test
    void sortsByTheKeysInTheOrderTheyAreWritten() {
        assertEquals(Arrays.asList(1, 2, 0),
                client.queries.jobsByState().stream().map(job -> job.getRank()).collect(java.util.stream.Collectors.toList()));
        assertEquals(1, client.mutations.reserveNext("w1").getRank());
    }

    @Test
    void removesAndReturnsTheDocument() {
        assertEquals(JobStatus.DONE, client.mutations.takeJob(JobStatus.DONE).getStatus());
        assertNull(client.mutations.takeJob(JobStatus.DONE));
        assertEquals(2, database.getCollection("jobs").countDocuments());
    }

    @Test
    void aLiteralNullInANativeSetClearsTheField() {
        Document job = database.getCollection("jobs").find(new Document("rank", 1)).first();
        database.getCollection("jobs").updateOne(new Document("_id", job.get("_id")), new Document("$set", new Document("worker", "w1")));
        client.mutations.unassign(job.getObjectId("_id").toHexString(), JobStatus.DONE);
        Document after = database.getCollection("jobs").find(new Document("_id", job.get("_id"))).first();
        assertTrue(after.containsKey("worker"));
        assertNull(after.get("worker"));
        assertEquals("DONE", after.getString("status"));
    }

    @Test
    void aNumberLiteralOnAScalarStoredAsANumberIsStoredInItsDeclaredType() {
        database.getCollection("timers").insertOne(new Document());
        client.mutations.resetDeadlines();
        assertEquals(1L, database.getCollection("timers").countDocuments(new Document("deadline", new Document("$type", "long"))));
        assertEquals(86400000L, ((Number) database.getCollection("timers").find().first().get("deadline")).longValue());
    }

    @Test
    void aNativeDeleteWithALiteralNullDeletesOnlyTheMatchingDocuments() {
        database.getCollection("orders").updateOne(new Document("_id", first), new Document("$set", new Document("paidAt", date(AT))));
        assertEquals(1L, client.mutations.purgeUnpaid(OrderStatus.NEW).getDeleted());
        assertEquals("NEW", stored().getString("status"));
        assertEquals(2, database.getCollection("orders").countDocuments());
    }

    @Test
    void argumentsNamedLikeGeneratedCodeArePassedAsGivenByAWrite() {
        assertEquals(0L, client.mutations.docUpdate("nobody").getMatched());
        assertEquals(0L, client.mutations.docDelete("nobody").getDeleted());
        assertNull(client.mutations.docModify("nobody"));
        assertNotNull(client.mutations.docUpsert("nobody", "someone").getUpsertedId());
    }
}
