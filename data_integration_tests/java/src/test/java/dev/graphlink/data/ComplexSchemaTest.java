package dev.graphlink.data;

import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoDatabase;
import dev.graphlink.data.complex.adapters.GLMongoAdapter;
import dev.graphlink.data.complex.client.GraphLinkDataClient;
import dev.graphlink.data.complex.enums.*;
import dev.graphlink.data.complex.inputs.*;
import dev.graphlink.data.complex.types.*;
import org.bson.Document;
import org.bson.types.Decimal128;
import org.bson.types.ObjectId;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.util.Arrays;
import java.util.Collections;
import java.util.Date;
import java.util.List;
import java.util.stream.Collectors;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** The generated client of schema/complex.graphql against a real MongoDB. */
class ComplexSchemaTest {
    private static final String REF_1 = "65f100000000000000000101";
    private static final String REF_2 = "65f100000000000000000102";
    private static final String REF_3 = "65f100000000000000000103";
    private static final String SINCE = "2026-04-01T10:00:00Z";
    /** The names of the keyword and generated-code fields, as stored. */
    private static final List<String> AWKWARD = Arrays.asList("class", "query", "prefix", "update", "tag", "value", "key",
            "filter", "options", "result", "operators", "document", "variables", "adapter", "sort");

    private static MongoClient mongo;
    private static MongoDatabase database;
    private static GraphLinkDataClient client;
    private String ann;
    private String bob;

    @BeforeAll
    static void connect() {
        mongo = MongoClients.create(System.getenv().getOrDefault("MONGO_URI", "mongodb://127.0.0.1:27917"));
        database = mongo.getDatabase("graphlink_complex");
        client = new GraphLinkDataClient(new GLMongoAdapter(database));
    }

    @AfterAll
    static void close() {
        mongo.close();
    }

    @BeforeEach
    void seed() {
        database.drop();
        ann = client.mutations.createCustomer(ann());
        bob = client.mutations.createCustomer(minimal("bob").build());
    }

    private static CustomerInput.Builder minimal(String name) {
        return CustomerInput.builder().fullName(name).ratio(0.5).balance("1.00").since("2025-01-01T00:00:00Z")
                .refs(Collections.<String>emptyList()).amounts(Collections.<String>emptyList()).status(Status.CLOSED)
                .priorities(Collections.<Priority>emptyList()).nicknames(Collections.<String>emptyList())
                .profile(ProfileInput.builder().first(name).last("z").build())
                .addresses(Collections.<AddressInput>emptyList());
    }

    private static CustomerInput ann() {
        PhoneInput mobile = PhoneInput.builder().number("1").kind(PhoneKind.MOBILE).build();
        PhoneInput home = PhoneInput.builder().number("2").kind(PhoneKind.HOME).build();
        return minimal("ann")
                .default_(true).class_("class-v").new_(7).query("query-v").prefix("prefix-v").update("update-v")
                .tag("tag-v").value("value-v").key("key-v").filter("filter-v").options("options-v").result("result-v")
                .operators("operators-v").document("document-v").variables("variables-v").adapter("adapter-v")
                .limit(3).skip(4).sort("sort-v")
                .score(10).big(9000000000L).ratio(1.5).balance("12.50").cents(150).day("2026-03-15").since(SINCE)
                .ownerRef(REF_1).refs(Arrays.asList(REF_1, REF_2)).friendIds(Arrays.asList("f1", "f2"))
                .amounts(Arrays.asList("1.5", "2.25")).days(Arrays.asList("2026-01-01", "2026-02-01"))
                .status(Status.ACTIVE).maybeStatus(Status.SUSPENDED)
                .priorities(Arrays.asList(Priority.LOW, Priority.HIGH)).nicknames(Arrays.asList("a", null))
                .matrix(Arrays.asList(Arrays.asList(1, 2), Collections.singletonList(3)))
                .shapes(Collections.singletonList(Collections.singletonList(PointInput.builder().x(1).y(2).build())))
                .profile(ProfileInput.builder().first("Ann").last("Lee").born("1990-05-06")
                        .contact(ContactInput.builder().email("ann@example.com").phones(Arrays.asList(mobile, home)).build())
                        .build())
                .previous(AddressInput.builder().city("Nice").geo(GeoInput.builder().lat(43.7).lng(7.2).build()).build())
                .addresses(Arrays.asList(
                        AddressInput.builder().city("Paris").zip("75").build(),
                        AddressInput.builder().city("Lyon").zip("69").labels(Collections.singletonList("work")).build()))
                .tree(NodeInput.builder().label("root").children(Collections.singletonList(NodeInput.builder()
                        .label("child").children(Collections.singletonList(NodeInput.builder().label("leaf").build()))
                        .build())).build())
                .build();
    }

