package dev.graphlink.data;

import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoCollection;
import com.mongodb.client.MongoDatabase;
import dev.graphlink.data.users.adapters.GLMongoAdapter;
import dev.graphlink.data.users.client.GraphLinkDataClient;
import dev.graphlink.data.users.enums.GlSortDirection;
import dev.graphlink.data.users.enums.GlUserSortField;
import dev.graphlink.data.users.enums.UserStatus;
import dev.graphlink.data.users.inputs.AddressFilter;
import dev.graphlink.data.users.inputs.GLFindUsersOptions;
import dev.graphlink.data.users.inputs.GlDateTimeRequiredUpdate;
import dev.graphlink.data.users.inputs.GlStringListRequiredUpdate;
import dev.graphlink.data.users.inputs.GlStringFilter;
import dev.graphlink.data.users.inputs.UserFilter;
import dev.graphlink.data.users.inputs.UserInput;
import dev.graphlink.data.users.inputs.UserPatch;
import dev.graphlink.data.users.types.GlUpsertResult;
import dev.graphlink.data.users.types.User;
import org.bson.Document;
import org.bson.types.ObjectId;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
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

/** Edge cases of reads and writes that the feature tests do not reach. */
class HardeningTest {
    private static final String BOB = "65f100000000000000000001";

    private static MongoClient mongo;
    private static MongoDatabase database;
    private static MongoCollection<Document> users;
    private static GraphLinkDataClient client;

    @BeforeAll
    static void connect() {
        mongo = MongoClients.create(System.getenv().getOrDefault("MONGO_URI", "mongodb://127.0.0.1:27917"));
        database = mongo.getDatabase("graphlink_hardening");
        users = database.getCollection("users");
        client = new GraphLinkDataClient(new GLMongoAdapter(database));
    }

    @BeforeEach
    void seed() throws IOException {
        database.drop();
        Document cases = Document.parse(new String(
                Files.readAllBytes(Paths.get("../cases/binder_cases.json")), StandardCharsets.UTF_8));
        users.insertMany(cases.get("seed", Document.class).getList("users", Document.class));
    }

    @AfterAll
    static void close() {
        mongo.close();
    }

    private static Document raw(String name) {
        return new Document("user_name", name).append("status", "ACTIVE").append("tags", Collections.emptyList())
                .append("createdAt", new Date(0));
    }

    private static List<String> names(UserFilter filter) {
        return client.queries.findUsers(filter, new GLFindUsersOptions().sort(GlUserSortField.NAME, GlSortDirection.ASC))
                .stream().map(User::getName).collect(Collectors.toList());
    }

    // Paging

    @Test
    void aLimitOfZeroReturnsNoRow() {
        assertEquals(0, client.queries.findUsers(null, new GLFindUsersOptions().limit(0)).size());
    }

    @Test
    void aNegativeLimitOrSkipIsRefusedBeforeTheDatabase() {
        assertThrows(IllegalArgumentException.class,
                () -> client.queries.findUsers(null, new GLFindUsersOptions().limit(-1)));
        assertThrows(IllegalArgumentException.class,
                () -> client.queries.findUsers(null, new GLFindUsersOptions().skip(-1)));
    }

    @Test
    void pagesSortedOnEqualValuesCoverEveryDocumentOnce() {
        database.drop();
        for (int i = 0; i < 50; i++) {
            users.insertOne(raw("u" + i));
        }
        java.util.Set<String> seen = new java.util.TreeSet<>();
        for (int page = 0; page < 10; page++) {
            client.queries.findUsers(null, new GLFindUsersOptions().sort(GlUserSortField.STATUS, GlSortDirection.ASC)
                    .skip(page * 5).limit(5)).forEach(user -> seen.add(user.getName()));
        }
        assertEquals(50, seen.size());
    }

    @Test
    void sortsBySeveralFieldsInCallOrder() {
        users.insertOne(raw("bob").append("age", 99.0));
        List<User> found = client.queries.findUsers(new UserFilter().name("bob"), new GLFindUsersOptions()
                .sort(GlUserSortField.NAME, GlSortDirection.ASC).sort(GlUserSortField.AGE, GlSortDirection.DESC));
        assertEquals(Arrays.asList(99.0, 25.0), found.stream().map(User::getAge).collect(Collectors.toList()));
    }

    // Filters that hold nothing

    @Test
    void anEmptyEmbeddedFilterIsNoCondition() {
        assertEquals(Arrays.asList("ann", "bob", "joe"), names(new UserFilter().address(new AddressFilter())));
        assertEquals(Arrays.asList("ann", "bob", "joe"), names(new UserFilter().address(new AddressFilter().city(null))));
        assertThrows(IllegalArgumentException.class,
                () -> client.mutations.deleteUsers(new UserFilter().address(new AddressFilter())));
    }

    @Test
    void anEmptyOperatorFilterIsNoCondition() {
        assertEquals(Arrays.asList("ann", "bob", "joe"), names(new UserFilter().nameFilter(new GlStringFilter())));
        assertThrows(IllegalArgumentException.class,
                () -> client.mutations.deleteUsers(new UserFilter().nameFilter(new GlStringFilter())));
    }

