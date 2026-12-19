package dev.graphlink.data;

import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoDatabase;
import dev.graphlink.data.aggregate.adapters.GLMongoAdapter;
import dev.graphlink.data.aggregate.client.GraphLinkDataQueries;
import dev.graphlink.data.aggregate.enums.Channel;
import dev.graphlink.data.aggregate.enums.GlByCustomerSortField;
import dev.graphlink.data.aggregate.enums.GlSortDirection;
import dev.graphlink.data.aggregate.inputs.ByCustomerFilter;
import dev.graphlink.data.aggregate.inputs.GLByCustomerOptions;
import dev.graphlink.data.aggregate.inputs.GLPartMonthOptions;
import dev.graphlink.data.aggregate.inputs.GLTruncMonthOptions;
import dev.graphlink.data.aggregate.inputs.GlFloatFilter;
import dev.graphlink.data.aggregate.inputs.SaleFilter;
import dev.graphlink.data.aggregate.inputs.SaleTimesPatch;
import dev.graphlink.data.aggregate.types.*;
import org.bson.Document;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.time.Instant;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Date;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.function.Function;
import java.util.stream.Collectors;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** Aggregations (`@glGroupBy` / `@glAggregate`) against a real MongoDB. */
class AggregateTest {
    private static MongoClient mongo;
    private static MongoDatabase database;
    private static GraphLinkDataQueries queries;

    @BeforeAll
    static void connect() {
        mongo = MongoClients.create(System.getenv().getOrDefault("MONGO_URI", "mongodb://127.0.0.1:27917"));
        database = mongo.getDatabase("graphlink_java_aggregate");
        queries = new dev.graphlink.data.aggregate.client.GraphLinkDataClient(new GLMongoAdapter(database)).queries;
    }

    @AfterAll
    static void close() {
        mongo.close();
    }

    @BeforeEach
    void empty() {
        database.drop();
    }

    private static final Object MISSING = new Object();

    private static Document sale(Object customer, String channel, double amount, int units, String placedAt, Object note,
                                 String city, Object billing) {
        Instant at = Instant.parse(placedAt);
        Document document = new Document("channel", channel).append("amount", amount).append("units", units)
                .append("placedAt", Date.from(at)).append("day", placedAt.substring(0, 10))
                .append("stamp", at.toEpochMilli()).append("seconds", at.getEpochSecond())
                .append("shipping", new Document("city", city));
        if (customer != MISSING) document.append("customerId", customer);
        if (note != MISSING) document.append("note", note);
        if (billing != MISSING) document.append("billing", billing);
        return document;
    }

    private void seed() {
        database.getCollection("sales").insertMany(Arrays.asList(
                sale("c1", "WEB", 10, 1, "2026-01-31T23:30:00Z", "a", "Paris", new Document("city", "Lyon").append("zip", "69000")),
                sale("c1", "SHOP", 20, 2, "2026-02-10T12:00:00Z", "a", "Paris", null),
                sale("c1", "WEB", 30, 3, "2026-03-31T22:30:00Z", null, "Lyon", MISSING),
                sale("c2", "WEB", 5, 1, "2026-03-15T08:15:00Z", MISSING, "Paris", new Document("city", "Nice")),
                sale(MISSING, "SHOP", 100, 5, "2027-01-01T00:30:00Z", "b", "Lyon", MISSING),
                sale(null, "WEB", 1, 1, "2026-06-15T12:00:00Z", "b", "Paris", MISSING)));
    }

    private static <T> Map<String, Long> counted(List<T> rows, Function<T, Object> key, Function<T, Long> count) {
        Map<String, Long> out = new HashMap<>();
        for (T row : rows) out.put(String.valueOf(key.apply(row)), count.apply(row));
        return out;
    }

    private static Map<String, Long> expected(Object... pairs) {
        Map<String, Long> out = new HashMap<>();
        for (int i = 0; i < pairs.length; i += 2) out.put(String.valueOf(pairs[i]), ((Number) pairs[i + 1]).longValue());
        return out;
    }

