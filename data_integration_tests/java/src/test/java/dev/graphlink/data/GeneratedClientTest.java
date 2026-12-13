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
        assertEquals(Collections.singletonList("ann"), names(new UserFilter().name("ann")));
        assertEquals(Collections.singletonList("bob"), names(new UserFilter().id(BOB)));
        assertEquals(Arrays.asList("ann", "joe"), names(new UserFilter().idFilter(new GlidFilter().ne(BOB))));
    }

    @Test
    void filtersWithOperators() {
        assertEquals(Collections.singletonList("bob"), names(new UserFilter()
                .statusFilter(new GlUserStatusFilter().in(UserStatus.ACTIVE, UserStatus.TRIAL))
                .ageFilter(new GlFloatFilter().gte(18.0).lt(30.0))));
        assertEquals(Collections.singletonList("bob"),
                names(new UserFilter().age(25.0).ageFilter(new GlFloatFilter().gt(10.0))));
        assertEquals(Collections.singletonList("ann"), names(new UserFilter().nameFilter(new GlStringFilter().regex("^an"))));
        assertEquals(Collections.emptyList(), names(new UserFilter().statusFilter(new GlUserStatusFilter().in())));
    }

    @Test
    void filtersListsAndEmbeddedDocuments() {
        assertEquals(Collections.singletonList("bob"), names(new UserFilter().tags("vip")));
        assertEquals(Collections.singletonList("ann"), names(new UserFilter().tagsFilter(new GlStringListFilter().size(0))));
        assertEquals(Collections.singletonList("ann"), names(new UserFilter().address(new AddressFilter().city("Lyon"))));
    }

    @Test
    void combinesFilters() {
        UserFilter vip = new UserFilter().tags("vip");
        UserFilter inLyon = new UserFilter().address(new AddressFilter().city("Lyon"));
        assertEquals(Arrays.asList("ann", "bob"), names(new UserFilter().or(vip, inLyon)));
        assertEquals(Collections.singletonList("joe"), names(new UserFilter().not(new UserFilter().or(vip, inLyon))));
        assertEquals(Collections.emptyList(), names(new UserFilter().and(vip, inLyon)));
        assertEquals(Collections.emptyList(), names(new UserFilter().or()));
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
        assertEquals("bob", client.queries.findUser(new UserFilter().name("bob")).getName());
        assertNull(client.queries.findUser(new UserFilter().name("nobody")));
        assertThrows(dev.graphlink.data.users.client.GLDbException.class, () -> client.queries.findUser(new UserFilter()));
        assertEquals("joe", client.queries.findUser(new UserFilter(),
                new GLFindUserOptions().sort(GlUserSortField.AGE, GlSortDirection.ASC)).getName());
    }

    @Test
    void countsAndChecks() {
        assertEquals(3L, client.queries.countUsers(null));
        assertEquals(1L, client.queries.countUsers(new UserFilter().status(UserStatus.BANNED)));
        assertTrue(client.queries.hasUser(new UserFilter().name("bob")));
    }

    @Test
    void fetchesOnlyTheSelection() {
        assertEquals("bob", client.queries.userNames(new UserFilter().id(BOB)).get(0).getName());
    }
}