    @Test
    void anEmptyStringIsAValueNotAMissingCondition() {
        users.insertOne(raw(""));
        assertEquals(Collections.singletonList(""), names(new UserFilter().name("")));
        assertEquals(1L, client.mutations.deleteUsers(new UserFilter().name("")).getDeleted());
        assertEquals(3L, client.queries.countUsers(null));
    }

    @Test
    void valuesThatLookLikeOperatorsAreCompared() {
        users.insertOne(raw("$gt"));
        users.insertOne(raw("a.b"));
        assertEquals(Collections.singletonList("$gt"), names(new UserFilter().name("$gt")));
        assertEquals(Collections.singletonList("a.b"), names(new UserFilter().nameFilter(new GlStringFilter().in("a.b"))));
        client.mutations.banUsers(new UserFilter().name("$gt"), new UserPatch().name("$set"));
        assertEquals(Collections.singletonList("$set"), names(new UserFilter().name("$set")));
    }

    @Test
    void regexOptionsWithoutARegexAreRefusedBeforeTheDatabase() {
        assertThrows(IllegalArgumentException.class,
                () -> names(new UserFilter().nameFilter(new GlStringFilter().regexOptions("i"))));
    }

    // Documents written by other programs

    @Test
    void readsAnExplicitNullLikeAMissingField() {
        users.insertOne(raw("nil").append("age", null).append("address", null));
        User nil = client.queries.findUser(new UserFilter().name("nil"));
        assertNull(nil.getAge());
        assertNull(nil.getAddress());
    }

    @Test
    void isNullAlsoFindsAnExplicitNull() {
        users.insertOne(raw("nil").append("age", null));
        assertTrue(names(new UserFilter().ageFilter(new dev.graphlink.data.users.inputs.GlFloatFilter().isNull(true)))
                .contains("nil"));
    }

    @Test
    void ignoresFieldsTheSchemaDoesNotDeclare() {
        users.insertOne(raw("old").append("legacy", new Document("x", 1)).append("address", new Document("city", "Nice").append("street", "x")));
        assertEquals("Nice", client.queries.findUser(new UserFilter().name("old")).getAddress().getCity());
    }

    @Test
    void readsAFloatStoredAsAnInteger() {
        users.insertOne(raw("int").append("age", 30));
        users.insertOne(raw("long").append("age", 31L));
        assertEquals(30.0, client.queries.findUser(new UserFilter().name("int")).getAge());
        assertEquals(31.0, client.queries.findUser(new UserFilter().name("long")).getAge());
    }

    @Test
    void aValueOfTheWrongTypeNamesTheField() {
        users.insertOne(raw("typed").append("user_name", 42).append("status", "ACTIVE"));
        RuntimeException error = assertThrows(RuntimeException.class,
                () -> client.queries.findUsers(new UserFilter().statusFilter(null)));
        assertTrue(String.valueOf(error.getMessage()).contains("name"), String.valueOf(error));
    }

    @Test
    void aMissingRequiredFieldNamesTheField() {
        users.insertOne(new Document("user_name", "broken").append("tags", Collections.emptyList()).append("createdAt", new Date(0)));
        IllegalArgumentException error = assertThrows(IllegalArgumentException.class,
                () -> client.queries.findUser(new UserFilter().name("broken")));
        assertTrue(error.getMessage().contains("status"), error.getMessage());
    }

    @Test
    void anUnknownEnumValueNamesTheValue() {
        users.insertOne(raw("enum").append("status", "DELETED"));
        IllegalArgumentException error = assertThrows(IllegalArgumentException.class,
                () -> client.queries.findUser(new UserFilter().name("enum")));
        assertTrue(error.getMessage().contains("DELETED"), error.getMessage());
    }

    // Dates

    @Test
    void writesADateWithAnOffsetAsTheSameInstant() {
        String id = client.mutations.createUser(UserInput.builder().name("zed").status(UserStatus.TRIAL)
                .tags(Collections.<String>emptyList()).createdAt("2026-04-01T12:00:00+02:00").build());
        assertEquals("2026-04-01T10:00:00Z", client.queries.findUser(new UserFilter().id(id)).getCreatedAt());
    }

    @Test
    void keepsTheMillisecondsOfADate() {
        String id = client.mutations.createUser(UserInput.builder().name("zed").status(UserStatus.TRIAL)
                .tags(Collections.<String>emptyList()).createdAt("2026-04-01T10:00:00.123Z").build());
        assertEquals("2026-04-01T10:00:00.123Z", client.queries.findUser(new UserFilter().id(id)).getCreatedAt());
    }

    @Test
    void aDateBelowTheMillisecondIsRefusedNotTruncated() {
        assertThrows(IllegalArgumentException.class, () -> client.mutations.createUser(UserInput.builder().name("zed")
                .status(UserStatus.TRIAL).tags(Collections.<String>emptyList()).createdAt("2026-04-01T10:00:00.123456Z").build()));
    }