    @Test
    void computesEveryFunctionPerCustomerWithANullGroupForMissingAndNullKeys() {
        seed();
        Map<String, ByCustomer> rows = new HashMap<>();
        for (ByCustomer row : queries.byCustomer(null, null)) rows.put(String.valueOf(row.getCustomerId()), row);
        assertEquals(3, rows.size());
        ByCustomer c1 = rows.get("c1");
        assertEquals(3L, c1.getOrders());
        assertEquals(60.0, c1.getTotal());
        assertEquals(20.0, c1.getAverage());
        assertEquals(10.0, c1.getSmallest());
        assertEquals(30.0, c1.getLargest());
        assertEquals(6L, c1.getUnits());
        assertEquals(2L, c1.getChannels());
        assertEquals(8.1649658, c1.getSpreadPop(), 1e-6);
        assertEquals(10.0, c1.getSpreadSamp(), 1e-9);
        assertEquals("2026-03-31T22:30:00Z", c1.getLast());
        ByCustomer c2 = rows.get("c2");
        assertEquals(1L, c2.getOrders());
        assertEquals(0.0, c2.getSpreadPop());
        assertNull(c2.getSpreadSamp());
        ByCustomer none = rows.get("null");
        assertEquals(2L, none.getOrders());
        assertEquals(101.0, none.getTotal());
        assertEquals(50.5, none.getAverage());
    }

    @Test
    void filtersBeforeAndAfterTheGroupingSortsSkipsAndLimits() {
        seed();
        List<ByCustomer> web = queries.byCustomer(SaleFilter.builder().channel(Channel.WEB).build(), null);
        assertEquals(expected("c1", 2, "c2", 1, "null", 1), counted(web, ByCustomer::getCustomerId, ByCustomer::getOrders));
        assertEquals(2, queries.byCustomer(null, ByCustomerFilter.builder().totalFilter(GlFloatFilter.builder().gt(50.0).build()).build()).size());
        assertEquals(1, queries.byCustomer(null, ByCustomerFilter.builder().orders(3L).build()).size());

        GLByCustomerOptions desc = new GLByCustomerOptions().sort(GlByCustomerSortField.TOTAL, GlSortDirection.DESC);
        assertEquals(Arrays.asList(101.0, 60.0, 5.0),
                queries.byCustomer(null, null, desc).stream().map(ByCustomer::getTotal).collect(Collectors.toList()));
        GLByCustomerOptions page = new GLByCustomerOptions().sort(GlByCustomerSortField.TOTAL, GlSortDirection.DESC).skip(1).limit(1);
        List<ByCustomer> rows = queries.byCustomer(null, null, page);
        assertEquals(1, rows.size());
        assertEquals(60.0, rows.get(0).getTotal());
    }

    @Test
    void groupsByAPathIntoAnEmbeddedObjectAndBySeveralKeys() {
        seed();
        assertEquals(expected("Paris/69000", 1, "Paris/null", 3, "Lyon/null", 2),
                counted(queries.byCity(null), r -> r.getCity() + "/" + r.getBillingZip(), ByCity::getOrders));
        assertEquals(expected("WEB/c1", 2, "SHOP/c1", 1, "WEB/c2", 1, "SHOP/null", 1, "WEB/null", 1),
                counted(queries.byChannelAndCustomer(null), r -> r.getChannel() + "/" + r.getCustomerId(), ByChannelAndCustomer::getOrders));
    }

    @Test
    void countsAndCollectsWhatHasAValueWhetherMissingOrNull() {
        seed();
        NoteStats stats = queries.noteStats(null);
        assertEquals(4L, stats.getWithNote());
        assertEquals(2L, stats.getNotes());
        List<String> all = new ArrayList<>(stats.getAll());
        Collections.sort(all);
        assertEquals(Arrays.asList("a", "a", "b", "b"), all);
        List<String> distinct = new ArrayList<>(stats.getDistinct());
        Collections.sort(distinct);
        assertEquals(Arrays.asList("a", "b"), distinct);
    }

