package dev.graphlink.data

import com.mongodb.client.model.Filters
import dev.graphlink.data.complex.adapters.GLMongoAdapter
import dev.graphlink.data.complex.client.GraphLinkDataClient
import dev.graphlink.data.complex.enums.*
import dev.graphlink.data.complex.inputs.*
import dev.graphlink.data.complex.types.Customer
import kotlinx.coroutines.flow.firstOrNull
import kotlinx.coroutines.runBlocking
import org.bson.types.Decimal128
import org.bson.types.ObjectId
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.assertThrows
import java.util.Date
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.bson.Document as Bson

/** The generated Kotlin client of schema/complex.graphql against a real MongoDB. */
class ComplexSchemaTest {
    private val database = Mongo.database("graphlink_kotlin_complex")
    private val client = GraphLinkDataClient(GLMongoAdapter(database))
    private lateinit var ann: String
    private lateinit var bob: String

    @BeforeEach
    fun seed() = io {
        database.drop()
        ann = client.mutations.createCustomer(ann())
        bob = client.mutations.createCustomer(minimal("bob"))
    }

    private fun minimal(name: String) = CustomerInput(
        fullName = name, ratio = 0.5, balance = "1.00", since = "2025-01-01T00:00:00Z", refs = emptyList(), amounts = emptyList(),
        status = Status.CLOSED, priorities = emptyList(), nicknames = emptyList(), profile = ProfileInput(first = name, last = "z"),
        addresses = emptyList())

    private fun ann() = minimal("ann").copy(
        default = true, class_ = "class-v", new = 7, query = "query-v", prefix = "prefix-v", update = "update-v", tag = "tag-v",
        value = "value-v", key = "key-v", filter = "filter-v", options = "options-v", result = "result-v", operators = "operators-v",
        document = "document-v", variables = "variables-v", adapter = "adapter-v", limit = 3, skip = 4, sort = "sort-v",
        score = 10, big = 9000000000L, ratio = 1.5, balance = "12.50", cents = 150, day = "2026-03-15", since = SINCE,
        ownerRef = REF_1, refs = listOf(REF_1, REF_2), friendIds = listOf("f1", "f2"), amounts = listOf("1.5", "2.25"),
        days = listOf("2026-01-01", "2026-02-01"), status = Status.ACTIVE, maybeStatus = Status.SUSPENDED,
        priorities = listOf(Priority.LOW, Priority.HIGH), nicknames = listOf("a", null), matrix = listOf(listOf(1, 2), listOf(3)),
        shapes = listOf(listOf(PointInput(x = 1, y = 2))),
        profile = ProfileInput(first = "Ann", last = "Lee", born = "1990-05-06", contact = ContactInput(email = "ann@example.com",
            phones = listOf(PhoneInput(number = "1", kind = PhoneKind.MOBILE), PhoneInput(number = "2", kind = PhoneKind.HOME)))),
        previous = AddressInput(city = "Nice", geo = GeoInput(lat = 43.7, lng = 7.2)),
        addresses = listOf(AddressInput(city = "Paris", zip = "75"), AddressInput(city = "Lyon", zip = "69", labels = listOf("work"))),
        tree = NodeInput(label = "root", children = listOf(NodeInput(label = "child", children = listOf(NodeInput(label = "leaf"))))))

    private suspend fun customer(id: String): Customer = client.queries.findCustomer(CustomerFilter(id = id))!!

    private suspend fun stored(id: String): Bson =
        database.getCollection("customers", Bson::class.java).find(Filters.eq("_id", ObjectId(id))).firstOrNull()!!

    private suspend fun names(filter: CustomerFilter?): List<String> =
        client.queries.findCustomers(filter, GLFindCustomersOptions().sort(GlCustomerSortField.NAME, GlSortDirection.ASC)).map { it.name }

    private suspend fun matchesAnn(filter: CustomerFilter) = assertEquals(listOf("ann"), names(filter), filter.toStore().toString())

