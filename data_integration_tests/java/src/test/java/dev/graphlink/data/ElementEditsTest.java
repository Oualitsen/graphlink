package dev.graphlink.data;

import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoDatabase;
import dev.graphlink.data.complex.adapters.GLMongoAdapter;
import dev.graphlink.data.complex.client.GraphLinkDataClient;
import dev.graphlink.data.complex.enums.OrderState;
import dev.graphlink.data.complex.inputs.*;
import dev.graphlink.data.complex.types.GlUpdateResult;
import dev.graphlink.data.complex.types.Order;
import org.bson.Document;
import org.bson.types.ObjectId;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.util.Arrays;
import java.util.List;
import java.util.stream.Collectors;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** Changing the elements of a list of embedded objects in place, against a real MongoDB. */
class ElementEditsTest {
    private static MongoClient mongo;
    private static MongoDatabase database;
    private static GraphLinkDataClient client;

    private String orderId;

    @BeforeAll
    static void connect() {
        mongo = MongoClients.create(System.getenv().getOrDefault("MONGO_URI", "mongodb://127.0.0.1:27917"));
        database = mongo.getDatabase("graphlink_element_edits");
        client = new GraphLinkDataClient(new GLMongoAdapter(database));
    }

    @AfterAll
    static void close() {
        mongo.close();
    }

    @BeforeEach
    void seed() {
        database.drop();
        orderId = client.mutations.createOrder(OrderInput.builder().customerId("65f100000000000000000001")
                .createdAt("2026-01-01T10:00:00Z").state(OrderState.DRAFT)
                .lines(Arrays.asList(line("A1", 1, "10.00"), line("B2", 5, "20.00"), line("A1", 3, "30.00")))
                .build());
    }

    private static LineInput line(String sku, int qty, String price) {
        return LineInput.builder().sku(sku).qty(qty).price(price).build();
    }

    private OrderFilter theOrder() {
        return OrderFilter.builder().id(orderId).build();
    }

    private static OrderPatch.Builder editing(LineFilter filter, LinePatch patch) {
        return OrderPatch.builder().linesUpdate(GlLineInputListRequiredUpdate.builder().update(new GlLineEdit(filter, patch)).build());
    }

    private static OrderPatch edit(LineFilter filter, LinePatch patch) {
        return editing(filter, patch).build();
    }

    private GlUpdateResult update(OrderPatch patch) {
        return client.mutations.updateOrders(theOrder(), patch);
    }

    private List<Document> lines() {
        return database.getCollection("orders").find(new Document("_id", new ObjectId(orderId))).first()
                .getList("lines", Document.class);
    }

    private List<Object> field(String name) {
        return lines().stream().map(line -> line.get(name)).collect(Collectors.toList());
    }

    @Test
    void changesOneMatchingElement() {
        GlUpdateResult result = update(edit(LineFilter.builder().sku("B2").build(), LinePatch.builder().qty(9).build()));
        assertEquals(1, result.getModified());
        assertEquals(Arrays.<Object>asList(1, 9, 3), field("qty"));
    }

    @Test
    void changesEveryMatchingElement() {
        update(edit(LineFilter.builder().sku("A1").build(), LinePatch.builder().qty(9).build()));
        assertEquals(Arrays.<Object>asList(9, 5, 9), field("qty"));
    }

    @Test
    void changesNothingWhenNoElementMatches() {
        GlUpdateResult result = update(edit(LineFilter.builder().sku("ZZ").build(), LinePatch.builder().qty(9).build()));
        assertEquals(1, result.getMatched());
        assertEquals(0, result.getModified());
        assertEquals(Arrays.<Object>asList(1, 5, 3), field("qty"));
    }

    @Test
    void changesEveryElement() {
        update(OrderPatch.builder().linesUpdate(GlLineInputListRequiredUpdate.builder().updateAll(LinePatch.builder().qty(7).build()).build()).build());
        assertEquals(Arrays.<Object>asList(7, 7, 7), field("qty"));
    }

