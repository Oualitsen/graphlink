package dev.graphlink.data;

import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoDatabase;
import dev.graphlink.data.complex.enums.Priority;
import dev.graphlink.data.complex.enums.Status;
import dev.graphlink.data.complex.inputs.CustomerFilter;
import dev.graphlink.data.complex.inputs.CounterInput;
import dev.graphlink.data.complex.inputs.TallyInput;
import dev.graphlink.data.complex.inputs.CounterPatch;
import dev.graphlink.data.complex.inputs.CustomerInput;
import dev.graphlink.data.complex.inputs.CustomerPatch;
import dev.graphlink.data.complex.inputs.CounterFilter;
import dev.graphlink.data.complex.inputs.GlDateTimeFilter;
import dev.graphlink.data.complex.inputs.ProductFilter;
import dev.graphlink.data.complex.inputs.ProfileInput;
import dev.graphlink.data.complex.inputs.ProfilePatch;
import dev.graphlink.data.complex.inputs.AddressInput;
import dev.graphlink.data.users.enums.GlSortDirection;
import dev.graphlink.data.users.enums.GlUserSortField;
import dev.graphlink.data.users.enums.UserStatus;
import dev.graphlink.data.users.inputs.GLFindUsersOptions;
import dev.graphlink.data.users.inputs.GlUserStatusFilter;
import dev.graphlink.data.users.inputs.GlidFilter;
import dev.graphlink.data.users.inputs.UserFilter;
import dev.graphlink.data.users.inputs.UserInput;
import dev.graphlink.data.users.inputs.UserPatch;
import dev.graphlink.data.users.types.User;
import org.bson.Document;
import org.bson.types.Decimal128;
import org.bson.types.ObjectId;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.function.Executable;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Date;
import java.util.List;
import java.util.stream.Collectors;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.fail;

/** Values a caller or another program can get wrong, on the users, complex and native-writes schemas. */
class EdgeCasesTest {
    private static final String ANN = "65f100000000000000000002";

    private static MongoClient mongo;
    private static MongoDatabase database;
    private static dev.graphlink.data.users.client.GraphLinkDataClient users;
    private static dev.graphlink.data.complex.client.GraphLinkDataClient complex;
    private static dev.graphlink.data.nativew.client.GraphLinkDataClient nativew;
    private static dev.graphlink.data.nativeq.client.GraphLinkDataClient nativeq;