    private Customer customer(String id) {
        return client.queries.findCustomer(CustomerFilter.builder().id(id).build());
    }

    private static Document stored(String id) {
        return database.getCollection("customers").find(new Document("_id", new ObjectId(id))).first();
    }

    private static List<String> names(CustomerFilter filter) {
        return client.queries.findCustomers(filter,
                        new GLFindCustomersOptions().sort(GlCustomerSortField.NAME, GlSortDirection.ASC))
                .stream().map(Customer::getName).collect(Collectors.toList());
    }

    private static void matchesAnn(CustomerFilter filter) {
        assertEquals(Collections.singletonList("ann"), names(filter), () -> filter.toStore().toString());
    }

    @Test
    void storesEveryTypeAsItsOwnBsonType() {
        Document document = stored(ann);
        assertEquals("ann", document.get("full_name"));
        assertEquals(new ObjectId(REF_1), document.get("ownerRef"));
        assertEquals(Arrays.asList(new ObjectId(REF_1), new ObjectId(REF_2)), document.get("refs"));
        assertEquals(Decimal128.parse("12.50"), document.get("balance"));
        assertEquals(Decimal128.parse("150"), document.get("cents"));
        assertEquals(Date.class, document.get("since").getClass());
        assertEquals("2026-03-15", document.get("day"), "a Date is an ISO string unless its codec says otherwise");
        assertEquals(Date.class, document.get("profile", Document.class).get("born").getClass());
        assertEquals("Lee", document.get("profile", Document.class).get("last_name"));
        assertEquals("Nice", document.get("previous", Document.class).get("town"));
        assertEquals(9000000000L, document.get("big"));
    }

    @Test
    void storesFieldsWithAwkwardNames() {
        Document document = stored(ann);
        for (String field : AWKWARD) {
            assertEquals(field + "-v", document.get(field), field);
        }
    }

    @Test
    void readsBackWhatWasWritten() {
        Customer found = customer(ann);
        assertEquals("class-v", found.getClass_());
        assertEquals("document-v", found.getDocument());
        assertEquals("prefix-v", found.getPrefix());
        assertEquals(true, found.getDefault_());
        assertEquals(7, found.getNew_());
        assertEquals(9000000000L, found.getBig());
        assertEquals("12.50", found.getBalance());
        assertEquals(150, found.getCents());
        assertEquals("2026-03-15", found.getDay());
        assertEquals(SINCE, found.getSince());
        assertEquals(REF_1, found.getOwnerRef());
        assertEquals(Arrays.asList(REF_1, REF_2), found.getRefs());
        assertEquals(Arrays.asList("1.5", "2.25"), found.getAmounts());
        assertEquals(Arrays.asList("a", null), found.getNicknames());
        assertEquals(Arrays.asList(Arrays.asList(1, 2), Collections.singletonList(3)), found.getMatrix());
        assertEquals(2, found.getShapes().get(0).get(0).getY());
        assertEquals("1990-05-06", found.getProfile().getBorn());
        assertEquals(PhoneKind.HOME, found.getProfile().getContact().getPhones().get(1).getKind());
        assertEquals("leaf", found.getTree().getChildren().get(0).getChildren().get(0).getLabel());
    }

