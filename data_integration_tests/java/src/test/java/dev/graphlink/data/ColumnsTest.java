package dev.graphlink.data;

import java.util.Arrays;
import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoDatabase;
import dev.graphlink.data.complex.adapters.GLMongoAdapter;
import dev.graphlink.data.complex.client.GraphLinkDataClient;
import dev.graphlink.data.complex.enums.GlBookingSortField;
import dev.graphlink.data.complex.enums.GlPopFrom;
import dev.graphlink.data.complex.enums.GlSortDirection;
import dev.graphlink.data.complex.inputs.*;
import dev.graphlink.data.complex.types.Booking;
import org.bson.Document;
import org.bson.types.ObjectId;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.util.List;
import java.util.stream.Collectors;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** Fields stored as columns (`@glField(storage: COLUMNS)`) against a real MongoDB. */
class ColumnsTest {
    private static MongoClient mongo;
    private static MongoDatabase database;
    private static GraphLinkDataClient client;

    @BeforeAll
    static void connect() {
        mongo = MongoClients.create(System.getenv().getOrDefault("MONGO_URI", "mongodb://127.0.0.1:27917"));
        database = mongo.getDatabase("graphlink_columns");
        client = new GraphLinkDataClient(new GLMongoAdapter(database));
    }

    @AfterAll
    static void close() {
        mongo.close();
    }

    @BeforeEach
    void clean() {
        database.drop();
    }

    private static BookingInput booking(String label, String code, Integer floor, Integer bed, NurseInput nurse) {
        return BookingInput.builder().label(label)
                .ward(WardInput.builder().code(code).floor(floor).bed(bed == null ? null : BedInput.builder().number(bed).build()).build())
                .nurse(nurse).build();
    }

    private Document stored(String id) {
        return database.getCollection("bookings").find(new Document("_id", new ObjectId(id))).first();
    }

    @Test
    void insertWritesTheColumnsOfTheParent() {
        String id = client.mutations.createBooking(booking("a", "W1", 2, 7, NurseInput.builder().name("Ann").shift("night").build()));
        Document document = stored(id);
        assertEquals("W1", document.get("ward_c"));
        assertEquals(2, document.get("ward_floor"));
        assertEquals(7, document.get("ward_bed_number"));
        assertEquals("Ann", document.get("rn_name"));
        assertEquals("night", document.get("rn_shift"));
        assertFalse(document.containsKey("ward"));
        assertFalse(document.containsKey("nurse"));
    }

    @Test
    void anAbsentOptionalObjectWritesNothing() {
        String id = client.mutations.createBooking(booking("a", "W1", null, null, null));
        Document document = stored(id);
        assertTrue(document.keySet().stream().noneMatch(key -> key.startsWith("rn_")));
        assertFalse(document.containsKey("ward_bed_number"));
        Booking read = client.queries.findBookings(BookingFilter.builder().id(id).build()).get(0);
        assertNull(read.getNurse());
        assertNull(read.getWard().getBed());
        assertEquals("W1", read.getWard().getCode());
    }

    @Test
    void readsTheColumnsBack() {
        String id = client.mutations.createBooking(booking("a", "W1", 2, 7, NurseInput.builder().name("Ann").build()));
        Booking read = client.queries.findBookings(BookingFilter.builder().id(id).build()).get(0);
        assertEquals(Integer.valueOf(2), read.getWard().getFloor());
        assertEquals(7, read.getWard().getBed().getNumber());
        assertEquals("Ann", read.getNurse().getName());
        assertNull(read.getNurse().getShift());
    }

    @Test
    void filtersOnTheColumns() {
        client.mutations.createBooking(booking("a", "W1", 2, 7, NurseInput.builder().name("Ann").build()));
        client.mutations.createBooking(booking("b", "W2", 3, 8, null));
        assertEquals(1, client.queries.findBookings(BookingFilter.builder().ward(WardFilter.builder().code("W2").build()).build()).size());
        assertEquals("a", client.queries.findBookings(BookingFilter.builder().nurse(NurseFilter.builder().name("Ann").build()).build()).get(0).getLabel());
        assertEquals("b", client.queries.findBookings(BookingFilter.builder().ward(WardFilter.builder().bed(BedFilter.builder().number(8).build()).build()).build()).get(0).getLabel());
    }

    @Test
    void patchesTheColumns() {
        String id = client.mutations.createBooking(booking("a", "W1", 2, 7, null));
        client.mutations.updateBookings(BookingFilter.builder().id(id).build(),
                BookingPatch.builder().ward(WardPatch.builder().floor(5).bed(new BedPatch(9)).build()).nurse(NursePatch.builder().name("Joy").shift("day").build()).build());
        Document document = stored(id);
        assertEquals(5, document.get("ward_floor"));
        assertEquals(9, document.get("ward_bed_number"));
        assertEquals("day", document.get("rn_shift"));
        assertEquals("W1", document.get("ward_c"));
    }