    @Test
    void changesTheParentAndItsElementsInOneWrite() {
        update(editing(LineFilter.builder().sku("B2").build(), LinePatch.builder().qty(2).build()).state(OrderState.PAID).build());
        assertEquals(Arrays.<Object>asList(1, 2, 3), field("qty"));
        assertEquals("PAID", database.getCollection("orders").find().first().getString("state"));
    }

    @Test
    void incrementsAnElement() {
        update(edit(LineFilter.builder().sku("B2").build(),
                LinePatch.builder().priceUpdate(GlBigDecimalRequiredUpdate.builder().inc("1.50").build()).build()));
        assertEquals(Arrays.asList("10.00", "21.50", "30.00"),
                field("price").stream().map(Object::toString).collect(Collectors.toList()));
    }

    @Test
    void theElementFilterTakesOperatorsAndLogic() {
        update(edit(LineFilter.builder().qtyFilter(GlIntFilter.builder().gt(2).build()).build(), LinePatch.builder().qty(0).build()));
        assertEquals(Arrays.<Object>asList(1, 0, 0), field("qty"));
        update(edit(LineFilter.builder().or(Arrays.asList(LineFilter.builder().sku("B2").build(), LineFilter.builder().qty(1).build())).build(), LinePatch.builder().qty(8).build()));
        assertEquals(Arrays.<Object>asList(8, 8, 0), field("qty"));
    }

    @Test
    void findAndModifyTakesAnElementEdit() {
        Order order = client.mutations.updateOrder(theOrder(), edit(LineFilter.builder().sku("B2").build(), LinePatch.builder().qty(6).build()));
        assertEquals(6, order.getLines().get(1).getQty());
    }

    @Test
    void editsNestAndUseStoredNames() {
        String id = client.mutations.createBooking(BookingInput.builder().label("a")
                .ward(WardInput.builder().code("W1").build()).build());
        client.mutations.updateBookings(BookingFilter.builder().id(id).build(), BookingPatch.builder().stays(Arrays.asList(StayInput.builder().room("r1").guests(Arrays.asList(guest("ann", 30), guest("bob", 40))).build(), StayInput.builder().room("r2").guests(Arrays.asList(guest("ann", 50))).build())).build());

        client.mutations.updateBookings(BookingFilter.builder().id(id).build(), BookingPatch.builder().staysUpdate(
                GlStayInputListUpdate.builder().update(new GlStayEdit(StayFilter.builder().room("r1").build(),
                        StayPatch.builder().guestsUpdate(GlGuestInputListUpdate.builder().update(
                                new GlGuestEdit(GuestFilter.builder().name("ann").build(), GuestPatch.builder().name("amy").age(31).build())).build()).build())).build()).build());

        List<Document> stays = database.getCollection("bookings").find().first().getList("stays", Document.class);
        assertEquals(new Document("n", "amy").append("age", 31), stays.get(0).getList("guests", Document.class).get(0));
        assertEquals(new Document("n", "bob").append("age", 40), stays.get(0).getList("guests", Document.class).get(1));
        assertEquals(new Document("n", "ann").append("age", 50), stays.get(1).getList("guests", Document.class).get(0));
    }

    private static GuestInput guest(String name, int age) {
        return GuestInput.builder().name(name).age(age).build();
    }

    private void refused(String message, OrderPatch patch) {
        IllegalArgumentException error = assertThrows(IllegalArgumentException.class, () -> update(patch));
        assertTrue(error.getMessage().contains(message), error.getMessage());
        assertEquals(Arrays.<Object>asList(1, 5, 3), field("qty"));
    }

    @Test
    void anEmptyElementFilterIsRefused() {
        refused("element filter of 'lines' is empty", edit(LineFilter.builder().build(), LinePatch.builder().qty(9).build()));
    }

    @Test
    void anEmptyElementPatchIsRefused() {
        refused("element patch of 'lines' changes nothing", edit(LineFilter.builder().sku("A1").build(), LinePatch.builder().build()));
    }