    @Test
    fun storesEveryTypeAsItsOwnBsonType() = io {
        val document = stored(ann)
        assertEquals("ann", document["full_name"])
        assertEquals(ObjectId(REF_1), document["ownerRef"])
        assertEquals(listOf(ObjectId(REF_1), ObjectId(REF_2)), document["refs"])
        assertEquals(Decimal128.parse("12.50"), document["balance"])
        assertEquals(Decimal128.parse("150"), document["cents"])
        assertTrue(document["since"] is Date)
        assertEquals("2026-03-15", document["day"])
        assertTrue(document.get("profile", Bson::class.java)["born"] is Date)
        assertEquals("Lee", document.get("profile", Bson::class.java)["last_name"])
        assertEquals("Nice", document.get("previous", Bson::class.java)["town"])
        assertEquals(9000000000L, document["big"])
    }

    @Test
    fun storesFieldsWithAwkwardNames() = io {
        val document = stored(ann)
        for (field in AWKWARD) assertEquals("$field-v", document[field], field)
    }

    @Test
    fun readsBackWhatWasWritten() = io {
        val found = customer(ann)
        assertEquals("class-v", found.class_)
        assertEquals("document-v", found.document)
        assertEquals("prefix-v", found.prefix)
        assertEquals(true, found.default)
        assertEquals(7, found.new)
        assertEquals(9000000000L, found.big)
        assertEquals("12.50", found.balance)
        assertEquals(150, found.cents)
        assertEquals("2026-03-15", found.day)
        assertEquals(SINCE, found.since)
        assertEquals(REF_1, found.ownerRef)
        assertEquals(listOf(REF_1, REF_2), found.refs)
        assertEquals(listOf("1.5", "2.25"), found.amounts)
        assertEquals(listOf("a", null), found.nicknames)
        assertEquals(listOf(listOf(1, 2), listOf(3)), found.matrix)
        assertEquals(2, found.shapes!![0][0].y)
        assertEquals("1990-05-06", found.profile.born)
        assertEquals(PhoneKind.HOME, found.profile.contact!!.phones!![1].kind)
        assertEquals("leaf", found.tree!!.children!![0].children!![0].label)
    }

    @Test
    fun filtersFieldsWithAwkwardNames() = io {
        matchesAnn(CustomerFilter(class_ = "class-v"))
        matchesAnn(CustomerFilter(query = "query-v"))
        matchesAnn(CustomerFilter(prefix = "prefix-v"))
        matchesAnn(CustomerFilter(update = "update-v"))
        matchesAnn(CustomerFilter(tag = "tag-v"))
        matchesAnn(CustomerFilter(value = "value-v"))
        matchesAnn(CustomerFilter(key = "key-v"))
        matchesAnn(CustomerFilter(filter = "filter-v"))
        matchesAnn(CustomerFilter(options = "options-v"))
        matchesAnn(CustomerFilter(operators = "operators-v"))
        matchesAnn(CustomerFilter(document = "document-v"))
        matchesAnn(CustomerFilter(sort = "sort-v"))
        matchesAnn(CustomerFilter(default = true, new = 7, limit = 3, skip = 4))
        matchesAnn(CustomerFilter(prefixFilter = GlStringFilter(regex = "^prefix")))
        matchesAnn(CustomerFilter(or = listOf(CustomerFilter(query = "query-v"), CustomerFilter(query = "none"))))
    }