    @Test
    void filtersFieldsWithAwkwardNames() {
        matchesAnn(CustomerFilter.builder().class_("class-v").build());
        matchesAnn(CustomerFilter.builder().query("query-v").build());
        matchesAnn(CustomerFilter.builder().prefix("prefix-v").build());
        matchesAnn(CustomerFilter.builder().update("update-v").build());
        matchesAnn(CustomerFilter.builder().tag("tag-v").build());
        matchesAnn(CustomerFilter.builder().value("value-v").build());
        matchesAnn(CustomerFilter.builder().key("key-v").build());
        matchesAnn(CustomerFilter.builder().filter("filter-v").build());
        matchesAnn(CustomerFilter.builder().options("options-v").build());
        matchesAnn(CustomerFilter.builder().operators("operators-v").build());
        matchesAnn(CustomerFilter.builder().document("document-v").build());
        matchesAnn(CustomerFilter.builder().sort("sort-v").build());
        matchesAnn(CustomerFilter.builder().default_(true).new_(7).limit(3).skip(4).build());
        matchesAnn(CustomerFilter.builder().prefixFilter(GlStringFilter.builder().regex("^prefix").build()).build());
        matchesAnn(CustomerFilter.builder().or(Arrays.asList(CustomerFilter.builder().query("query-v").build(), CustomerFilter.builder().query("none").build())).build());
    }

    @Test
    void filtersTaggedValues() {
        matchesAnn(CustomerFilter.builder().since(SINCE).build());
        matchesAnn(CustomerFilter.builder().sinceFilter(GlDateTimeFilter.builder().gt("2026-01-01T00:00:00Z").build()).build());
        matchesAnn(CustomerFilter.builder().balance("12.50").build());
        matchesAnn(CustomerFilter.builder().balanceFilter(GlBigDecimalFilter.builder().gt("2").build()).build());
        matchesAnn(CustomerFilter.builder().centsFilter(GlCentsFilter.builder().in(Arrays.asList(150, 151)).build()).build());
        matchesAnn(CustomerFilter.builder().day("2026-03-15").build());
        matchesAnn(CustomerFilter.builder().dayFilter(GlDateFilter.builder().lte("2026-03-15").build()).build());
        matchesAnn(CustomerFilter.builder().ownerRef(REF_1).build());
        matchesAnn(CustomerFilter.builder().ownerRefFilter(GlRefFilter.builder().in(Arrays.asList(REF_1, REF_3)).build()).build());
        matchesAnn(CustomerFilter.builder().refs(REF_2).build());
        matchesAnn(CustomerFilter.builder().refsFilter(GlRefListFilter.builder().all(Arrays.asList(REF_1, REF_2)).build()).build());
        matchesAnn(CustomerFilter.builder().friendIds("f2").build());
        matchesAnn(CustomerFilter.builder().amounts("2.25").build());
        matchesAnn(CustomerFilter.builder().days("2026-02-01").build());
        matchesAnn(CustomerFilter.builder().bigFilter(GlLongFilter.builder().gt(8000000000L).build()).build());
        matchesAnn(CustomerFilter.builder().prioritiesFilter(GlPriorityListFilter.builder().all(Arrays.asList(Priority.LOW, Priority.HIGH)).build()).build());
        matchesAnn(CustomerFilter.builder().maybeStatusFilter(GlStatusFilter.builder().isNull(false).build()).build());
    }

