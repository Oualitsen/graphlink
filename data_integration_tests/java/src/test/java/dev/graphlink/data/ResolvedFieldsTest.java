package dev.graphlink.data;

import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoDatabase;
import dev.graphlink.data.resolved.adapters.GLMongoAdapter;
import dev.graphlink.data.resolved.client.GLDbContext;
import dev.graphlink.data.resolved.client.GLResolveException;
import dev.graphlink.data.resolved.client.GraphLinkDataClient;
import dev.graphlink.data.resolved.enums.Mood;
import dev.graphlink.data.resolved.enums.Region;
import dev.graphlink.data.resolved.inputs.OrderFilter;
import dev.graphlink.data.resolved.inputs.UserFilter;
import dev.graphlink.data.resolved.inputs.UserInput;
import dev.graphlink.data.resolved.inputs.UserPatch;
import dev.graphlink.data.resolved.resolvers.OrderResolvers;
import dev.graphlink.data.resolved.resolvers.UserResolvers;
import dev.graphlink.data.resolved.resolvers.UserStatsKey;
import dev.graphlink.data.resolved.types.Order;
import dev.graphlink.data.resolved.types.Order_CreatedAtTotalUserId;
import dev.graphlink.data.resolved.types.Order_TotalUserUserId;
import dev.graphlink.data.resolved.types.Stats;
import dev.graphlink.data.resolved.types.Stats_Visits;
import dev.graphlink.data.resolved.types.User;
import dev.graphlink.data.resolved.types.User_IdMoodNickname_16dx8th;
import dev.graphlink.data.resolved.types.User_IdNameOrders;
import dev.graphlink.data.resolved.types.User_Name;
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
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** `@glResolved` with hand-written resolvers against a real MongoDB. */
class ResolvedFieldsTest {
    private static MongoClient mongo;
    private static MongoDatabase database;

    private final List<String> calls = new ArrayList<>();
    private final Users users = new Users();
    private GraphLinkDataClient client;
    private String ann;
    private String bob;
    private String joe;

    @BeforeAll
    static void connect() {
        mongo = MongoClients.create(System.getenv().getOrDefault("MONGO_URI", "mongodb://127.0.0.1:27917"));
        database = mongo.getDatabase("graphlink_resolved");
    }

    @AfterAll
    static void close() {
        mongo.close();
    }

    @BeforeEach
    void seed() {
        database.drop();
        client = new GraphLinkDataClient(new GLMongoAdapter(database), users, new Orders());
        ann = client.mutations.createUser(UserInput.builder().name("ann").region(Region.NORTH).nickname("a").build());
        bob = client.mutations.createUser(UserInput.builder().name("bob").region(Region.NORTH).build());
        joe = client.mutations.createUser(UserInput.builder().name("joe").region(Region.SOUTH).nickname("a").build());
        order(ann, 10);
        order(ann, 20);
        order(joe, 5);
        calls.clear();
    }

    private static void order(String user, int total) {
        database.getCollection("orders").insertOne(new Document("userId", user).append("amount", total)
                .append("createdAt", new Date()));
    }

    /** Reads the orders through the client the context carries. */
    private final class Users implements UserResolvers {
        boolean withoutStats;

        @Override
        public Map<String, List<Order_TotalUserUserId>> orders_TotalUserUserId(GLDbContext context, List<String> keys) {
            calls.add("orders " + keys.size() + " " + context.selection.storePaths());
            Map<String, List<Order_TotalUserUserId>> found = new LinkedHashMap<>();
            for (String key : keys) {
                for (Order_CreatedAtTotalUserId order : context.client.queries.plainOrders(new OrderFilter().userId(key))) {
                    found.computeIfAbsent(key, k -> new ArrayList<>())
                            .add(new Order_TotalUserUserId(key, order.getTotal(), new User_Name("owner of " + order.getTotal())));
                }
            }
            return found;
        }

        @Override
        public Stats_Visits stats_Visits(GLDbContext context, UserStatsKey key) {
            calls.add("stats " + key.getRegion() + " " + context.selection.paths());
            return withoutStats ? null : new Stats_Visits(key.getId().equals(ann) ? 3 : 0);
        }

        @Override
        public Map<String, String> password(GLDbContext context, List<String> keys) {
            calls.add("password " + keys.size());
            return Collections.singletonMap(ann, "secret");
        }