    @Test
    void replacesTheColumns() {
        String id = client.mutations.createBooking(booking("a", "W1", 2, 7,
                NurseInput.builder().name("Ann").shift("night").build()));
        client.mutations.replaceBookings(BookingFilter.builder().id(id).build(), BookingReplace.builder()
                .ward(WardInput.builder().code("W9").build())
                .nurse(NurseInput.builder().name("Joy").build()).build());
        Document document = stored(id);
        assertEquals("W9", document.get("ward_c"));
        assertFalse(document.containsKey("ward_floor"));
        assertFalse(document.containsKey("ward_bed_number"));
        assertEquals("Joy", document.get("rn_name"));
        assertFalse(document.containsKey("rn_shift"));
        Booking found = client.queries.findBookings(BookingFilter.builder().id(id).build()).get(0);
        assertNull(found.getWard().getBed());
        assertEquals("Joy", found.getNurse().getName());
    }

    @Test
    void unsetsTheColumns() {
        String id = client.mutations.createBooking(booking("a", "W1", 2, 7,
                NurseInput.builder().name("Ann").shift("night").build()));
        client.mutations.updateBookings(BookingFilter.builder().id(id).build(), BookingPatch.builder().nurseUpdate(GlNurseUpdate.builder().unset(true).build()).build());
        Document document = stored(id);
        assertFalse(document.containsKey("rn_name"));
        assertFalse(document.containsKey("rn_shift"));
        assertEquals("W1", document.get("ward_c"));
        assertNull(client.queries.findBookings(BookingFilter.builder().id(id).build()).get(0).getNurse());
    }

    @Test
    void setsEmptiesAndUnsetsAListOfEmbeddedDocuments() {
        String id = client.mutations.createBooking(booking("a", "W1", 2, 7, null));
        client.mutations.replaceBookings(BookingFilter.builder().id(id).build(), BookingReplace.builder().stays(java.util.Arrays.asList(
                StayInput.builder().room("1").nights(2).build(), StayInput.builder().room("2").build())).build());
        assertEquals(2, client.queries.findBookings(BookingFilter.builder().id(id).build()).get(0).getStays().size());

        client.mutations.replaceBookings(BookingFilter.builder().id(id).build(),
                BookingReplace.builder().stays(java.util.Collections.<StayInput>emptyList()).build());
        assertEquals(0, client.queries.findBookings(BookingFilter.builder().id(id).build()).get(0).getStays().size());
        assertTrue(stored(id).containsKey("stays"));

        client.mutations.updateBookings(BookingFilter.builder().id(id).build(), BookingPatch.builder().staysUpdate(GlStayInputListUpdate.builder().unset(true).build()).build());
        assertFalse(stored(id).containsKey("stays"));
        assertNull(client.queries.findBookings(BookingFilter.builder().id(id).build()).get(0).getStays());
    }

    @Test
    void changesAListOfEmbeddedDocumentsElementByElement() {
        String id = client.mutations.createBooking(booking("a", "W1", 2, 7, null));
        BookingFilter only = BookingFilter.builder().id(id).build();
        StayInput one = StayInput.builder().room("1").nights(2).build();
        StayInput two = StayInput.builder().room("2").build();
        StayInput three = StayInput.builder().room("3").nights(1).build();
        client.mutations.updateBookings(only, BookingPatch.builder().staysUpdate(GlStayInputListUpdate.builder().push(one).build()).build());
        client.mutations.updateBookings(only, BookingPatch.builder().staysUpdate(GlStayInputListUpdate.builder().pushAll(java.util.Arrays.asList(two, three)).build()).build());
        assertEquals(java.util.Arrays.asList("1", "2", "3"), rooms(id));

        client.mutations.updateBookings(only, BookingPatch.builder().staysUpdate(GlStayInputListUpdate.builder().pop(GlPopFrom.FIRST).build()).build());
        assertEquals(java.util.Arrays.asList("2", "3"), rooms(id));

        client.mutations.updateBookings(only, BookingPatch.builder().staysUpdate(GlStayInputListUpdate.builder().pull(StayFilter.builder().nights(1).build()).build()).build());
        assertEquals(java.util.Arrays.asList("2"), rooms(id));

        client.mutations.updateBookings(only, BookingPatch.builder().staysUpdate(GlStayInputListUpdate.builder().pullAll(java.util.Arrays.asList(two)).build()).build());
        assertEquals(0, rooms(id).size());
    }

    private List<String> rooms(String id) {
        return client.queries.findBookings(BookingFilter.builder().id(id).build()).get(0).getStays().stream()
                .map(dev.graphlink.data.complex.types.Stay::getRoom).collect(Collectors.toList());
    }

    @Test
    void sortsOnTheColumns() {
        client.mutations.createBooking(booking("a", "W2", 1, null, null));
        client.mutations.createBooking(booking("b", "W1", 1, null, null));
        List<String> labels = client.queries.findBookings(null,
                new GLFindBookingsOptions().sort(GlBookingSortField.WARD_CODE, GlSortDirection.ASC))
                .stream().map(Booking::getLabel).collect(Collectors.toList());
        assertEquals(java.util.Arrays.asList("b", "a"), labels);
    }
}
