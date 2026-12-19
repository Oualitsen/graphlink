package dev.graphlink.data;

import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoDatabase;
import dev.graphlink.data.engine.adapters.GLMongoAdapter;
import dev.graphlink.data.engine.client.GLDbAdapter;
import dev.graphlink.data.engine.client.GLDbContext;
import dev.graphlink.data.engine.client.GLDbErrorKind;
import dev.graphlink.data.engine.client.GLDbException;
import dev.graphlink.data.engine.client.GLResolveException;
import dev.graphlink.data.engine.client.GraphLinkDataClient;
import dev.graphlink.data.engine.inputs.EmployeeFilter;
import dev.graphlink.data.engine.inputs.GlidFilter;
import dev.graphlink.data.engine.inputs.ItemFilter;
import dev.graphlink.data.engine.inputs.OrderFilter;
import dev.graphlink.data.engine.inputs.UserFilter;
import dev.graphlink.data.engine.inputs.UserPatch;
import dev.graphlink.data.engine.resolvers.EmployeeResolvers;
import dev.graphlink.data.engine.resolvers.ItemResolvers;
import dev.graphlink.data.engine.resolvers.OrderResolvers;
import dev.graphlink.data.engine.types.Employee;
import dev.graphlink.data.engine.types.EmployeeRow;
import dev.graphlink.data.engine.types.ItemRow;
import dev.graphlink.data.engine.types.Order;
import dev.graphlink.data.engine.types.OrderRow;
import org.bson.Document;
import org.bson.types.ObjectId;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import java.util.stream.Collectors;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** One engine for generated and hand-written resolvers, level by level, against a real MongoDB. */
class ResolutionEngineTest {
    private static MongoClient mongo;
    private static MongoDatabase database;

    private final List<String> commands = new ArrayList<>();
    private final List<String> calls = new ArrayList<>();
    private boolean throughClient;
    private GraphLinkDataClient client;
    private String ann;
    private String bob;

    @BeforeAll
    static void connect() {
        mongo = MongoClients.create(System.getenv().getOrDefault("MONGO_URI", "mongodb://127.0.0.1:27917"));
        database = mongo.getDatabase("graphlink_engine");
    }

    @AfterAll
    static void close() {
        mongo.close();
    }

    @BeforeEach
    void seed() {
        database.drop();
        GLDbAdapter mongoAdapter = new GLMongoAdapter(database);
        client = new GraphLinkDataClient(command -> {
            Object collection = command.containsKey("find") ? command.get("find") : command.get("findOneAndUpdate");
            commands.add(String.valueOf(collection));
            return mongoAdapter.execute(command);
        }, new Orders(), new Items(), new Employees());
        ann = insert("users", new Document("user_name", "ann"));
        bob = insert("users", new Document("user_name", "bob"));
        item(order(ann, 10), "apple");
        item(order(ann, 20), "pear");
        insert("profiles", new Document("userId", ann).append("bio", "hi"));
    }

    private static String insert(String collection, Document document) {
        database.getCollection(collection).insertOne(document);
        return document.getObjectId("_id").toHexString();
    }

    private static String order(String user, int total) {
        return insert("orders", new Document("user_id", user).append("total", total));
    }

    private static void item(String order, String sku) {
        insert("items", new Document("orderId", order).append("sku", sku));
    }

    private final class Orders implements OrderResolvers {
        @Override
        public Map<String, List<ItemRow>> items(GLDbContext context, List<String> keys) {
            calls.add("items " + keys.size());
            ItemFilter filter = ItemFilter.builder().orderIdFilter(GlidFilter.builder().in(keys).build()).build();
            if (throughClient) {
                context.client.queries.findItems(filter);
            }
            return context.rows.findItems(filter).stream().collect(Collectors.groupingBy(ItemRow::getOrderId));
        }
    }

    private final class Items implements ItemResolvers {
        @Override
        public Map<String, OrderRow> order(GLDbContext context, List<String> keys) {
            calls.add("order " + keys.size());
            OrderFilter filter = OrderFilter.builder().idFilter(GlidFilter.builder().in(keys).build()).build();
            if (throughClient) {
                context.client.queries.findOrders(filter);
            }
            return context.rows.findOrders(filter).stream().collect(Collectors.toMap(OrderRow::getId, o -> o));
        }
    }

    /** Reads through the client on purpose: the recursion ends with the hierarchy. */
    private final class Employees implements EmployeeResolvers {
        @Override
        public Map<String, List<EmployeeRow>> reports(GLDbContext context, List<String> keys) {
            calls.add("reports " + keys.size());
            return context.client.queries.findEmployees(EmployeeFilter.builder().managerIdFilter(GlidFilter.builder().in(keys).build()).build())
                    .stream()
                    .map(e -> new EmployeeRow(e.getId(), e.getName(), e.getManagerId()))
                    .collect(Collectors.groupingBy(EmployeeRow::getManagerId));
        }
    }