    @Test
    fun filtersTaggedValues() = io {
        matchesAnn(CustomerFilter(since = SINCE))
        matchesAnn(CustomerFilter(sinceFilter = GlDateTimeFilter(gt = "2026-01-01T00:00:00Z")))
        matchesAnn(CustomerFilter(balance = "12.50"))
        matchesAnn(CustomerFilter(balanceFilter = GlBigDecimalFilter(gt = "2")))
        matchesAnn(CustomerFilter(centsFilter = GlCentsFilter(in_ = listOf(150, 151))))
        matchesAnn(CustomerFilter(day = "2026-03-15"))
        matchesAnn(CustomerFilter(dayFilter = GlDateFilter(lte = "2026-03-15")))
        matchesAnn(CustomerFilter(ownerRef = REF_1))
        matchesAnn(CustomerFilter(ownerRefFilter = GlRefFilter(in_ = listOf(REF_1, REF_3))))
        matchesAnn(CustomerFilter(refs = REF_2))
        matchesAnn(CustomerFilter(refsFilter = GlRefListFilter(all = listOf(REF_1, REF_2))))
        matchesAnn(CustomerFilter(friendIds = "f2"))
        matchesAnn(CustomerFilter(amounts = "2.25"))
        matchesAnn(CustomerFilter(days = "2026-02-01"))
        matchesAnn(CustomerFilter(bigFilter = GlLongFilter(gt = 8000000000L)))
        matchesAnn(CustomerFilter(prioritiesFilter = GlPriorityListFilter(all = listOf(Priority.LOW, Priority.HIGH))))
        matchesAnn(CustomerFilter(maybeStatusFilter = GlStatusFilter(isNull = false)))
    }

    @Test
    fun filtersEmbeddedDocuments() = io {
        matchesAnn(CustomerFilter(profile = ProfileFilter(last = "Lee", born = "1990-05-06")))
        matchesAnn(CustomerFilter(previous = AddressFilter(geo = GeoFilter(lat = 43.7))))
        matchesAnn(CustomerFilter(addresses = AddressFilter(city = "Lyon", zip = "69")))
        assertEquals(emptyList(), names(CustomerFilter(addresses = AddressFilter(city = "Lyon", zip = "75"))))
        matchesAnn(CustomerFilter(addresses = AddressFilter(labels = "work")))
        matchesAnn(CustomerFilter(profile = ProfileFilter(contact = ContactFilter(phones = PhoneFilter(number = "2", kind = PhoneKind.HOME)))))
        assertEquals(emptyList(), names(CustomerFilter(profile = ProfileFilter(
            contact = ContactFilter(phones = PhoneFilter(number = "2", kind = PhoneKind.MOBILE))))))
        matchesAnn(CustomerFilter(tree = NodeFilter(children = NodeFilter(label = "child"))))
        matchesAnn(CustomerFilter(tree = NodeFilter(children = NodeFilter(children = NodeFilter(label = "leaf")))))
        matchesAnn(CustomerFilter(addresses = AddressFilter(or = listOf(AddressFilter(city = "Paris"), AddressFilter(city = "none")))))
    }

    @Test
    fun sortsByNestedAndTaggedPaths() = io {
        for (field in GlCustomerSortField.values()) {
            assertEquals(2, client.queries.findCustomers(null, GLFindCustomersOptions().sort(field, GlSortDirection.ASC)).size)
        }
        assertEquals("ann", client.queries.findCustomers(null,
            GLFindCustomersOptions().sort(GlCustomerSortField.SINCE, GlSortDirection.DESC))[0].name)
    }

    @Test
    fun setsFieldsWithAwkwardNames() = io {
        client.mutations.updateCustomers(CustomerFilter(id = bob), CustomerPatch(class_ = "c", query = "q", prefix = "p", update = "u",
            tag = "t", value = "v", key = "k", filter = "f", options = "o", result = "r", operators = "op", document = "d",
            variables = "va", adapter = "a", sort = "s", default = false, new = 1))
        val found = customer(bob)
        assertEquals(listOf("c", "q", "p", "u", "t", "v", "k", "f", "o", "r", "op", "d", "va", "a", "s"),
            listOf(found.class_, found.query, found.prefix, found.update, found.tag, found.value, found.key, found.filter,
                found.options, found.result, found.operators, found.document, found.variables, found.adapter, found.sort))
    }

