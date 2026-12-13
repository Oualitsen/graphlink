package dev.graphlink.data;

import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoDatabase;
import dev.graphlink.data.users.adapters.GLMongoAdapter;
import dev.graphlink.data.users.client.GraphLinkDataClient;
import dev.graphlink.data.users.enums.GlPopFrom;
import dev.graphlink.data.users.enums.GlSortDirection;
import dev.graphlink.data.users.enums.GlUserSortField;
import dev.graphlink.data.users.enums.UserStatus;
import dev.graphlink.data.users.inputs.AddressInput;
import dev.graphlink.data.users.inputs.AddressPatch;
import dev.graphlink.data.users.inputs.GLPopUserOptions;
import dev.graphlink.data.users.inputs.GlDateTimeRequiredUpdate;
import dev.graphlink.data.users.inputs.GlFloatFilter;
import dev.graphlink.data.users.inputs.GlFloatUpdate;
import dev.graphlink.data.users.inputs.GlStringFilter;
import dev.graphlink.data.users.inputs.GlStringListRequiredUpdate;
import dev.graphlink.data.users.inputs.GlStringUpdate;
import dev.graphlink.data.users.inputs.UserFilter;
import dev.graphlink.data.users.inputs.UserInput;
import dev.graphlink.data.users.inputs.UserPatch;
import dev.graphlink.data.users.types.GlUpdateResult;
import dev.graphlink.data.users.types.GlUpsertResult;
import dev.graphlink.data.users.types.User;
import org.bson.Document;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.io.IOException;
import java.lang.reflect.Field;
import java.lang.reflect.Modifier;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.Arrays;
import java.util.Collections;
import java.util.Date;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** The writes of the generated database client against a real MongoDB. */
class GeneratedWritesTest {
    private static final String BOB = "65f100000000000000000001";
    private static final String DATE = "2026-04-01T10:00:00Z";

    private static MongoClient mongo;
    private static MongoDatabase database;
    private static GraphLinkDataClient client;

    @BeforeAll
    static void connect() {
        mongo = MongoClients.create(System.getenv().getOrDefault("MONGO_URI", "mongodb://127.0.0.1:27917"));
        database = mongo.getDatabase("graphlink_writes");
        client = new GraphLinkDataClient(new GLMongoAdapter(database));
    }

    @BeforeEach
    void seed() throws IOException {
        database.drop();
        Document cases = Document.parse(new String(
                Files.readAllBytes(Paths.get("../cases/binder_cases.json")), StandardCharsets.UTF_8));
        database.getCollection("users").insertMany(cases.get("seed", Document.class).getList("users", Document.class));
    }

    @AfterAll
    static void close() {
        mongo.close();
    }

    private static UserFilter named(String name) {
        return new UserFilter().name(name);
    }

    private static Document stored(String name) {
        return database.getCollection("users").find(new Document("user_name", name)).first();
    }

    private static UserInput input(String name) {
        return UserInput.builder().name(name).status(UserStatus.TRIAL).tags(Collections.singletonList("a"))
                .createdAt(DATE).build();
    }

    @Test
    void createsOne() {
        UserInput zed = UserInput.builder().name("zed").status(UserStatus.ACTIVE).tags(Collections.<String>emptyList())
                .address(AddressInput.builder().city("Nice").build()).createdAt(DATE).build();
        String id = client.mutations.createUser(zed);
        User found = client.queries.findUser(new UserFilter().id(id));
        assertEquals("zed", found.getName());
        assertEquals("Nice", found.getAddress().getCity());
        Document document = stored("zed");
        assertNotNull(document.getObjectId("_id"));
        assertEquals(Date.class, document.get("createdAt").getClass());
        assertFalse(document.containsKey("age"));
        assertFalse(document.get("address", Document.class).containsKey("zip"));
    }

    @Test
    void createsMany() {
        List<String> ids = client.mutations.createUsers(Arrays.asList(input("x"), input("y")));
        assertEquals("y", client.queries.findUser(new UserFilter().id(ids.get(1))).getName());
        assertEquals(Collections.emptyList(), client.mutations.createUsers(Collections.<UserInput>emptyList()));
        assertEquals(5L, client.queries.countUsers(null));
    }

    @Test
    void updatesMany() {
        GlUpdateResult result = client.mutations.banUsers(new UserFilter().ageFilter(new GlFloatFilter().gte(18.0)),
                new UserPatch().status(UserStatus.BANNED).ageUpdate(new GlFloatUpdate().inc(1.0))
                        .tagsUpdate(new GlStringListRequiredUpdate().pushAll("x", "y"))
                        .createdAtUpdate(new GlDateTimeRequiredUpdate().max("2027-01-01T00:00:00Z"))
                        .address(new AddressPatch().zip("1000")));
        assertEquals(2L, result.getMatched());
        assertEquals(2L, result.getModified());
        User bob = client.queries.findUser(named("bob"));
        assertEquals(26.0, bob.getAge());
        assertEquals(UserStatus.BANNED, bob.getStatus());
        assertEquals(Arrays.asList("vip", "x", "y"), bob.getTags());
        assertEquals("Paris", bob.getAddress().getCity());
        assertEquals("1000", bob.getAddress().getZip());
        assertEquals("2027-01-01T00:00:00Z", bob.getCreatedAt());
    }

    @Test
    void removesFromListsAndUnsets() {
        client.mutations.banUsers(named("bob"), new UserPatch()
                .nameUpdate(new GlStringUpdate().unset(true))
                .tagsUpdate(new GlStringListRequiredUpdate().pop(GlPopFrom.LAST)));
        User bob = client.queries.findUser(new UserFilter().id(BOB));
        assertNull(bob.getName());
        assertEquals(Collections.emptyList(), bob.getTags());
    }