    @Test
    @SuppressWarnings("unchecked")
    void runsOneReadPerFieldAndLevel() {
        List<Map<String, Object>> users = client.queries.userOrders().stream().map(u -> u.toJson())
                .collect(Collectors.toList());
        assertEquals(Arrays.asList("users", "orders", "items"), commands);
        assertEquals(Arrays.asList("items 2"), calls);
        List<Map<String, Object>> orders = (List<Map<String, Object>>) users.get(0).get("orders");
        assertEquals(2, orders.size());
        assertEquals("apple", ((List<Map<String, Object>>) orders.get(0).get("items")).get(0).get("sku"));
        assertTrue(((List<?>) users.get(1).get("orders")).isEmpty());
    }

    @Test
    @SuppressWarnings("unchecked")
    void goesAsDeepAsTheOperationSelects() {
        Map<String, Object> first = client.queries.userDeep().get(0).toJson();
        assertEquals(Arrays.asList("users", "orders", "users", "orders"), commands);
        Map<String, Object> order = ((List<Map<String, Object>>) first.get("orders")).get(0);
        Map<String, Object> user = (Map<String, Object>) order.get("user");
        assertEquals(2, ((List<?>) user.get("orders")).size());
    }

    @Test
    void doesNotResolveWhatIsNotSelected() {
        assertEquals(2, client.queries.orderTotals().size());
        assertEquals(Arrays.asList("orders"), commands);
        assertTrue(calls.isEmpty());
    }

    @Test
    void sendsNoReadForNoDocuments() {
        assertTrue(client.queries.findUsers(UserFilter.builder().name("nobody").build()).isEmpty());
        assertEquals(Arrays.asList("users"), commands);
    }

    @Test
    void failsOnASecondValueForASingleField() {
        assertEquals("hi", client.queries.userProfiles().get(0).getProfile().getBio());
        assertNull(client.queries.userProfiles().get(1).getProfile());
        insert("profiles", new Document("userId", ann).append("bio", "again"));
        GLResolveException error = assertThrows(GLResolveException.class, () -> client.queries.userProfiles());
        assertTrue(error.getMessage().contains("User.profile has more than one value for " + ann), error.getMessage());
    }

    @Test
    void resolvesTheDocumentOfAWrite() {
        assertEquals(2, client.mutations.renameUser(UserFilter.builder().id(ann).build(), UserPatch.builder().name("anna").build())
                .getOrders().size());
    }

    @Test
    void readsRowsWithoutResolving() {
        List<OrderRow> rows = client.rows.findOrders(null);
        assertEquals(2, rows.size());
        assertEquals(Arrays.asList("orders"), commands);
        assertTrue(calls.isEmpty());
    }

    @Test
    void failsOnAResolverThatLoopsThroughTheClient() {
        List<Order> orders = client.queries.findOrders(null);
        assertEquals("ann", orders.get(0).getUser().getName());
        throughClient = true;
        GLResolveException error = assertThrows(GLResolveException.class, () -> client.queries.findItems(null));
        assertTrue(error.getMessage().contains("resolves back into itself"), error.getMessage());
        assertTrue(error.getMessage().contains("Read with context.rows"), error.getMessage());
    }

    @Test
    void letsARecursionThatEndsGoThrough() {
        String boss = insert("employees", new Document("name", "boss"));
        String lead = insert("employees", new Document("name", "lead").append("managerId", boss));
        insert("employees", new Document("name", "dev").append("managerId", lead));
        List<Employee> found = client.queries.findEmployees(EmployeeFilter.builder().name("boss").build());
        assertEquals("lead", found.get(0).getReports().get(0).getName());
        assertTrue(new ObjectId(boss).toHexString().equals(found.get(0).getId()));
    }

    @Test
    void aStoredKeyOfTheWrongTypeIsDecode() {
        for (Object stored : Arrays.asList(new ObjectId(ann), 5, new Document("a", 1), Arrays.asList(1))) {
            database.getCollection("orders").deleteMany(new Document());
            database.getCollection("orders").insertOne(new Document("user_id", stored).append("total", 1));
            GLDbException error = assertThrows(GLDbException.class, () -> client.queries.orderUsers());
            assertEquals(GLDbErrorKind.DECODE, error.getKind());
            assertTrue(error.getMessage().contains("userId"), error.getMessage());
        }
    }
}
