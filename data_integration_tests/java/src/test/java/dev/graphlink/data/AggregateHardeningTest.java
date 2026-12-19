package dev.graphlink.data;

import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoDatabase;
import dev.graphlink.data.aggregate.adapters.GLMongoAdapter;
import dev.graphlink.data.aggregate.client.GraphLinkDataClient;
import dev.graphlink.data.aggregate.client.GraphLinkDataQueries;
import dev.graphlink.data.aggregate.enums.GlByCustomerSortField;
import dev.graphlink.data.aggregate.enums.GlSortDirection;
import dev.graphlink.data.aggregate.inputs.ByCustomerFilter;
import dev.graphlink.data.aggregate.inputs.GLByCustomerOptions;
import dev.graphlink.data.aggregate.inputs.GLPartHourOptions;
import dev.graphlink.data.aggregate.inputs.GLTruncMonthOptions;
import dev.graphlink.data.aggregate.inputs.GlFloatFilter;
import dev.graphlink.data.aggregate.inputs.GlLongFilter;
import dev.graphlink.data.aggregate.types.ByCustomer;
import dev.graphlink.data.aggregate.types.PartHour;
import dev.graphlink.data.aggregate.types.Totals;
import dev.graphlink.data.aggregate.types.TruncMonth;
import org.bson.Document;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.time.Instant;
import java.util.Arrays;
import java.util.Date;
import java.util.List;
import java.util.Set;
import java.util.TreeSet;
import java.util.stream.Collectors;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** Edge cases of declared aggregations that the feature tests do not reach. */
class AggregateHardeningTest {
    private static MongoClient mongo;
    private static MongoDatabase database;
    private static GraphLinkDataQueries queries;

    @BeforeAll
    static void connect() {
        mongo = MongoClients.create(System.getenv().getOrDefault("MONGO_URI", "mongodb://127.0.0.1:27917"));
        database = mongo.getDatabase("graphlink_aggregate_hardening");
        queries = new GraphLinkDataClient(new GLMongoAdapter(database)).queries;
    }

    @BeforeEach
    void empty() {
        database.drop();
    }

    @AfterAll
    static void close() {
        mongo.close();
    }

    private static Document sale(String customer, Object amount, Object units, String placedAt) {
        Instant at = Instant.parse(placedAt);
        return new Document("customerId", customer).append("channel", "WEB").append("amount", amount).append("units", units)
                .append("placedAt", Date.from(at)).append("day", placedAt.substring(0, 10))
                .append("stamp", at.toEpochMilli()).append("seconds", at.getEpochSecond())
                .append("shipping", new Document("city", "Paris"));
    }

    private static void insert(Document... sales) {
        database.getCollection("sales").insertMany(Arrays.asList(sales));
    }

    private static void threeCustomers() {
        insert(sale("c1", 10.0, 1, "2026-01-10T10:00:00Z"), sale("c1", 20.0, 1, "2026-01-11T10:00:00Z"),
                sale("c2", 5.0, 1, "2026-01-12T10:00:00Z"), sale("c3", 100.0, 1, "2026-01-13T10:00:00Z"));
    }

    private static List<String> customers(List<ByCustomer> rows) {
        return rows.stream().map(ByCustomer::getCustomerId).collect(Collectors.toList());
    }

    @Test
    void aLimitOfZeroReturnsNoRow() {
        threeCustomers();
        assertEquals(0, queries.byCustomer(null, null, new GLByCustomerOptions().limit(0)).size());
    }

    @Test
    void aNegativeLimitOrSkipIsRefusedBeforeTheDatabase() {
        threeCustomers();
        assertThrows(IllegalArgumentException.class,
                () -> queries.byCustomer(null, null, new GLByCustomerOptions().limit(-1)));
        assertThrows(IllegalArgumentException.class,
                () -> queries.byCustomer(null, null, new GLByCustomerOptions().skip(-1)));
    }

    @Test
    void pagesWithoutASortCoverEveryGroupOnce() {
        for (int i = 0; i < 50; i++) {
            insert(sale("c" + i, 1.0, 1, "2026-01-10T10:00:00Z"));
        }
        Set<String> seen = new TreeSet<>();
        for (int page = 0; page < 10; page++) {
            seen.addAll(customers(queries.byCustomer(null, null, new GLByCustomerOptions().skip(page * 5).limit(5))));
        }
        assertEquals(50, seen.size());
    }

    @Test
    void pagesSortedOnEqualValuesCoverEveryGroupOnce() {
        for (int i = 0; i < 50; i++) {
            insert(sale("c" + i, 1.0, 1, "2026-01-10T10:00:00Z"));
        }
        Set<String> seen = new TreeSet<>();
        for (int page = 0; page < 10; page++) {
            seen.addAll(customers(queries.byCustomer(null, null, new GLByCustomerOptions()
                    .sort(GlByCustomerSortField.ORDERS, GlSortDirection.DESC).skip(page * 5).limit(5))));
        }
        assertEquals(50, seen.size());
    }