    @Test
    void upserts() {
        UserPatch patch = new UserPatch().status(UserStatus.TRIAL)
                .createdAtUpdate(new GlDateTimeRequiredUpdate().setOnInsert(DATE))
                .tagsUpdate(new GlStringListRequiredUpdate().setOnInsert("new"));
        GlUpsertResult inserted = client.mutations.saveUser(named("zed"), patch);
        assertEquals(0L, inserted.getMatched());
        assertEquals("zed", client.queries.findUser(new UserFilter().id(inserted.getUpsertedId())).getName());
        GlUpsertResult matched = client.mutations.saveUser(named("zed"), patch);
        assertEquals(1L, matched.getMatched());
        assertNull(matched.getUpsertedId());
    }

    @Test
    void refusesUnknownMembersInsteadOfDroppingTheirCondition() {
        Set<String> declared = members(User.class);
        Set<String> filter = members(UserFilter.class);
        Set<String> patch = members(UserPatch.class);
        for (String member : filter) {
            assertTrue(Arrays.asList("and", "or", "not").contains(member)
                    || declared.contains(member) || declared.contains(member.replaceAll("Filter$", "")), member);
        }
        for (String member : patch) {
            assertTrue(declared.contains(member) || declared.contains(member.replaceAll("Update$", "")), member);
        }
        for (String typo : Arrays.asList("gtt", "nmae", "agee")) {
            assertFalse(filter.contains(typo) || patch.contains(typo), typo);
        }
        assertFalse(patch.contains("ageFilter"));
        assertEquals(3L, client.queries.countUsers(null));
    }

    private static Set<String> members(Class<?> type) {
        Set<String> names = new HashSet<>();
        for (Field field : type.getDeclaredFields()) {
            if (!field.isSynthetic() && !Modifier.isStatic(field.getModifiers())) {
                names.add(field.getName());
            }
        }
        return names;
    }

    @Test
    void deletes() {
        assertEquals(1L, client.mutations.deleteUsers(named("joe")).getDeleted());
        assertEquals(2L, client.queries.countUsers(null));
    }

    @Test
    void updatesAndReturnsOne() {
        User renamed = client.mutations.renameUser(new UserFilter().id(BOB), new UserPatch().name("robert"));
        assertEquals("robert", renamed.getName());
        assertNull(client.mutations.renameUser(named("nobody"), new UserPatch().name("x")));
    }

    @Test
    void popsOneInSortOrder() {
        User popped = client.mutations.popUser(new UserFilter().ageFilter(new GlFloatFilter().gt(0.0)),
                new GLPopUserOptions().sort(GlUserSortField.AGE, GlSortDirection.DESC));
        assertEquals("ann", popped.getName());
        assertEquals(2L, client.queries.countUsers(null));
    }

    @Test
    void refusesToWriteWithoutAFilter() {
        assertThrows(IllegalArgumentException.class, () -> client.mutations.deleteUsers(new UserFilter()));
        assertThrows(IllegalArgumentException.class, () -> client.mutations.deleteUsers(new UserFilter().name(null)));
        assertThrows(IllegalArgumentException.class, () -> client.mutations.deleteUsers(new UserFilter().and()));
        assertThrows(IllegalArgumentException.class,
                () -> client.mutations.deleteUsers(new UserFilter().and(new UserFilter())));
        assertThrows(IllegalArgumentException.class,
                () -> client.mutations.deleteUsers(new UserFilter().or(named("bob"), named(null))));
        assertEquals(3L, client.queries.countUsers(null));
    }

    @Test
    void refusesToWriteWithAFilterThatMatchesEveryDocument() {
        UserFilter excludingNone = new UserFilter().nameFilter(new GlStringFilter().nin());
        UserFilter nothing = new UserFilter().nameFilter(new GlStringFilter().in());
        for (UserFilter filter : Arrays.asList(
                excludingNone,
                new UserFilter().and(excludingNone),
                new UserFilter().or(named("bob"), excludingNone),
                new UserFilter().not(nothing),
                new UserFilter().not(new UserFilter().or()))) {
            assertThrows(IllegalArgumentException.class, () -> client.mutations.deleteUsers(filter));
        }
        assertEquals(3L, client.queries.countUsers(null));
        assertEquals(3L, client.queries.countUsers(excludingNone));
    }

    @Test
    void writesWhenAnotherConditionNarrowsTheFilter() {
        UserFilter nobody = new UserFilter().not(named("bob")).nameFilter(new GlStringFilter().in());
        assertEquals(0L, client.mutations.deleteUsers(nobody).getDeleted());
        assertEquals(0L, client.mutations.deleteUsers(new UserFilter().not(new UserFilter())).getDeleted());
        UserFilter bob = new UserFilter().name("bob").nameFilter(new GlStringFilter().nin());
        assertEquals(1L, client.mutations.deleteUsers(bob).getDeleted());
        assertEquals(2L, client.queries.countUsers(null));
    }

    @Test
    void refusesAPatchThatCannotBeApplied() {
        assertThrows(IllegalArgumentException.class, () -> client.mutations.banUsers(named("bob"), new UserPatch()));
        assertThrows(IllegalArgumentException.class, () -> client.mutations.banUsers(named("bob"),
                new UserPatch().age(1.0).ageUpdate(new GlFloatUpdate().inc(1.0))));
        assertThrows(IllegalArgumentException.class, () -> client.mutations.banUsers(named("bob"),
                new UserPatch().ageUpdate(new GlFloatUpdate().setOnInsert(1.0))));
        assertEquals(25.0, client.queries.findUser(named("bob")).getAge());
    }
}