    @Test
    void keepsMissingAndNullValuesInOneGroup() {
        seed();
        assertEquals(expected("a", 2, "b", 2, "null", 2), counted(queries.byNote(null), ByNote::getNote, ByNote::getOrders));
    }

    @Test
    void totalsOfEveryDocumentAreOneRow() {
        seed();
        Totals totals = queries.totals(null);
        assertEquals(6L, totals.getOrders());
        assertEquals(166.0, totals.getTotal());
        assertEquals(166.0 / 6, totals.getAverage(), 1e-9);
        assertEquals(100.0, totals.getLargest());
        List<String> customers = new ArrayList<>(totals.getCustomers());
        Collections.sort(customers);
        assertEquals(Arrays.asList("c1", "c2"), customers);
    }

    @Test
    void aSingleRowIsZerosEmptyListsAndNulls() {
        Totals totals = queries.totals(null);
        assertEquals(0L, totals.getOrders());
        assertEquals(0.0, totals.getTotal());
        assertNull(totals.getAverage());
        assertNull(totals.getLargest());
        assertTrue(totals.getCustomers().isEmpty());
        NoteStats stats = queries.noteStats(null);
        assertEquals(0L, stats.getWithNote());
        assertTrue(stats.getAll().isEmpty());
    }

    @Test
    void groupedResultsAreEmptyLists() {
        assertTrue(queries.byCustomer(null, null).isEmpty());
        seed();
        assertTrue(queries.byCustomer(SaleFilter.builder().customerId("nobody").build(), null).isEmpty());
    }

    @Test
    void truncatesToEveryUnitInUtc() {
        seed();
        assertEquals(expected("2026-01-01T00:00:00Z", 5, "2027-01-01T00:00:00Z", 1),
                counted(queries.truncYear(null), TruncYear::getStart, TruncYear::getOrders));
        assertEquals(expected("2026-01-01T00:00:00Z", 4, "2026-04-01T00:00:00Z", 1, "2027-01-01T00:00:00Z", 1),
                counted(queries.truncQuarter(null), TruncQuarter::getStart, TruncQuarter::getOrders));
        assertEquals(expected("2026-01-01T00:00:00Z", 1, "2026-02-01T00:00:00Z", 1, "2026-03-01T00:00:00Z", 2,
                "2026-06-01T00:00:00Z", 1, "2027-01-01T00:00:00Z", 1),
                counted(queries.truncMonth(null), TruncMonth::getStart, TruncMonth::getOrders));
        assertEquals(expected("2026-01-26T00:00:00Z", 1, "2026-02-09T00:00:00Z", 1, "2026-03-30T00:00:00Z", 1,
                "2026-03-09T00:00:00Z", 1, "2026-06-15T00:00:00Z", 1, "2026-12-28T00:00:00Z", 1),
                counted(queries.truncWeek(null), TruncWeek::getStart, TruncWeek::getOrders));
        assertEquals(6, queries.truncDay(null).size());
        assertEquals(6, queries.truncHour(null).size());
        assertEquals(6, queries.truncMinute(null).size());
    }

    @Test
    void cutsThePartsOfADate() {
        seed();
        assertEquals(expected(2026, 5, 2027, 1), counted(queries.partYear(null), PartYear::getValue, PartYear::getOrders));
        assertEquals(expected(2026, 6), counted(queries.partIsoWeekYear(null), PartIsoWeekYear::getValue, PartIsoWeekYear::getOrders));
        assertEquals(expected(5, 1, 7, 1, 14, 1, 11, 1, 25, 1, 53, 1),
                counted(queries.partIsoWeek(null), PartIsoWeek::getValue, PartIsoWeek::getOrders));
        assertEquals(expected(1, 5, 2, 1), counted(queries.partQuarter(null), PartQuarter::getValue, PartQuarter::getOrders));
        assertEquals(expected(1, 2, 2, 1, 3, 2, 6, 1), counted(queries.partMonth(null), PartMonth::getValue, PartMonth::getOrders));
        assertEquals(expected(31, 2, 10, 1, 15, 2, 1, 1),
                counted(queries.partDayOfMonth(null), PartDayOfMonth::getValue, PartDayOfMonth::getOrders));
        for (PartDayOfWeek row : queries.partDayOfWeek(null)) assertTrue(row.getValue() >= 1 && row.getValue() <= 7);
        assertEquals(6, queries.partDayOfYear(null).size());
        assertEquals(expected(23, 1, 12, 2, 22, 1, 8, 1, 0, 1), counted(queries.partHour(null), PartHour::getValue, PartHour::getOrders));
    }