    @Test
    void aDateWithoutAnOffsetIsRefused() {
        assertThrows(IllegalArgumentException.class, () -> client.mutations.createUser(UserInput.builder().name("zed")
                .status(UserStatus.TRIAL).tags(Collections.<String>emptyList()).createdAt("2026-04-01T10:00:00").build()));
        assertEquals(3L, client.queries.countUsers(null));
    }

    @Test
    void aTextThatIsNoDateIsRefused() {
        assertThrows(IllegalArgumentException.class, () -> client.mutations.createUser(UserInput.builder().name("zed")
                .status(UserStatus.TRIAL).tags(Collections.<String>emptyList()).createdAt("yesterday").build()));
        assertEquals(3L, client.queries.countUsers(null));
    }

    @Test
    void readsADateBefore1970() {
        users.insertOne(raw("old").append("createdAt", Date.from(java.time.Instant.parse("1969-07-20T20:17:00Z"))));
        assertEquals("1969-07-20T20:17:00Z", client.queries.findUser(new UserFilter().name("old")).getCreatedAt());
    }

    // Ids

    @Test
    void aMalformedIdIsRefused() {
        assertThrows(IllegalArgumentException.class, () -> client.queries.findUser(new UserFilter().id("not-an-id")));
    }

    @Test
    void upsertsWithTheIdOfTheFilter() {
        String id = new ObjectId().toHexString();
        GlUpsertResult result = client.mutations.saveUser(new UserFilter().id(id), new UserPatch().name("zed")
                .status(UserStatus.TRIAL).createdAtUpdate(new GlDateTimeRequiredUpdate().setOnInsert("2026-04-01T10:00:00Z"))
                .tagsUpdate(new GlStringListRequiredUpdate().setOnInsert("new")));
        assertEquals(id, result.getUpsertedId());
        assertEquals("zed", client.queries.findUser(new UserFilter().id(id)).getName());
    }

    @Test
    void anUpsertThatInsertsADocumentItCannotReadBackIsRefused() {
        assertThrows(IllegalArgumentException.class,
                () -> client.mutations.saveUser(new UserFilter().name("zed"), new UserPatch().name("zed")));
        assertEquals(3L, client.queries.countUsers(null));
    }

    @Test
    void aFailedBatchReportsTheIdsItWrote() {
        dev.graphlink.data.complex.client.GraphLinkDataClient complex =
                new dev.graphlink.data.complex.client.GraphLinkDataClient(
                        new dev.graphlink.data.complex.adapters.GLMongoAdapter(database));
        dev.graphlink.data.complex.inputs.ProductInput cup = dev.graphlink.data.complex.inputs.ProductInput.builder()
                .sku("cup").title("Cup").price("1.00").stock(1).build();
        dev.graphlink.data.complex.inputs.ProductInput pen = dev.graphlink.data.complex.inputs.ProductInput.builder()
                .sku("pen").title("Pen").price("1.00").stock(1).build();
        dev.graphlink.data.complex.client.GLDbException failed = assertThrows(dev.graphlink.data.complex.client.GLDbException.class,
                () -> complex.mutations.createProducts(Arrays.asList(pen, cup, cup)));
        assertEquals(Arrays.asList("pen", "cup"), failed.getWritten());
        assertEquals(2, complex.queries.findProducts(null).size());
    }

    // Single results

    @Test
    void popReturnsNullWhenNothingMatches() {
        assertNull(client.mutations.popUser(new UserFilter().name("nobody")));
        assertEquals(3L, client.queries.countUsers(null));
    }

    @Test
    void renamingToTheSameValueStillReturnsTheDocument() {
        User bob = client.mutations.renameUser(new UserFilter().id(BOB), new UserPatch().name("bob"));
        assertNotNull(bob);
        assertEquals("bob", bob.getName());
    }

    private static void seedNames() {
        users.deleteMany(new Document());
        users.insertMany(Arrays.asList(raw("bob"), raw("ann"), raw(null), new Document("status", "ACTIVE")
                .append("tags", Collections.emptyList()).append("createdAt", new Date(0))));
    }

    @Test
    void isNullCombinesWithNe() {
        seedNames();
        assertEquals(Collections.singletonList("ann"), names(new UserFilter().nameFilter(new GlStringFilter().ne("bob").isNull(false))));
    }

    @Test
    void isNullCombinesWithEq() {
        seedNames();
        assertEquals(Collections.emptyList(), names(new UserFilter().nameFilter(new GlStringFilter().eq("bob").isNull(true))));
    }

    @Test
    void anUpdateWithIsNullAndNeLeavesTheExcludedDocument() {
        seedNames();
        client.mutations.banUsers(new UserFilter().nameFilter(new GlStringFilter().ne("bob").isNull(false)),
                new UserPatch().status(UserStatus.BANNED));
        assertEquals(Collections.singletonList("ann"), names(new UserFilter().status(UserStatus.BANNED)));
    }
}