        @Override
        public Map<String, Mood> mood(GLDbContext context, List<String> keys) {
            calls.add("mood " + keys);
            return Collections.singletonMap("a", Mood.GOOD);
        }

        @Override
        public Map<Region, Integer> rank(GLDbContext context, List<Region> keys) {
            calls.add("rank " + keys);
            Map<Region, Integer> ranks = new LinkedHashMap<>();
            keys.forEach(region -> ranks.put(region, region == Region.NORTH ? 1 : 2));
            return ranks;
        }

        @Override
        public Map<String, List<Order>> orders(GLDbContext context, List<String> keys) {
            calls.add("all orders");
            return Collections.emptyMap();
        }

        @Override
        public Stats stats(GLDbContext context, UserStatsKey key) {
            calls.add("all stats");
            return new Stats(1, null);
        }
    }

    private final class Orders implements OrderResolvers {
        @Override
        public Map<String, User> user(GLDbContext context, List<String> keys) {
            calls.add("user " + keys.size());
            return Collections.emptyMap();
        }
    }

    @Test
    void resolvesOnlyWhatIsSelectedInOneCall() {
        List<User_IdNameOrders> found = client.queries.userOrders(null);
        assertEquals(Collections.singletonList("orders 3 [userId, amount]"), calls);
        User_IdNameOrders first = found.stream().filter(u -> u.getId().equals(ann)).findFirst().get();
        assertEquals(2, first.getOrders().size());
        assertEquals("owner of 10", first.getOrders().get(0).getUser().getName());
        assertTrue(found.stream().filter(u -> u.getId().equals(bob)).findFirst().get().getOrders().isEmpty());
    }

    @Test
    void callsNothingWhenNothingResolvedIsSelected() {
        assertEquals(3, client.queries.userNames().size());
        assertTrue(calls.isEmpty());
    }

    @Test
    void callsOncePerKeyWithoutBatching() {
        assertEquals(3, client.queries.userStats(null).stream().filter(u -> u.getName().equals("ann")).findFirst().get()
                .getStats().getVisits());
        assertEquals(Arrays.asList("stats NORTH [visits]", "stats NORTH [visits]", "stats SOUTH [visits]"), calls);
    }

    @Test
    void failsWhenANonNullFieldHasNoValue() {
        users.withoutStats = true;
        assertThrows(GLResolveException.class, () -> client.queries.userStats(null));
    }

    @Test
    void sharesKeysAndSkipsNullOnes() {
        List<User_IdMoodNickname_16dx8th> found = client.queries.userMoods(null);
        assertEquals(Arrays.asList("password 3", "mood [a]", "rank [NORTH, SOUTH]"), calls);
        for (User_IdMoodNickname_16dx8th user : found) {
            assertEquals(user.getId().equals(ann) ? "secret" : null, user.getPassword());
            assertEquals(user.getId().equals(bob) ? null : Mood.GOOD, user.getMood());
            assertEquals(user.getId().equals(joe) ? 2 : 1, user.getRank());
        }
    }

    @Test
    void doesNotAskForNoDocuments() {
        assertTrue(client.queries.userOrders(new UserFilter().name("nobody")).isEmpty());
        assertNull(client.queries.findUser(new UserFilter().name("nobody")));
        assertTrue(calls.isEmpty());
    }

    @Test
    void resolvesAWholeEntityAndTheDocumentOfAWrite() {
        User user = client.queries.findUser(new UserFilter().name("ann"));
        assertEquals("secret", user.getPassword());
        assertTrue(user.getOrders().isEmpty());
        calls.clear();
        assertEquals("anna", client.mutations.renameUser(new UserFilter().id(ann), new UserPatch().name("anna")).getName());
        assertFalse(calls.isEmpty());
    }

    @Test
    void neverStoresAResolvedField() {
        User user = client.queries.findUser(new UserFilter().id(ann));
        assertFalse(user.toStore().containsKey("password"));
        assertFalse(user.toStore().containsKey("orders"));
        assertEquals("ann", database.getCollection("users").find(new Document("_id", new ObjectId(ann))).first()
                .get("user_name"));
    }

    @Test
    void needsEveryResolver() {
        assertThrows(NullPointerException.class,
                () -> new GraphLinkDataClient(new GLMongoAdapter(database), null, new Orders()));
    }
}