    @Test
    void cutsADateAndALongThatHoldsMillisecondsOrSecondsWrittenBackAsStored() {
        seed();
        assertEquals(expected("2026-01-01", 1, "2026-02-01", 1, "2026-03-01", 2, "2026-06-01", 1, "2027-01-01", 1),
                counted(queries.byDay(null), ByDay::getStart, ByDay::getOrders));
        for (ByStamp row : queries.byStamp(null)) assertEquals(0L, row.getStart() % 86400000L);
        Map<Integer, Boolean> months = new HashMap<>();
        for (BySeconds row : queries.bySeconds(null)) {
            assertEquals(0L, row.getStart() % 86400L);
            months.put(row.getMonth(), true);
        }
        assertEquals(4, months.size());
    }

    @Test
    void cutsInTheTimeZoneOfTheOptions() {
        seed();
        assertEquals(expected("2026-01-31T23:00:00Z", 2, "2026-02-28T23:00:00Z", 1, "2026-03-31T22:00:00Z", 1,
                "2026-05-31T22:00:00Z", 1, "2026-12-31T23:00:00Z", 1),
                counted(queries.truncMonth(null, new GLTruncMonthOptions().timezone("Europe/Paris")), TruncMonth::getStart, TruncMonth::getOrders));
        assertEquals(expected(2, 2, 3, 1, 4, 1, 6, 1, 1, 1),
                counted(queries.partMonth(null, new GLPartMonthOptions().timezone("Europe/Paris")), PartMonth::getValue, PartMonth::getOrders));
        assertThrows(RuntimeException.class, () -> queries.truncMonth(null, new GLTruncMonthOptions().timezone("Not/AZone")));
    }

    @Test
    void aNumberScalarIsStoredInItsDeclaredType() {
        database.getCollection("sales").insertOne(sale("c1", "WEB", 10, 1, "2026-01-31T23:30:00Z", MISSING, "Paris", MISSING));
        new dev.graphlink.data.aggregate.client.GraphLinkDataClient(new GLMongoAdapter(database)).mutations
                .retimeSales(SaleFilter.builder().customerId("c1").build(), SaleTimesPatch.builder().stamp(86400000L).seconds(86400L).build());
        assertEquals(1, database.getCollection("sales")
                .countDocuments(new Document("stamp", new Document("$type", "long")).append("seconds", new Document("$type", "long"))));
    }

    @Test
    void cutsADayFromAnEpochStoredAsInt32() {
        Document document = sale("c1", "WEB", 10, 1, "1970-01-02T10:00:00Z", MISSING, "Paris", MISSING)
                .append("stamp", 122400000).append("seconds", 122400);
        database.getCollection("sales").insertOne(document);
        assertEquals(1, database.getCollection("sales")
                .countDocuments(new Document("stamp", new Document("$type", "int")).append("seconds", new Document("$type", "int"))));
        assertEquals(Collections.singletonList(86400000L), queries.byStamp(null).stream().map(ByStamp::getStart).collect(Collectors.toList()));
        List<BySeconds> bySeconds = queries.bySeconds(null);
        assertEquals(1, bySeconds.size());
        assertEquals(86400L, bySeconds.get(0).getStart());
        assertEquals(1, bySeconds.get(0).getMonth());
    }
}
