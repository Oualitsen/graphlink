package dev.graphlink.data;

import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoDatabase;
import dev.graphlink.data.users.adapters.GLMongoAdapter;
import dev.graphlink.data.users.client.GraphLinkDataClient;
import dev.graphlink.data.users.enums.GlSortDirection;
import dev.graphlink.data.users.enums.GlUserSortField;
import dev.graphlink.data.users.enums.UserStatus;
import dev.graphlink.data.users.inputs.AddressFilter;
import dev.graphlink.data.users.inputs.GLFindUserOptions;
import dev.graphlink.data.users.inputs.GLFindUsersOptions;
import dev.graphlink.data.users.inputs.GlFloatFilter;
import dev.graphlink.data.users.inputs.GlidFilter;
import dev.graphlink.data.users.inputs.GlStringFilter;
import dev.graphlink.data.users.inputs.GlStringListFilter;
import dev.graphlink.data.users.inputs.GlUserStatusFilter;
import dev.graphlink.data.users.inputs.UserFilter;
import dev.graphlink.data.users.types.User;
import org.bson.Document;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;
import java.util.stream.Collectors;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** The generated database client against a real MongoDB. */
class GeneratedClientTest {
    private static final String BOB = "65f100000000000000000001";

    private static MongoClient mongo;
    private static GraphLinkDataClient client;

    @BeforeAll
    static void seed() throws IOException {
        mongo = MongoClients.create(System.getenv().getOrDefault("MONGO_URI", "mongodb://127.0.0.1:27917"));
        MongoDatabase database = mongo.getDatabase("graphlink_client");
        database.drop();
        Document cases = Document.parse(new String(
                Files.readAllBytes(Paths.get("../cases/binder_cases.json")), StandardCharsets.UTF_8));
        database.getCollection("users").insertMany(cases.get("seed", Document.class).getList("users", Document.class));
        client = new GraphLinkDataClient(new GLMongoAdapter(database));
    }

    @AfterAll
    static void close() {
        mongo.close();
    }

    private static List<String> names(UserFilter filter) {
        return client.queries.findUsers(filter, new GLFindUsersOptions().sort(GlUserSortField.NAME, GlSortDirection.ASC))
                .stream().map(User::getName).collect(Collectors.toList());
    }

    @Test
    void findsEverythingDecoded() {
        List<User> users = client.queries.findUsers(null);
        assertEquals(3, users.size());
        User bob = users.stream().filter(u -> u.getId().equals(BOB)).findFirst().get();
        assertEquals("bob", bob.getName());
        assertEquals(UserStatus.ACTIVE, bob.getStatus());
        assertEquals("Paris", bob.getAddress().getCity());
        assertEquals("2026-01-01T10:00:00Z", bob.getCreatedAt());
    }

    @Test
    void filtersByEqualityAndId() {
        assertEquals(Collections.singletonList("ann"), names(UserFilter.builder().name("ann").build()));
        assertEquals(Collections.singletonList("bob"), names(UserFilter.builder().id(BOB).build()));
        assertEquals(Arrays.asList("ann", "joe"), names(UserFilter.builder().idFilter(GlidFilter.builder().ne(BOB).build()).build()));
    }

    @Test
    void filtersWithOperators() {
        assertEquals(Collections.singletonList("bob"), names(UserFilter.builder()
                .statusFilter(GlUserStatusFilter.builder().in(Arrays.asList(UserStatus.ACTIVE, UserStatus.TRIAL)).build())
                .ageFilter(GlFloatFilter.builder().gte(18.0).lt(30.0).build()).build()));
        assertEquals(Collections.singletonList("bob"),
                names(UserFilter.builder().age(25.0).ageFilter(GlFloatFilter.builder().gt(10.0).build()).build()));
        assertEquals(Collections.singletonList("ann"), names(UserFilter.builder().nameFilter(GlStringFilter.builder().regex("^an").build()).build()));
        assertEquals(Collections.emptyList(), names(UserFilter.builder().statusFilter(GlUserStatusFilter.builder().in(java.util.Collections.emptyList()).build()).build()));
    }

    @Test
    void filtersListsAndEmbeddedDocuments() {
        assertEquals(Collections.singletonList("bob"), names(UserFilter.builder().tags("vip").build()));
        assertEquals(Collections.singletonList("ann"), names(UserFilter.builder().tagsFilter(GlStringListFilter.builder().size(0).build()).build()));
        assertEquals(Collections.singletonList("ann"), names(UserFilter.builder().address(AddressFilter.builder().city("Lyon").build()).build()));
    }

    @Test
    void combinesFilters() {
        UserFilter vip = UserFilter.builder().tags("vip").build();
        UserFilter inLyon = UserFilter.builder().address(AddressFilter.builder().city("Lyon").build()).build();
        assertEquals(Arrays.asList("ann", "bob"), names(UserFilter.builder().or(Arrays.asList(vip, inLyon)).build()));
        assertEquals(Collections.singletonList("joe"), names(UserFilter.builder().not(UserFilter.builder().or(Arrays.asList(vip, inLyon)).build()).build()));
        assertEquals(Collections.emptyList(), names(UserFilter.builder().and(Arrays.asList(vip, inLyon)).build()));
        assertEquals(Collections.emptyList(), names(UserFilter.builder().or(java.util.Collections.emptyList()).build()));
    }

    @Test
    void pages() {
        List<User> page = client.queries.findUsers(null,
                new GLFindUsersOptions().sort(GlUserSortField.CREATED_AT, GlSortDirection.DESC).limit(1).skip(1));
        assertEquals("ann", page.get(0).getName());
        assertEquals(1, page.size());
    }

    @Test
    void findsOne() {
        assertEquals("bob", client.queries.findUser(UserFilter.builder().name("bob").build()).getName());
        assertNull(client.queries.findUser(UserFilter.builder().name("nobody").build()));
        assertThrows(dev.graphlink.data.users.client.GLDbException.class, () -> client.queries.findUser(UserFilter.builder().build()));
        assertEquals("joe", client.queries.findUser(UserFilter.builder().build(),
                new GLFindUserOptions().sort(GlUserSortField.AGE, GlSortDirection.ASC)).getName());
    }

    @Test
    void countsAndChecks() {
        assertEquals(3L, client.queries.countUsers(null));
        assertEquals(1L, client.queries.countUsers(UserFilter.builder().status(UserStatus.BANNED).build()));
        assertTrue(client.queries.hasUser(UserFilter.builder().name("bob").build()));
    }

    @Test
    void fetchesOnlyTheSelection() {
        assertEquals("bob", client.queries.userNames(UserFilter.builder().id(BOB).build()).get(0).getName());
    }
}