    @Test
    fun patchesTaggedValuesAndLists() = io {
        client.mutations.updateCustomers(CustomerFilter(id = ann), CustomerPatch(
            balanceUpdate = GlBigDecimalRequiredUpdate(inc = "0.25"),
            centsUpdate = GlCentsUpdate(inc = 5),
            dayUpdate = GlDateUpdate(max = "2027-01-01"),
            bigUpdate = GlLongUpdate(inc = 1L),
            refsUpdate = GlRefListRequiredUpdate(addToSet = REF_3),
            amounts = listOf("9.99"),
            days = listOf("2030-01-01"),
            friendIdsUpdate = GlidListUpdate(pull = "f1"),
            prioritiesUpdate = GlPriorityListRequiredUpdate(pullAll = listOf(Priority.LOW)),
            ownerRef = REF_2,
            matrix = listOf(listOf(9)),
            nicknames = listOf(null, "b")))
        val found = customer(ann)
        assertEquals("12.75", found.balance)
        assertEquals(155, found.cents)
        assertEquals("2027-01-01", found.day)
        assertEquals(9000000001L, found.big)
        assertEquals(listOf(REF_1, REF_2, REF_3), found.refs)
        assertEquals(listOf("9.99"), found.amounts)
        assertEquals(listOf("2030-01-01"), found.days)
        assertEquals(listOf("f2"), found.friendIds)
        assertEquals(listOf(Priority.HIGH), found.priorities)
        assertEquals(REF_2, found.ownerRef)
        assertEquals(listOf(listOf(9)), found.matrix)
        assertEquals(listOf(null, "b"), found.nicknames)

        client.mutations.updateCustomers(CustomerFilter(id = ann), CustomerPatch(refsUpdate = GlRefListRequiredUpdate(pull = REF_1)))
        client.mutations.updateCustomers(CustomerFilter(id = ann), CustomerPatch(refsUpdate = GlRefListRequiredUpdate(pullAll = listOf(REF_2))))
        assertEquals(listOf(REF_3), customer(ann).refs)
    }

    @Test
    fun patchesEmbeddedDocuments() = io {
        client.mutations.updateCustomers(CustomerFilter(id = ann), CustomerPatch(
            profile = ProfilePatch(born = "2000-01-01", contact = ContactPatch(email = "new@example.com")),
            previous = AddressPatch(geo = GeoPatch(lat = 1.0))))
        val found = customer(ann)
        assertEquals("2000-01-01", found.profile.born)
        assertEquals("Lee", found.profile.last)
        assertEquals("new@example.com", found.profile.contact?.email)
        assertEquals(2, found.profile.contact?.phones?.size)
        assertEquals(1.0, found.previous?.geo?.lat)
        assertEquals(7.2, found.previous?.geo?.lng)
    }

    @Test
    fun replacesAndUnsetsEmbeddedDocuments() = io {
        client.mutations.replaceCustomers(CustomerFilter(id = ann), CustomerReplace(previous = AddressInput(city = "Lyon")))
        val found = customer(ann)
        assertEquals("Lyon", found.previous?.city)
        assertNull(found.previous?.zip)
        assertNull(found.previous?.geo)

        client.mutations.updateCustomers(CustomerFilter(id = ann), CustomerPatch(previousUpdate = GlAddressUpdate(unset = true)))
        assertNull(customer(ann).previous)
        assertFalse(stored(ann).containsKey("previous"))
    }

    @Test
    fun guardsAllButTheMutationThatAllowsAnEmptyFilter() = io {
        val patch = CustomerPatch(tag = "all")
        assertThrows<IllegalArgumentException> { runBlocking { client.mutations.updateCustomers(CustomerFilter(), patch) } }
        assertEquals(2L, client.mutations.updateAllCustomers(null, patch).matched)
    }

    @Test
    fun returnsTheDocumentItUpdatesOrDeletes() = io {
        assertEquals("x", client.mutations.updateCustomer(CustomerFilter(id = bob), CustomerPatch(tag = "x"))?.tag)
        assertEquals("bob", client.mutations.deleteCustomer(CustomerFilter(id = bob))?.name)
        assertEquals(1, client.queries.countCustomers())
    }

