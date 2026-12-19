package dev.graphlink.data;

import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoDatabase;
import dev.graphlink.data.resolved.adapters.GLMongoAdapter;
import dev.graphlink.data.resolved.client.GLDbContext;
import dev.graphlink.data.resolved.client.GLResolveException;
import dev.graphlink.data.resolved.client.GraphLinkDataClient;
import dev.graphlink.data.resolved.inputs.GlidFilter;
import dev.graphlink.data.resolved.enums.Mood;
import dev.graphlink.data.resolved.enums.Region;
import dev.graphlink.data.resolved.inputs.OrderFilter;
import dev.graphlink.data.resolved.inputs.UserFilter;
import dev.graphlink.data.resolved.inputs.UserInput;
import dev.graphlink.data.resolved.inputs.UserPatch;
import dev.graphlink.data.resolved.resolvers.OrderResolvers;
import dev.graphlink.data.resolved.resolvers.UserResolvers;
import dev.graphlink.data.resolved.resolvers.UserLabelKey;
import dev.graphlink.data.resolved.resolvers.UserStatsKey;
import dev.graphlink.data.resolved.types.OrderRow;
import dev.graphlink.data.resolved.types.Stats;
import dev.graphlink.data.resolved.types.UserRow;
import dev.graphlink.data.resolved.types.User;
import dev.graphlink.data.resolved.types.User_IdMoodNickname_16dx8th;
import dev.graphlink.data.resolved.types.User_IdNameOrders;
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
import java.util.stream.Collectors;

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
        public Map<String, List<OrderRow>> orders(GLDbContext context, List<String> keys) {
            calls.add("orders " + keys.size() + " " + context.selection.storePaths());
            return context.rows.findOrders(OrderFilter.builder().userIdFilter(GlidFilter.builder().in(keys).build()).build()).stream()
                    .collect(Collectors.groupingBy(OrderRow::getUserId));
        }

        @Override
        public Stats stats(GLDbContext context, UserStatsKey key) {
            calls.add("stats " + key.getRegion() + " " + context.selection.paths());
            return withoutStats ? null : new Stats(key.getId().equals(ann) ? 3 : 0, null);
        }

        @Override
        public String label(GLDbContext context, UserLabelKey key) {
            return key.getDocument() + "-" + key.getFound() + "-" + key.getErr();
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
    }

    private final class Orders implements OrderResolvers {
        @Override
        public Map<String, UserRow> user(GLDbContext context, List<String> keys) {
            calls.add("user " + keys.size());
            return context.rows.findUsers(UserFilter.builder().idFilter(GlidFilter.builder().in(keys).build()).build()).stream()
                    .collect(Collectors.toMap(UserRow::getId, u -> u));
        }
    }

    @Test
    void resolvesOnlyWhatIsSelectedInOneCall() {
        List<User_IdNameOrders> found = client.queries.userOrders(null);
        assertEquals(Arrays.asList("orders 3 [userId, amount]", "user 2"), calls);
        User_IdNameOrders first = found.stream().filter(u -> u.getId().equals(ann)).findFirst().get();
        assertEquals(2, first.getOrders().size());
        assertEquals("ann", first.getOrders().get(0).getUser().getName());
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
        assertTrue(client.queries.userOrders(UserFilter.builder().name("nobody").build()).isEmpty());
        assertNull(client.queries.findUser(UserFilter.builder().name("nobody").build()));
        assertTrue(calls.isEmpty());
    }

    @Test
    void resolvesAWholeEntityAndTheDocumentOfAWrite() {
        User user = client.queries.findUser(UserFilter.builder().name("ann").build());
        assertEquals("secret", user.getPassword());
        assertEquals(2, user.getOrders().size());
        calls.clear();
        assertEquals("anna", client.mutations.renameUser(UserFilter.builder().id(ann).build(), UserPatch.builder().name("anna").build()).getName());
        assertFalse(calls.isEmpty());
    }

    @Test
    void neverStoresAResolvedField() {
        User user = client.queries.findUser(UserFilter.builder().id(ann).build());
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

    @Test
    void resolvesACompositeKeyWhoseFieldsAreNamedLikeGeneratedLocals() {
        database.getCollection("users").updateMany(new Document(),
                new Document("$set", new Document("document", "d").append("found", "f").append("err", "e")));
        client.queries.userLabels(null).forEach(user -> assertEquals("d-f-e", user.getLabel()));
    }
}