    @Test
    void oneOperatorPerList() {
        GlLineEdit changed = new GlLineEdit(LineFilter.builder().sku("A1").build(), LinePatch.builder().qty(9).build());
        refused("changes 'lines' twice", OrderPatch.builder()
                .linesUpdate(GlLineInputListRequiredUpdate.builder().push(line("C3", 1, "1.00")).update(changed).build()).build());
        refused("changes 'lines' twice",
                OrderPatch.builder().linesUpdate(GlLineInputListRequiredUpdate.builder().update(changed).build())
                        .lines(Arrays.asList(line("C3", 1, "1.00"))).build());
    }

    @Test
    void setOnInsertCannotChangeAnElement() {
        refused("setOnInsert cannot change an element", edit(LineFilter.builder().sku("A1").build(),
                LinePatch.builder().qtyUpdate(GlIntRequiredUpdate.builder().setOnInsert(1).build()).build()));
    }

    @Test
    void anElementEditOnAnOptionalListSkipsADocumentWithoutIt() {
        com.mongodb.client.MongoCollection<Document> baskets = database.getCollection("baskets");
        baskets.insertMany(Arrays.asList(
                new Document("_id", 1).append("owner", "o").append("status", "NEW")
                        .append("lines", Arrays.asList(stored("A1", 1), stored("B2", 2))),
                new Document("_id", 2).append("owner", "o").append("status", "NEW"),
                new Document("_id", 3).append("owner", "o").append("status", "NEW").append("lines", null),
                new Document("_id", 4).append("owner", "o").append("status", "NEW")
                        .append("lines", Arrays.asList(stored("A1", 3)))));

        GlUpdateResult all = client.mutations.updateBaskets(BasketFilter.builder().owner("o").build(), BasketPatch.builder().status("DONE")
                .linesUpdate(GlLineInputListUpdate.builder().updateAll(LinePatch.builder().qty(7).build()).build()).build());
        assertEquals(2, all.getMatched());
        assertEquals(2, all.getModified());
        assertEquals(Arrays.asList(Arrays.asList(7, 7), null, null, Arrays.asList(7)), basketQuantities(baskets));
        assertEquals(Arrays.asList("DONE", "NEW", "NEW", "DONE"), baskets.find().map(b -> b.getString("status")).into(new java.util.ArrayList<>()));

        GlUpdateResult some = client.mutations.updateBaskets(BasketFilter.builder().owner("o").build(), BasketPatch.builder()
                .linesUpdate(GlLineInputListUpdate.builder().update(new GlLineEdit(LineFilter.builder().sku("A1").build(), LinePatch.builder().qty(1).build())).build()).build());
        assertEquals(2, some.getMatched());
        assertEquals(2, some.getModified());
        assertEquals(Arrays.asList(Arrays.asList(1, 7), null, null, Arrays.asList(1)), basketQuantities(baskets));
    }

    @Test
    void anUpsertRefusesAnElementEdit() {
        IllegalArgumentException error = assertThrows(IllegalArgumentException.class, () -> client.mutations.saveBaskets(
                BasketFilter.builder().owner("o").build(), BasketPatch.builder().linesUpdate(GlLineInputListUpdate.builder().updateAll(LinePatch.builder().qty(7).build()).build()).build()));
        assertTrue(error.getMessage().contains("saveBaskets: an element edit cannot be inserted; use an update for 'lines'"), error.getMessage());
        assertEquals(0, database.getCollection("baskets").countDocuments());
    }

    private static Document stored(String sku, int qty) {
        return new Document("sku", sku).append("qty", qty);
    }

    private static List<List<Integer>> basketQuantities(com.mongodb.client.MongoCollection<Document> baskets) {
        return baskets.find().map(b -> {
            List<Document> lines = b.getList("lines", Document.class);
            return lines == null ? null : lines.stream().map(l -> l.getInteger("qty")).collect(Collectors.toList());
        }).into(new java.util.ArrayList<>());
    }
}