    @Test
    void filtersEmbeddedDocuments() {
        matchesAnn(CustomerFilter.builder().profile(ProfileFilter.builder().last("Lee").born("1990-05-06").build()).build());
        matchesAnn(CustomerFilter.builder().previous(AddressFilter.builder().geo(GeoFilter.builder().lat(43.7).build()).build()).build());
        matchesAnn(CustomerFilter.builder().addresses(AddressFilter.builder().city("Lyon").zip("69").build()).build());
        assertEquals(Collections.emptyList(), names(CustomerFilter.builder().addresses(AddressFilter.builder().city("Lyon").zip("75").build()).build()));
        matchesAnn(CustomerFilter.builder().addresses(AddressFilter.builder().labels("work").build()).build());
        matchesAnn(CustomerFilter.builder().profile(ProfileFilter.builder()
                .contact(ContactFilter.builder().phones(PhoneFilter.builder().number("2").kind(PhoneKind.HOME).build()).build()).build()).build());
        assertEquals(Collections.emptyList(), names(CustomerFilter.builder().profile(ProfileFilter.builder()
                .contact(ContactFilter.builder().phones(PhoneFilter.builder().number("2").kind(PhoneKind.MOBILE).build()).build()).build()).build()));
        matchesAnn(CustomerFilter.builder().tree(NodeFilter.builder().children(NodeFilter.builder().label("child").build()).build()).build());
        matchesAnn(CustomerFilter.builder().tree(NodeFilter.builder().children(NodeFilter.builder().children(NodeFilter.builder().label("leaf").build()).build()).build()).build());
        matchesAnn(CustomerFilter.builder().addresses(AddressFilter.builder()
                .or(Arrays.asList(AddressFilter.builder().city("Paris").build(), AddressFilter.builder().city("none").build())).build()).build());
    }

    @Test
    void sortsByNestedAndTaggedPaths() {
        for (GlCustomerSortField field : GlCustomerSortField.values()) {
            assertEquals(2, client.queries.findCustomers(null,
                    new GLFindCustomersOptions().sort(field, GlSortDirection.ASC)).size());
        }
        assertEquals("ann", client.queries.findCustomers(null,
                new GLFindCustomersOptions().sort(GlCustomerSortField.SINCE, GlSortDirection.DESC)).get(0).getName());
    }

    @Test
    void setsFieldsWithAwkwardNames() {
        client.mutations.updateCustomers(CustomerFilter.builder().id(bob).build(), CustomerPatch.builder().class_("c").query("q")
                .prefix("p").update("u").tag("t").value("v").key("k").filter("f").options("o").result("r")
                .operators("op").document("d").variables("va").adapter("a").sort("s").default_(false).new_(1).build());
        Customer found = customer(bob);
        assertEquals(Arrays.asList("c", "q", "p", "u", "t", "v", "k", "f", "o", "r", "op", "d", "va", "a", "s"),
                Arrays.asList(found.getClass_(), found.getQuery(), found.getPrefix(), found.getUpdate(), found.getTag(),
                        found.getValue(), found.getKey(), found.getFilter(), found.getOptions(), found.getResult(),
                        found.getOperators(), found.getDocument(), found.getVariables(), found.getAdapter(), found.getSort()));
    }

    @Test
    void patchesTaggedValuesAndLists() {
        client.mutations.updateCustomers(CustomerFilter.builder().id(ann).build(), CustomerPatch.builder()
                .balanceUpdate(GlBigDecimalRequiredUpdate.builder().inc("0.25").build())
                .centsUpdate(GlCentsUpdate.builder().inc(5).build())
                .dayUpdate(GlDateUpdate.builder().max("2027-01-01").build())
                .bigUpdate(GlLongUpdate.builder().inc(1L).build())
                .refsUpdate(GlRefListRequiredUpdate.builder().addToSet(REF_3).build())
                .amounts(Arrays.asList("9.99"))
                .days(Arrays.asList("2030-01-01"))
                .friendIdsUpdate(GlidListUpdate.builder().pull("f1").build())
                .prioritiesUpdate(GlPriorityListRequiredUpdate.builder().pullAll(Arrays.asList(Priority.LOW)).build())
                .ownerRef(REF_2)
                .matrix(Collections.singletonList(Collections.singletonList(9)))
                .nicknames(Arrays.asList(null, "b")).build());
        Customer found = customer(ann);
        assertEquals("12.75", found.getBalance());
        assertEquals(155, found.getCents());
        assertEquals("2027-01-01", found.getDay());
        assertEquals(9000000001L, found.getBig());
        assertEquals(Arrays.asList(REF_1, REF_2, REF_3), found.getRefs());
        assertEquals(Collections.singletonList("9.99"), found.getAmounts());
        assertEquals(Collections.singletonList("2030-01-01"), found.getDays());
        assertEquals(Collections.singletonList("f2"), found.getFriendIds());
        assertEquals(Collections.singletonList(Priority.HIGH), found.getPriorities());
        assertEquals(REF_2, found.getOwnerRef());
        assertEquals(Collections.singletonList(Collections.singletonList(9)), found.getMatrix());
        assertEquals(Arrays.asList(null, "b"), found.getNicknames());

        client.mutations.updateCustomers(CustomerFilter.builder().id(ann).build(),
                CustomerPatch.builder().refsUpdate(GlRefListRequiredUpdate.builder().pull(REF_1).build()).build());
        client.mutations.updateCustomers(CustomerFilter.builder().id(ann).build(),
                CustomerPatch.builder().refsUpdate(GlRefListRequiredUpdate.builder().pullAll(Arrays.asList(REF_2)).build()).build());
        assertEquals(Collections.singletonList(REF_3), customer(ann).getRefs());
    }