    @BeforeAll
    static void connect() {
        mongo = MongoClients.create(System.getenv().getOrDefault("MONGO_URI", "mongodb://127.0.0.1:27917"));
        database = mongo.getDatabase("graphlink_edge_cases");
        users = new dev.graphlink.data.users.client.GraphLinkDataClient(
                new dev.graphlink.data.users.adapters.GLMongoAdapter(database));
        complex = new dev.graphlink.data.complex.client.GraphLinkDataClient(
                new dev.graphlink.data.complex.adapters.GLMongoAdapter(database));
        nativew = new dev.graphlink.data.nativew.client.GraphLinkDataClient(
                new dev.graphlink.data.nativew.adapters.GLMongoAdapter(database));
        nativeq = new dev.graphlink.data.nativeq.client.GraphLinkDataClient(
                new dev.graphlink.data.nativeq.adapters.GLMongoAdapter(database));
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

    private static void refused(Executable call) {
        IllegalArgumentException error = assertThrows(IllegalArgumentException.class, call);
        try {
            String kind = String.valueOf(error.getClass().getMethod("getKind").invoke(error));
            assertTrue(!kind.equals("DATABASE") && !kind.equals("DUPLICATE_KEY"), "refused by the server, not by the client: " + error);
        } catch (ReflectiveOperationException notAGLDbException) {
            // a refusal of another class is the client's
        }
    }

    private static UserInput.Builder user(String name) {
        return UserInput.builder().name(name).status(UserStatus.TRIAL).tags(Collections.<String>emptyList())
                .createdAt("2026-04-01T10:00:00Z");
    }

    private static long userCount() {
        return database.getCollection("users").countDocuments();
    }

    private static Document rawUser(String name) {
        return new Document("user_name", name).append("status", "ACTIVE").append("tags", Collections.emptyList())
                .append("createdAt", new Date(0));
    }

    private static void failsNaming(String field, Executable read) {
        Throwable error = assertThrows(Throwable.class, read);
        assertTrue(String.valueOf(error.getMessage()).contains(field), String.valueOf(error));
    }

    private static Document stored(String collection, Object id) {
        return database.getCollection(collection).find(new Document("_id", id)).first();
    }

    // Users

    @Test
    void sortsByIdDescendingAcrossPages() {
        List<Document> rows = new ArrayList<>();
        for (int i = 0; i < 20; i++) {
            rows.add(rawUser("same"));
        }
        database.getCollection("users").insertMany(rows);
        List<String> expected = database.getCollection("users").find().into(new ArrayList<>()).stream()
                .map(d -> d.getObjectId("_id").toHexString()).sorted(Collections.reverseOrder()).collect(Collectors.toList());
        List<String> seen = new ArrayList<>();
        for (int page = 0; page < 5; page++) {
            users.queries.findUsers(null, new GLFindUsersOptions().sort(GlUserSortField.ID, GlSortDirection.DESC)
                    .skip(page * 5).limit(5)).forEach(u -> seen.add(u.getId()));
        }
        assertEquals(expected, seen);
    }

    @Test
    void anEmptyBatchCreatesNothing() {
        assertEquals(Collections.emptyList(), users.mutations.createUsers(Collections.<UserInput>emptyList()));
        assertEquals(3, userCount());
    }

    @Test
    void impossibleCalendarDatesAreRefused() {
        for (String date : Arrays.asList("2026-02-30T10:00:00Z", "2026-04-31T10:00:00Z", "2026-13-01T10:00:00Z",
                "2026-04-01T24:00:00Z", "2026-04-01T10:60:00Z", "2026-04-01T10:00:00+0200")) {
            refused(() -> users.mutations.createUser(user("zed").createdAt(date).build()));
        }
        assertEquals(3, userCount());
    }

    @Test
    void aBadDateInAPatchIsRefusedBeforeTheDatabase() {
        Document before = stored("users", new ObjectId(ANN));
        refused(() -> users.mutations.banUsers(UserFilter.builder().name("ann").build(), UserPatch.builder().createdAt("yesterday").build()));
        refused(() -> users.mutations.banUsers(UserFilter.builder().name("ann").build(), UserPatch.builder().createdAt("2026-02-30T10:00:00Z").build()));
        assertEquals(before, stored("users", new ObjectId(ANN)));
    }

    @Test
    void aMalformedIdInAFilterIsRefused() {
        refused(() -> users.queries.findUsers(UserFilter.builder().id("bad").build()));
        refused(() -> users.queries.findUsers(UserFilter.builder().idFilter(GlidFilter.builder().in(Arrays.asList("bad")).build()).build()));
        refused(() -> users.mutations.deleteUsers(UserFilter.builder().idFilter(GlidFilter.builder().nin(Arrays.asList("bad")).build()).build()));
        assertEquals(3, userCount());
    }

    @Test
    void aDateStoredAsTextNamesTheField() {
        database.getCollection("users").insertOne(rawUser("texted").append("createdAt", "2026-01-01T00:00:00Z"));
        failsNaming("createdAt", () -> users.queries.findUser(UserFilter.builder().name("texted").build()));
    }

    @Test
    void aListStoredAsAValueNamesTheField() {
        database.getCollection("users").insertOne(rawUser("flat").append("tags", "vip"));
        failsNaming("tags", () -> users.queries.findUser(UserFilter.builder().name("flat").build()));
    }

    @Test
    void anEmbeddedDocumentStoredAsAValueNamesTheField() {
        database.getCollection("users").insertOne(rawUser("flat").append("address", "Paris"));
        failsNaming("address", () -> users.queries.findUser(UserFilter.builder().name("flat").build()));
    }

    @Test
    void anUpsertCountsOnlyTheEqualitiesOfItsFilter() {
        UserPatch patch = UserPatch.builder().tags(Collections.<String>emptyList()).createdAt("2026-04-01T10:00:00Z").build();
        users.mutations.saveUser(UserFilter.builder().and(Arrays.asList(UserFilter.builder().name("new").build(), UserFilter.builder().status(UserStatus.TRIAL).build())).build(), patch);
        assertEquals(UserStatus.TRIAL, users.queries.findUser(UserFilter.builder().name("new").build()).getStatus());
        containsText("status", assertThrows(IllegalArgumentException.class, () -> users.mutations.saveUser(
                UserFilter.builder().name("other").statusFilter(GlUserStatusFilter.builder().in(Arrays.asList(UserStatus.TRIAL)).build()).build(), patch)));
        assertEquals(0, database.getCollection("users").countDocuments(new Document("user_name", "other")));
    }

    // Complex: dates, references and decimals in filters and patches

    private static CustomerInput.Builder customer(String name) {
        return CustomerInput.builder().fullName(name).ratio(0.5).balance("1.00").since("2025-01-01T00:00:00Z")
                .refs(Collections.<String>emptyList()).amounts(Collections.<String>emptyList()).status(Status.CLOSED)
                .priorities(Collections.<Priority>emptyList()).nicknames(Collections.<String>emptyList())
                .profile(ProfileInput.builder().first(name).last("z").born("1990-05-06").build())
                .addresses(Collections.<AddressInput>emptyList());
    }

    @Test
    void badValuesInAFilterAreRefused() {
        complex.mutations.createCustomer(customer("ann").build());
        refused(() -> complex.queries.findCustomers(CustomerFilter.builder().since("yesterday").build()));
        refused(() -> complex.queries.findCustomers(CustomerFilter.builder().ownerRef("bad").build()));
        refused(() -> complex.queries.findCustomers(CustomerFilter.builder().balance("abc").build()));
        refused(() -> complex.queries.findCustomers(CustomerFilter.builder().sinceFilter(GlDateTimeFilter.builder().gt("2026-02-30T00:00:00Z").build()).build()));
    }

    @Test
    void badValuesInAPatchAreRefusedBeforeTheDatabase() {
        String id = complex.mutations.createCustomer(customer("ann").build());
        Document before = stored("customers", new ObjectId(id));
        CustomerFilter ann = CustomerFilter.builder().id(id).build();
        refused(() -> complex.mutations.updateCustomers(ann, CustomerPatch.builder().since("yesterday").build()));
        refused(() -> complex.mutations.updateCustomers(ann, CustomerPatch.builder().balance("abc").build()));
        refused(() -> complex.mutations.updateCustomers(ann, CustomerPatch.builder().balance("1.2.3").build()));
        refused(() -> complex.mutations.updateCustomers(ann, CustomerPatch.builder().ownerRef("bad").build()));
        refused(() -> complex.mutations.updateCustomers(ann, CustomerPatch.builder().profile(ProfilePatch.builder().born("1990-02-30").build()).build()));
        assertEquals(before, stored("customers", new ObjectId(id)));
    }

    @Test
    void badBirthdaysAreRefused() {
        for (String born : Arrays.asList("1990-02-30", "1990-13-01", "06/05/1990", "1990-05-06T00:00:00Z")) {
            refused(() -> complex.mutations.createCustomer(customer("zed")
                    .profile(ProfileInput.builder().first("z").last("z").born(born).build()).build()));
        }
        assertEquals(0, database.getCollection("customers").countDocuments());
    }

    @Test
    void aLongBeyondTheDoublePrecisionReadsExactly() {
        database.getCollection("counters").insertOne(new Document("_id", 1).append("hits", 9007199254740993L));
        assertEquals(Long.valueOf(9007199254740993L), complex.queries.findCounter(CounterFilter.builder().id(1).build()).getHits());
    }

    @Test
    void aLongIsStoredAsA64BitInteger() {
        complex.mutations.createCounter(CounterInput.builder().id(2).hits(9000000000L).build());
        assertEquals(1, database.getCollection("counters").countDocuments(
                new Document("_id", 2).append("hits", new Document("$type", "long"))));
    }

    @Test
    void aSmallLongIsStoredAsA64BitInteger() {
        complex.mutations.createCounter(CounterInput.builder().id(3).hits(5L).build());
        complex.mutations.saveCounter(CounterFilter.builder().id(4).build(), CounterPatch.builder().hits(7L).build());
        assertEquals(1, database.getCollection("counters").countDocuments(
                new Document("_id", 3).append("hits", new Document("$type", "long"))));
        assertEquals(1, database.getCollection("counters").countDocuments(
                new Document("_id", 4).append("hits", new Document("$type", "long"))));
    }

    @Test
    void aScalarWithAnIntJsonTypeIsStoredAsA64BitInteger() {
        complex.mutations.createTally(TallyInput.builder().id(1).n(5L).build());
        assertEquals(1, database.getCollection("tallies").countDocuments(
                new Document("_id", 1).append("n", new Document("$type", "long"))));
    }

    @Test
    void aLongWrittenInANativeCommandIsStoredAsA64BitInteger() {
        complex.mutations.createCounter(CounterInput.builder().id(3).hits(1L).build());
        complex.mutations.setCounterHits(3);
        assertEquals(1, database.getCollection("counters").countDocuments(
                new Document("_id", 3).append("hits", new Document("$type", "long").append("$eq", 5))));
    }

    @Test
    void aLongLiteralInANativeCommandIsStoredAsA64BitInteger() {
        complex.mutations.createCounter(CounterInput.builder().id(3).hits(1L).build());
        complex.mutations.createCounter(CounterInput.builder().id(4).hits(1L).build());
        database.getCollection("counters").insertOne(new Document("_id", 5));
        complex.mutations.setCounterHitsLiteral(3);
        complex.mutations.setCounterHitsTo(4, 6L);
        complex.mutations.incCounterHitsLiteral(5);
        complex.mutations.upsertCounterHitsLiteral(6);
        int[][] expected = {{3, 5}, {4, 6}, {5, 2}, {6, 7}};
        for (int[] pair : expected) {
            assertEquals(1, database.getCollection("counters").countDocuments(
                    new Document("_id", pair[0]).append("hits", new Document("$type", "long").append("$eq", pair[1]))), "counter " + pair[0]);
        }
    }

    @Test
    void aWholeNumberFloatIsStoredAsADouble() {
        complex.mutations.createCustomer(customer("ann").ratio(2.0).build());
        assertEquals(1, database.getCollection("customers").countDocuments(new Document("ratio", new Document("$type", "double"))));
    }

    @Test
    void anIntIsStoredAsA32BitInteger() {
        complex.mutations.createCounter(CounterInput.builder().id(7).hits(1L).build());
        assertEquals(1, database.getCollection("counters").countDocuments(new Document("_id", new Document("$type", "int"))));
    }

    @Test
    void anIntBeyond32BitsIsRefused() {
        for (long value : new long[] {3000000000L, -2147483649L}) {
            dev.graphlink.data.complex.client.GLDbException error = org.junit.jupiter.api.Assertions.assertThrows(
                    dev.graphlink.data.complex.client.GLDbException.class, () -> dev.graphlink.data.complex.client.GLStore.whole(value));
            assertEquals(dev.graphlink.data.complex.client.GLDbErrorKind.INVALID_ARGUMENT, error.getKind());
        }
    }

    @Test
    void aLongWrittenFromAnIntArgumentIsStoredAsA64BitInteger() {
        complex.mutations.createCounter(CounterInput.builder().id(3).hits(1L).build());
        complex.mutations.addCounterHits(3, 4);
        assertEquals(1, database.getCollection("counters").countDocuments(
                new Document("_id", 3).append("hits", new Document("$type", "long").append("$eq", 5))));
    }

    @Test
    void anUpsertedLongFromTheFilterIsStoredAsA64BitInteger() {
        complex.mutations.upsertCounterByHits(8);
        assertEquals(1, database.getCollection("counters").countDocuments(
                new Document("_id", 8).append("hits", new Document("$type", "long").append("$eq", 5))));
    }

    @Test
    void anIntBeyond32BitsInTheStoreIsDecode() {
        database.getCollection("Product").insertOne(new Document("_id", "p").append("title", "t")
                .append("price", Decimal128.parse("1.00")).append("stock", 3000000000L));
        dev.graphlink.data.complex.client.GLDbException error = assertThrows(dev.graphlink.data.complex.client.GLDbException.class,
                () -> complex.queries.findProduct(ProductFilter.builder().sku("p").build()));
        assertEquals(dev.graphlink.data.complex.client.GLDbErrorKind.DECODE, error.getKind());
        assertTrue(String.valueOf(error.getMessage()).contains("stock"), String.valueOf(error));
    }

    @Test
    void aDecimalStoredAsADoubleReadsAsItsText() {
        database.getCollection("Product").insertOne(new Document("_id", "p").append("title", "t")
                .append("price", 1.5).append("stock", 1));
        assertEquals(0, new java.math.BigDecimal("1.5").compareTo(
                new java.math.BigDecimal(complex.queries.findProduct(ProductFilter.builder().sku("p").build()).getPrice())));
    }

    // Native writes

    @Test
    void aStringArgumentOfAPipelineUpdateIsALiteral() {
        ObjectId job = new ObjectId();
        database.getCollection("jobs").insertOne(new Document("_id", job).append("status", "PENDING").append("rank", 1));
        for (String worker : Arrays.asList("$status", "$$ROOT", "$$NOW")) {
            nativew.mutations.assignWorker(job.toHexString(), worker);
            Object stored = stored("jobs", job).get("worker");
            if (!worker.equals(stored)) {
                fail("\"" + worker + "\" was evaluated by the pipeline and stored " + stored);
            }
        }
    }

    // Native queries

    private static void orders() {
        database.getCollection("orders").insertMany(Arrays.asList(
                new Document("_id", new ObjectId()).append("customerId", "c1").append("status", "PAID").append("amount", 7.5),
                new Document("_id", new ObjectId()).append("customerId", "c2").append("status", "NEW").append("amount", 15.0)));
    }

    private static void check(List<String> evaluated, String stage, java.util.function.Supplier<Object> read, Object expected) {
        Object got;
        try {
            got = read.get();
        } catch (RuntimeException error) {
            got = "error " + error.getMessage();
        }
        if (!String.valueOf(expected).equals(String.valueOf(got))) {
            evaluated.add(stage + " " + got);
        }
    }

    @Test
    void aStringArgumentOfAnyAggregationStageIsALiteral() {
        orders();
        List<String> evaluated = new ArrayList<>();
        for (String s : Arrays.asList("$status", "$$ROOT")) {
            check(evaluated, "$facet " + s, () -> nativeq.queries.echoFacet(s).stream()
                    .flatMap(r -> r.getA().stream()).map(e -> e.getX()).collect(Collectors.toList()), Arrays.asList(s, s));
            check(evaluated, "$lookup let " + s, () -> nativeq.queries.echoLookup(s).stream()
                    .flatMap(r -> r.getO().stream()).map(e -> e.getX()).collect(Collectors.toList()), Arrays.asList(s, s, s, s));
            check(evaluated, "$setWindowFields " + s, () -> nativeq.queries.echoWindow(s).stream()
                    .map(e -> e.getX()).collect(Collectors.toList()), Arrays.asList(s, s));
            check(evaluated, "$unionWith " + s, () -> nativeq.queries.echoUnion(s).stream()
                    .map(e -> e.getX()).collect(Collectors.toList()), Arrays.asList(s, s));
            check(evaluated, "$sortByCount " + s, () -> nativeq.queries.countBy(s).stream()
                    .map(c -> c.getKey() + "=" + c.getCount()).collect(Collectors.toList()), Collections.singletonList(s + "=2"));
        }
        assertEquals(Collections.emptyList(), evaluated, "arguments read as field paths");
    }

    @Test
    void aListArgumentIsTheBoundariesOfABucketStage() {
        orders();
        assertEquals(Arrays.asList("0.0=1", "10.0=1"), nativeq.queries.amountBuckets(Arrays.asList(0.0, 10.0, 20.0)).stream()
                .map(b -> b.getLow() + "=" + b.getCount()).collect(Collectors.toList()));
    }

    // Numbers

    @Test
    void anIntWithAFractionIsRefusedBeforeTheDatabase() throws Exception {
        // An Integer cannot hold 1.5: the compiler refuses it, and so does reflection.
        java.lang.reflect.Method score = CustomerInput.Builder.class.getMethod("score", Integer.class);
        assertThrows(IllegalArgumentException.class, () -> score.invoke(customer("ann"), 1.5));
        java.lang.reflect.Method patch = CustomerPatch.class.getMethod("score", Integer.class);
        assertThrows(IllegalArgumentException.class, () -> patch.invoke(CustomerPatch.builder().build(), 2.5));
        assertEquals(0, database.getCollection("customers").countDocuments());
    }

    @Test
    void nanAndInfinitiesAreRefusedBeforeTheDatabase() {
        List<Double> bad = Arrays.asList(Double.NaN, Double.POSITIVE_INFINITY, Double.NEGATIVE_INFINITY);
        for (Double ratio : bad) {
            refused(() -> complex.mutations.createCustomer(customer("ann").ratio(ratio).build()));
        }
        assertEquals(0, database.getCollection("customers").countDocuments());
        String id = complex.mutations.createCustomer(customer("ann").build());
        Document before = stored("customers", new ObjectId(id));
        for (Double ratio : bad) {
            refused(() -> complex.mutations.updateCustomers(CustomerFilter.builder().id(id).build(), CustomerPatch.builder().ratio(ratio).build()));
        }
        assertEquals(before, stored("customers", new ObjectId(id)));
    }

    private static void containsText(String text, Throwable error) {
        assertTrue(String.valueOf(error.getMessage()).contains(text), String.valueOf(error));
    }
}