    @Test
    fun projects() = io {
        val card = client.queries.customerCards(CustomerFilter(id = ann))[0]
        assertEquals("class-v", card.class_)
        assertEquals("Lee", card.profile.last)
        assertEquals("2", card.profile.contact!!.phones!![1].number)
        val places = client.queries.customerPlaces(CustomerFilter(id = ann))!!
        assertEquals("Nice", places.previous?.city)
        assertEquals("69", places.addresses[1].zip)
        assertEquals(1, places.shapes!![0][0].x)
        assertEquals("child", places.tree!!.children!![0].label)
        val renamed = client.mutations.rename(CustomerPatch(name = "anna"), CustomerFilter(id = ann))!!
        assertEquals("anna", renamed.name)
        assertEquals("12.50", renamed.balance)
        assertEquals(SINCE, renamed.since)
    }

    @Test
    fun worksWithAStringId() = io {
        assertEquals("pen", client.mutations.createProduct(ProductInput(sku = "pen", title = "Pen", price = "1.20", stock = 5)))
        assertEquals(listOf("cup"), client.mutations.createProducts(listOf(ProductInput(sku = "cup", title = "Cup", price = "3", stock = 1))))
        assertEquals("Pen", client.queries.findProduct(ProductFilter(sku = "pen"))?.title)
        val inserted = client.mutations.saveProduct(ProductFilter(sku = "ink"), ProductPatch(title = "Ink",
            priceUpdate = GlBigDecimalRequiredUpdate(setOnInsert = "2"), stockUpdate = GlIntRequiredUpdate(inc = 4)))
        assertEquals("ink", inserted.upsertedId)
        assertEquals(4, client.queries.findProduct(ProductFilter(sku = "ink"))?.stock)
    }

    @Test
    fun worksWithAnIntId() = io {
        assertEquals(5, client.mutations.createCounter(CounterInput(id = 5, hits = 1L)))
        assertEquals(3L, client.mutations.hit(CounterFilter(id = 5), CounterPatch(hitsUpdate = GlLongRequiredUpdate(inc = 2L)))?.hits)
        assertEquals("6", client.mutations.saveCounter(CounterFilter(id = 6), CounterPatch(hits = 1L)).upsertedId)
        assertEquals(6, client.queries.findCounter(CounterFilter(id = 6))?.id)
    }

    @Test
    fun worksWithAnEntityThatImplementsAnInterface() = io {
        val id = client.mutations.createOrder(OrderInput(customerId = ann, createdAt = SINCE, state = OrderState.DRAFT,
            lines = listOf(LineInput(sku = "pen", qty = 2, price = "1.20"), LineInput(sku = "cup", qty = 1, price = "3"))))
        val expensive = OrderFilter(lines = LineFilter(sku = "cup", priceFilter = GlBigDecimalFilter(gte = "3")))
        assertEquals(id, client.queries.findOrders(expensive)[0].id)
        assertNotNull(client.queries.orderLines(expensive)[0].lines[1].price)
        assertEquals(OrderState.PAID, client.mutations.updateOrder(OrderFilter(id = id), OrderPatch(state = OrderState.PAID))?.state)
    }

    @Test
    fun worksWithAnEntityNamedDocument() = io {
        val id = client.mutations.createDocument(DocumentInput(list = listOf("a"), map = "m"))
        assertEquals("m", client.queries.findDocuments(DocumentFilter(id = id, list = "a"))[0].map)
        assertNull(client.mutations.updateDocument(DocumentFilter(map = "none"), DocumentPatch(map = "x")))
        assertEquals(1L, client.mutations.deleteDocuments(DocumentFilter(id = id)).deleted)
        assertTrue(client.queries.findDocuments().isEmpty())
    }

    companion object {
        const val REF_1 = "65f100000000000000000101"
        const val REF_2 = "65f100000000000000000102"
        const val REF_3 = "65f100000000000000000103"
        const val SINCE = "2026-04-01T10:00:00Z"
        val AWKWARD = listOf("class", "query", "prefix", "update", "tag", "value", "key", "filter", "options", "result",
            "operators", "document", "variables", "adapter", "sort")
    }
}