    @Test
    void combinesHavingConditions() {
        threeCustomers();
        ByCustomerFilter twoOrders = ByCustomerFilter.builder().orders(2L).build();
        ByCustomerFilter big = ByCustomerFilter.builder().totalFilter(GlFloatFilter.builder().gt(50.0).build()).build();
        GLByCustomerOptions byName = new GLByCustomerOptions().sort(GlByCustomerSortField.CUSTOMER_ID, GlSortDirection.ASC);
        assertEquals(Arrays.asList("c1", "c3"), customers(queries.byCustomer(null, ByCustomerFilter.builder().or(Arrays.asList(twoOrders, big)).build(), byName)));
        assertEquals(Arrays.asList("c2", "c3"), customers(queries.byCustomer(null, ByCustomerFilter.builder().not(twoOrders).build(), byName)));
        assertEquals(Arrays.asList("c1", "c2", "c3"), customers(queries.byCustomer(null, ByCustomerFilter.builder().build(), byName)));
        assertEquals(Arrays.asList("c1", "c2", "c3"),
                customers(queries.byCustomer(null, ByCustomerFilter.builder().ordersFilter(GlLongFilter.builder().build()).build(), byName)));
    }

    @Test
    void readsAmountsStoredAsIntegers() {
        insert(sale("c1", 10, 1, "2026-01-10T10:00:00Z"), sale("c1", 20L, 1, "2026-01-11T10:00:00Z"));
        ByCustomer c1 = queries.byCustomer(null, null).get(0);
        assertEquals(30.0, c1.getTotal());
        assertEquals(10.0, c1.getSmallest());
        assertEquals(20.0, c1.getLargest());
        assertEquals(15.0, c1.getAverage());
    }

    @Test
    void sumsAnIntegerFieldStoredWithMixedNumberTypes() {
        insert(sale("c1", 1.0, 1, "2026-01-10T10:00:00Z"), sale("c1", 1.0, 2.0, "2026-01-11T10:00:00Z"),
                sale("c1", 1.0, 3L, "2026-01-12T10:00:00Z"));
        assertEquals(6L, queries.byCustomer(null, null).get(0).getUnits());
    }

    @Test
    void sumsBeyondTheIntRange() {
        insert(sale("c1", 1.0, Integer.MAX_VALUE, "2026-01-10T10:00:00Z"), sale("c1", 1.0, Integer.MAX_VALUE, "2026-01-11T10:00:00Z"));
        assertEquals(2L * Integer.MAX_VALUE, queries.byCustomer(null, null).get(0).getUnits());
    }

    @Test
    void totalsOverMissingAmountsAreZeroAndNull() {
        insert(new Document("customerId", "c1").append("channel", "WEB").append("units", 1)
                .append("placedAt", new Date(0)).append("shipping", new Document("city", "Paris")));
        Totals totals = queries.totals(null);
        assertEquals(1L, totals.getOrders());
        assertEquals(0.0, totals.getTotal());
        assertEquals(null, totals.getAverage());
        assertEquals(null, totals.getLargest());
    }

    @Test
    void acceptsAFixedOffsetAsTheTimeZone() {
        insert(sale("c1", 1.0, 1, "2026-01-31T23:30:00Z"));
        List<TruncMonth> rows = queries.truncMonth(null, new GLTruncMonthOptions().timezone("+05:30"));
        assertEquals("2026-01-31T18:30:00Z", rows.get(0).getStart());
        List<PartHour> hours = queries.partHour(null, new GLPartHourOptions().timezone("+05:30"));
        assertEquals(5, hours.get(0).getValue());
    }

    @Test
    void keepsTheStartOfAMonthAcrossADaylightSavingChange() {
        insert(sale("c1", 1.0, 1, "2026-03-31T10:00:00Z"), sale("c1", 1.0, 1, "2026-11-02T10:00:00Z"));
        List<String> starts = queries.truncMonth(null, new GLTruncMonthOptions().timezone("America/New_York")).stream()
                .map(TruncMonth::getStart).sorted().collect(Collectors.toList());
        assertEquals(Arrays.asList("2026-03-01T05:00:00Z", "2026-11-01T04:00:00Z"), starts);
    }

    @Test
    void anEmptyTimeZoneIsRefusedBeforeTheDatabase() {
        insert(sale("c1", 1.0, 1, "2026-01-31T23:30:00Z"));
        assertThrows(IllegalArgumentException.class, () -> queries.truncMonth(null, new GLTruncMonthOptions().timezone("")));
    }
}
