package dev.graphlink.data;

import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoDatabase;
import dev.graphlink.data.nativeq.adapters.GLMongoAdapter;
import dev.graphlink.data.nativeq.client.GraphLinkDataClient;
import dev.graphlink.data.nativeq.client.GLDbErrorKind;
import dev.graphlink.data.nativeq.client.GLDbException;
import dev.graphlink.data.nativeq.enums.OrderStatus;
import dev.graphlink.data.nativeq.types.CustomerRevenue;
import org.bson.Document;
import org.bson.types.ObjectId;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.util.Arrays;
import java.util.Collections;
import java.util.Date;
import java.util.List;
import java.util.stream.Collectors;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** Operations whose command is written in the schema (`@glData(native: ...)`), against a real MongoDB. */
class NativeQueriesTest {
    private static MongoClient mongo;
    private static MongoDatabase database;
    private static GraphLinkDataClient client;
    private ObjectId first;

    @BeforeAll
    static void connect() {
        mongo = MongoClients.create(System.getenv().getOrDefault("MONGO_URI", "mongodb://127.0.0.1:27917"));
        database = mongo.getDatabase("graphlink_native");
        client = new GraphLinkDataClient(new GLMongoAdapter(database));
    }

    @AfterAll
    static void close() {
        mongo.close();
    }

    private static Document order(ObjectId id, String customer, String status, double amount, String paidAt) {
        return new Document("_id", id).append("customerId", customer).append("status", status).append("amount", amount)
                .append("paidAt", paidAt == null ? null : Date.from(java.time.Instant.parse(paidAt)));
    }

    @BeforeEach
    void seed() {
        database.drop();
        first = new ObjectId();
        database.getCollection("orders").insertMany(Arrays.asList(
                order(first, "c1", "PAID", 10.0, "2026-01-10T00:00:00Z"),
                order(new ObjectId(), "c1", "PAID", 30.0, "2026-03-10T00:00:00Z"),
                order(new ObjectId(), "c1", "NEW", 5.0, null),
                order(new ObjectId(), "c2", "SHIPPED", 7.0, "2026-02-10T00:00:00Z")));
    }

    @Test
    void findsWithArgumentsAndDropsAnEmptySlot() {
        assertEquals(Arrays.asList(30.0, 10.0), totals(client.queries.paidSince("c1", "2026-01-01T00:00:00Z")));
        assertEquals(Arrays.asList(30.0), totals(client.queries.paidSince("c1", "2026-02-01T00:00:00Z")));
        assertEquals(3, client.queries.paidSince("c1", null).size());
    }

    private static List<Double> totals(List<dev.graphlink.data.nativeq.types.Order> orders) {
        return orders.stream().map(dev.graphlink.data.nativeq.types.Order::getTotal).collect(Collectors.toList());
    }

    @Test
    void decodesAProjectedObjectType() {
        List<dev.graphlink.data.nativeq.types.OrderSummary> summaries = client.queries.orderSummaries("c2");
        assertEquals(1, summaries.size());
        assertEquals(7.0, summaries.get(0).getTotal());
    }

    @Test
    void aggregatesFromAFile() {
        List<CustomerRevenue> revenue = client.queries.revenueByCustomer("2026-01-01T00:00:00Z");
        assertEquals(2, revenue.size());
        assertEquals("c1", revenue.get(0).getCustomerId());
        assertEquals(40.0, revenue.get(0).getTotal());
        assertEquals(2, revenue.get(0).getOrders());
        assertEquals(1, client.queries.revenueByCustomer("2026-03-01T00:00:00Z").size());
    }

    @Test
    void distinctReturnsEnums() {
        List<OrderStatus> statuses = client.queries.usedStatuses();
        assertEquals(3, statuses.size());
        assertEquals(true, statuses.containsAll(Arrays.asList(OrderStatus.NEW, OrderStatus.PAID, OrderStatus.SHIPPED)));
    }

    @Test
    void counts() {
        assertEquals(3, client.queries.paidCount("2026-01-01T00:00:00Z"));
        assertEquals(1, client.queries.paidCount("2026-03-01T00:00:00Z"));
    }

    @Test
    void anIdArgumentIsAnObjectId() {
        assertEquals(10.0, client.queries.orderById(first.toHexString()).getTotal());
        assertNull(client.queries.orderById(new ObjectId().toHexString()));
    }

    @Test
    void aSingleResultThrowsWhenThereAreMany() {
        assertThrows(dev.graphlink.data.nativeq.client.GLDbException.class, () -> client.queries.anyOrderOf("c1"));
        assertEquals(1, Collections.singletonList(client.queries.anyOrderOf("c2")).size());
    }

    @Test
    void enumArgumentsAndNullFilters() {
        assertEquals(2, client.queries.ordersWithStatus(OrderStatus.PAID).size());
        assertEquals(4, client.queries.ordersWithStatus(null).size());
    }

    @Test
    void anEmptyPipelineStageIsDropped() {
        assertEquals(3, client.queries.paidOrNew(Arrays.asList(OrderStatus.PAID, OrderStatus.NEW)).size());
        assertEquals(4, client.queries.paidOrNew(null).size());
    }

    @Test
    void aLiteralNullInANativeFilterIsKept() {
        assertEquals(Arrays.asList(5.0), totals(client.queries.unpaidOf("c1")));
        assertEquals(Arrays.asList(5.0), totals(client.queries.unpaid()));
    }

    @Test
    void aNativeDateLiteralInMillisecondsRuns() {
        List<Double> totals = new java.util.ArrayList<>(totals(client.queries.paidFromFebruary()));
        Collections.sort(totals);
        assertEquals(Arrays.asList(7.0, 30.0), totals);
    }

    @Test
    void aDistinctValueOfTheWrongTypeIsDecode() {
        Object[][] cases = {{"usedCustomers", "customerId", 5}, {"usedCustomers", "customerId", null}, {"usedStatuses", "status", 5}};
        for (Object[] bad : cases) {
            ObjectId id = new ObjectId();
            database.getCollection("orders").insertOne(order(id, "c9", "PAID", 1.0, null).append((String) bad[1], bad[2]));
            GLDbException error = assertThrows(GLDbException.class, () -> {
                if (bad[0].equals("usedCustomers")) {
                    client.queries.usedCustomers();
                } else {
                    client.queries.usedStatuses();
                }
            });
            assertEquals(GLDbErrorKind.DECODE, error.getKind(), error.getMessage());
            assertTrue(error.getMessage().contains((String) bad[0]), error.getMessage());
            database.getCollection("orders").deleteOne(new Document("_id", id));
        }
    }

    @Test
    void aNativeCommandHoldsAnIntegerLiteralBeyond32Bits() {
        assertEquals(4, client.queries.smallOrderCount());
    }

    @Test
    void argumentsNamedLikeGeneratedCodeArePassedAsGiven() {
        assertEquals(3, client.queries.ordersOfCustomer("c1").size());
        assertEquals(3, client.queries.countOfCustomer("c1"));
        assertEquals(4, client.queries.ordersMatching("c1", "c2", "zz"));
        assertEquals(3, client.queries.docList("c1").size());
        assertEquals(3, client.queries.docFound("c1").size());
        assertNotNull(client.queries.docOne("c1"));
        assertEquals(3, client.queries.docCount("c1"));
        assertEquals(Collections.singletonList("c1"), client.queries.docDistinct("c1"));
        assertEquals(2, client.queries.docAggregate("c1").size());
    }
}