    @Test
    void patchesEmbeddedDocuments() {
        client.mutations.updateCustomers(CustomerFilter.builder().id(ann).build(), CustomerPatch.builder()
                .profile(ProfilePatch.builder().born("2000-01-01").contact(ContactPatch.builder().email("new@example.com").build()).build())
                .previous(AddressPatch.builder().geo(GeoPatch.builder().lat(1.0).build()).build()).build());
        Customer found = customer(ann);
        assertEquals("2000-01-01", found.getProfile().getBorn());
        assertEquals("Lee", found.getProfile().getLast());
        assertEquals("new@example.com", found.getProfile().getContact().getEmail());
        assertEquals(2, found.getProfile().getContact().getPhones().size());
        assertEquals(1.0, found.getPrevious().getGeo().getLat());
        assertEquals(7.2, found.getPrevious().getGeo().getLng());
    }

    @Test
    void replacesAndUnsetsEmbeddedDocuments() {
        client.mutations.replaceCustomers(CustomerFilter.builder().id(ann).build(), CustomerReplace.builder()
                .previous(AddressInput.builder().city("Lyon").build()).build());
        Customer found = customer(ann);
        assertEquals("Lyon", found.getPrevious().getCity());
        assertNull(found.getPrevious().getZip());
        assertNull(found.getPrevious().getGeo());

        client.mutations.updateCustomers(CustomerFilter.builder().id(ann).build(),
                CustomerPatch.builder().previousUpdate(GlAddressUpdate.builder().unset(true).build()).build());
        assertNull(customer(ann).getPrevious());
        assertFalse(stored(ann).containsKey("previous"));
    }

    @Test
    void guardsAllButTheMutationThatAllowsAnEmptyFilter() {
        CustomerPatch patch = CustomerPatch.builder().tag("all").build();
        assertThrows(IllegalArgumentException.class, () -> client.mutations.updateCustomers(CustomerFilter.builder().build(), patch));
        assertEquals(2L, client.mutations.updateAllCustomers(null, patch).getMatched());
    }

    @Test
    void returnsTheDocumentItUpdatesOrDeletes() {
        assertEquals("x", client.mutations.updateCustomer(CustomerFilter.builder().id(bob).build(), CustomerPatch.builder().tag("x").build()).getTag());
        assertEquals("bob", client.mutations.deleteCustomer(CustomerFilter.builder().id(bob).build()).getName());
        assertEquals(1, client.queries.countCustomers(null));
    }

