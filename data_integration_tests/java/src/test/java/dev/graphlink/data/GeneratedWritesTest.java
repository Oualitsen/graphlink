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
        return UserFilter.builder().name(name).build();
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
        User found = client.queries.findUser(UserFilter.builder().id(id).build());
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
        assertEquals("y", client.queries.findUser(UserFilter.builder().id(ids.get(1)).build()).getName());
        assertEquals(Collections.emptyList(), client.mutations.createUsers(Collections.<UserInput>emptyList()));
        assertEquals(5L, client.queries.countUsers(null));
    }

    @Test
    void updatesMany() {
        GlUpdateResult result = client.mutations.banUsers(UserFilter.builder().ageFilter(GlFloatFilter.builder().gte(18.0).build()).build(),
                UserPatch.builder().status(UserStatus.BANNED).ageUpdate(GlFloatUpdate.builder().inc(1.0).build())
                        .tagsUpdate(GlStringListRequiredUpdate.builder().pushAll(Arrays.asList("x", "y")).build())
                        .createdAtUpdate(GlDateTimeRequiredUpdate.builder().max("2027-01-01T00:00:00Z").build())
                        .address(AddressPatch.builder().zip("1000").build()).build());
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
        client.mutations.banUsers(named("bob"), UserPatch.builder()
                .nameUpdate(GlStringUpdate.builder().unset(true).build())
                .tagsUpdate(GlStringListRequiredUpdate.builder().pop(GlPopFrom.LAST).build()).build());
        User bob = client.queries.findUser(UserFilter.builder().id(BOB).build());
        assertNull(bob.getName());
        assertEquals(Collections.emptyList(), bob.getTags());
    }

    @Test
    void upserts() {
        UserPatch patch = UserPatch.builder().status(UserStatus.TRIAL)
                .createdAtUpdate(GlDateTimeRequiredUpdate.builder().setOnInsert(DATE).build())
                .tagsUpdate(GlStringListRequiredUpdate.builder().setOnInsert(Arrays.asList("new")).build()).build();
        GlUpsertResult inserted = client.mutations.saveUser(named("zed"), patch);
        assertEquals(0L, inserted.getMatched());
        assertEquals("zed", client.queries.findUser(UserFilter.builder().id(inserted.getUpsertedId()).build()).getName());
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
        User renamed = client.mutations.renameUser(UserFilter.builder().id(BOB).build(), UserPatch.builder().name("robert").build());
        assertEquals("robert", renamed.getName());
        assertNull(client.mutations.renameUser(named("nobody"), UserPatch.builder().name("x").build()));
    }

    @Test
    void popsOneInSortOrder() {
        User popped = client.mutations.popUser(UserFilter.builder().ageFilter(GlFloatFilter.builder().gt(0.0).build()).build(),
                new GLPopUserOptions().sort(GlUserSortField.AGE, GlSortDirection.DESC));
        assertEquals("ann", popped.getName());
        assertEquals(2L, client.queries.countUsers(null));
    }

    @Test
    void refusesToWriteWithoutAFilter() {
        assertThrows(IllegalArgumentException.class, () -> client.mutations.deleteUsers(UserFilter.builder().build()));
        assertThrows(IllegalArgumentException.class, () -> client.mutations.deleteUsers(UserFilter.builder().name(null).build()));
        assertThrows(IllegalArgumentException.class, () -> client.mutations.deleteUsers(UserFilter.builder().and(java.util.Collections.emptyList()).build()));
        assertThrows(IllegalArgumentException.class,
                () -> client.mutations.deleteUsers(UserFilter.builder().and(Arrays.asList(UserFilter.builder().build())).build()));
        assertThrows(IllegalArgumentException.class,
                () -> client.mutations.deleteUsers(UserFilter.builder().or(Arrays.asList(named("bob"), named(null))).build()));
        assertEquals(3L, client.queries.countUsers(null));
    }

    @Test
    void refusesToWriteWithAFilterThatMatchesEveryDocument() {
        UserFilter excludingNone = UserFilter.builder().nameFilter(GlStringFilter.builder().nin(java.util.Collections.emptyList()).build()).build();
        UserFilter nothing = UserFilter.builder().nameFilter(GlStringFilter.builder().in(java.util.Collections.emptyList()).build()).build();
        for (UserFilter filter : Arrays.asList(
                excludingNone,
                UserFilter.builder().and(Arrays.asList(excludingNone)).build(),
                UserFilter.builder().or(Arrays.asList(named("bob"), excludingNone)).build(),
                UserFilter.builder().not(nothing).build(),
                UserFilter.builder().not(UserFilter.builder().or(java.util.Collections.emptyList()).build()).build())) {
            assertThrows(IllegalArgumentException.class, () -> client.mutations.deleteUsers(filter));
        }
        assertEquals(3L, client.queries.countUsers(null));
        assertEquals(3L, client.queries.countUsers(excludingNone));
    }

    @Test
    void writesWhenAnotherConditionNarrowsTheFilter() {
        UserFilter nobody = UserFilter.builder().not(named("bob")).nameFilter(GlStringFilter.builder().in(java.util.Collections.emptyList()).build()).build();
        assertEquals(0L, client.mutations.deleteUsers(nobody).getDeleted());
        assertEquals(0L, client.mutations.deleteUsers(UserFilter.builder().not(UserFilter.builder().build()).build()).getDeleted());
        UserFilter bob = UserFilter.builder().name("bob").nameFilter(GlStringFilter.builder().nin(java.util.Collections.emptyList()).build()).build();
        assertEquals(1L, client.mutations.deleteUsers(bob).getDeleted());
        assertEquals(2L, client.queries.countUsers(null));
    }

    @Test
    void refusesAPatchThatCannotBeApplied() {
        assertThrows(IllegalArgumentException.class, () -> client.mutations.banUsers(named("bob"), UserPatch.builder().build()));
        assertThrows(IllegalArgumentException.class, () -> client.mutations.banUsers(named("bob"),
                UserPatch.builder().age(1.0).ageUpdate(GlFloatUpdate.builder().inc(1.0).build()).build()));
        assertThrows(IllegalArgumentException.class, () -> client.mutations.banUsers(named("bob"),
                UserPatch.builder().ageUpdate(GlFloatUpdate.builder().setOnInsert(1.0).build()).build()));
        assertEquals(25.0, client.queries.findUser(named("bob")).getAge());
    }
}