    @Test
    void projects() {
        Customer_ClassIdName_ypj2wq card = client.queries.customerCards(CustomerFilter.builder().id(ann).build()).get(0);
        assertEquals("class-v", card.getClass_());
        assertEquals("Lee", card.getProfile().getLast());
        assertEquals("2", card.getProfile().getContact().getPhones().get(1).getNumber());
        Customer_AddressesPreviousShapes_1ysnl8x places = client.queries.customerPlaces(CustomerFilter.builder().id(ann).build());
        assertEquals("Nice", places.getPrevious().getCity());
        assertEquals("69", places.getAddresses().get(1).getZip());
        assertEquals(1, places.getShapes().get(0).get(0).getX());
        assertEquals("child", places.getTree().getChildren().get(0).getLabel());
        Customer_BalanceNameSince renamed =
                client.mutations.rename(CustomerPatch.builder().name("anna").build(), CustomerFilter.builder().id(ann).build());
        assertEquals("anna", renamed.getName());
        assertEquals("12.50", renamed.getBalance());
        assertEquals(SINCE, renamed.getSince());
    }

    @Test
    void worksWithAStringId() {
        ProductInput pen = ProductInput.builder().sku("pen").title("Pen").price("1.20").stock(5).build();
        assertEquals("pen", client.mutations.createProduct(pen));
        assertEquals(Collections.singletonList("cup"), client.mutations.createProducts(Collections.singletonList(
                ProductInput.builder().sku("cup").title("Cup").price("3").stock(1).build())));
        assertEquals("Pen", client.queries.findProduct(ProductFilter.builder().sku("pen").build()).getTitle());
        GlUpsertResult inserted = client.mutations.saveProduct(ProductFilter.builder().sku("ink").build(), ProductPatch.builder()
                .title("Ink").priceUpdate(GlBigDecimalRequiredUpdate.builder().setOnInsert("2").build())
                .stockUpdate(GlIntRequiredUpdate.builder().inc(4).build()).build());
        assertEquals("ink", inserted.getUpsertedId());
        assertEquals(4, client.queries.findProduct(ProductFilter.builder().sku("ink").build()).getStock());
    }

    @Test
    void worksWithAnIntId() {
        assertEquals(5, client.mutations.createCounter(CounterInput.builder().id(5).hits(1L).build()));
        assertEquals(3L, client.mutations.hit(CounterFilter.builder().id(5).build(),
                CounterPatch.builder().hitsUpdate(GlLongRequiredUpdate.builder().inc(2L).build()).build()).getHits());
        assertEquals("6", client.mutations.saveCounter(CounterFilter.builder().id(6).build(), CounterPatch.builder().hits(1L).build()).getUpsertedId());
        assertEquals(6, client.queries.findCounter(CounterFilter.builder().id(6).build()).getId());
    }

    @Test
    void worksWithAnEntityThatImplementsAnInterface() {
        String id = client.mutations.createOrder(OrderInput.builder().customerId(ann).createdAt(SINCE).state(OrderState.DRAFT)
                .lines(Arrays.asList(LineInput.builder().sku("pen").qty(2).price("1.20").build(),
                        LineInput.builder().sku("cup").qty(1).price("3").build())).build());
        OrderFilter expensive = OrderFilter.builder().lines(LineFilter.builder().sku("cup")
                .priceFilter(GlBigDecimalFilter.builder().gte("3").build()).build()).build();
        assertEquals(id, client.queries.findOrders(expensive).get(0).getId());
        assertNotNull(client.queries.orderLines(expensive).get(0).getLines().get(1).getPrice());
        assertEquals(OrderState.PAID,
                client.mutations.updateOrder(OrderFilter.builder().id(id).build(), OrderPatch.builder().state(OrderState.PAID).build()).getState());
    }

    @Test
    void worksWithAnEntityNamedDocument() {
        String id = client.mutations.createDocument(DocumentInput.builder().list(Collections.singletonList("a")).map("m").build());
        assertEquals("m", client.queries.findDocuments(DocumentFilter.builder().id(id).list("a").build()).get(0).getMap());
        assertNull(client.mutations.updateDocument(DocumentFilter.builder().map("none").build(), DocumentPatch.builder().map("x").build()));
        assertEquals(1L, client.mutations.deleteDocuments(DocumentFilter.builder().id(id).build()).getDeleted());
        assertTrue(client.queries.findDocuments(null).isEmpty());
    }
}
