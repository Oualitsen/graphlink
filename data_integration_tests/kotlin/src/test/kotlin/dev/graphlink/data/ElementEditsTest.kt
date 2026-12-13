package dev.graphlink.data

import dev.graphlink.data.complex.adapters.GLMongoAdapter
import dev.graphlink.data.complex.client.GraphLinkDataClient
import dev.graphlink.data.complex.enums.OrderState
import dev.graphlink.data.complex.inputs.*
import kotlinx.coroutines.flow.firstOrNull
import kotlinx.coroutines.flow.toList
import org.bson.Document
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** Changing the elements of a list of embedded objects in place, against a real MongoDB. */
class ElementEditsTest {
    private val database = Mongo.database("graphlink_kotlin_element_edits")
    private val client = GraphLinkDataClient(GLMongoAdapter(database))
    private lateinit var id: String

    @BeforeEach
    fun seed() = io {
        database.drop()
        id = client.mutations.createOrder(
            OrderInput(
                customerId = "65f100000000000000000001", createdAt = "2026-01-01T10:00:00Z", state = OrderState.DRAFT,
                lines = listOf(line("A1", 1, "10.00"), line("B2", 5, "20.00"), line("A1", 3, "30.00"))))
    }

    private fun line(sku: String, qty: Int, price: String) = LineInput(sku = sku, qty = qty, price = price)

    private fun edit(filter: LineFilter, patch: LinePatch, state: OrderState? = null) =
        OrderPatch(state = state, linesUpdate = GlLineInputListRequiredUpdate(update = GlLineEdit(filter = filter, patch = patch)))

    private suspend fun update(patch: OrderPatch) = client.mutations.updateOrders(OrderFilter(id = id), patch)

    private suspend fun first(collection: String): Document =
        database.getCollection(collection, Document::class.java).find().firstOrNull()!!

    private suspend fun quantities() = first("orders").getList("lines", Document::class.java).map { it["qty"] }

    @Test
    fun changesOneMatchingElement() = io {
        assertEquals(1L, update(edit(LineFilter(sku = "B2"), LinePatch(qty = 9))).modified)
        assertEquals(listOf<Any?>(1, 9, 3), quantities())
    }

    @Test
    fun changesEveryMatchingElement() = io {
        update(edit(LineFilter(sku = "A1"), LinePatch(qty = 9)))
        assertEquals(listOf<Any?>(9, 5, 9), quantities())
    }

    @Test
    fun changesNothingWhenNoElementMatches() = io {
        val result = update(edit(LineFilter(sku = "ZZ"), LinePatch(qty = 9)))
        assertEquals(1, result.matched)
        assertEquals(0, result.modified)
        assertEquals(listOf<Any?>(1, 5, 3), quantities())
    }

    @Test
    fun changesEveryElement() = io {
        update(OrderPatch(linesUpdate = GlLineInputListRequiredUpdate(updateAll = LinePatch(qty = 7))))
        assertEquals(listOf<Any?>(7, 7, 7), quantities())
    }

    @Test
    fun changesTheParentAndItsElementsInOneWrite() = io {
        update(edit(LineFilter(sku = "B2"), LinePatch(qty = 2), OrderState.PAID))
        assertEquals(listOf<Any?>(1, 2, 3), quantities())
        assertEquals("PAID", first("orders")["state"])
    }

    @Test
    fun incrementsAnElement() = io {
        update(edit(LineFilter(sku = "B2"), LinePatch(priceUpdate = GlBigDecimalRequiredUpdate(inc = "1.50"))))
        val prices = first("orders").getList("lines", Document::class.java).map { it["price"].toString() }
        assertEquals(listOf("10.00", "21.50", "30.00"), prices)
    }

    @Test
    fun theElementFilterTakesOperatorsAndLogic() = io {
        update(edit(LineFilter(qtyFilter = GlIntFilter(gt = 2)), LinePatch(qty = 0)))
        assertEquals(listOf<Any?>(1, 0, 0), quantities())
        update(edit(LineFilter(or = listOf(LineFilter(sku = "B2"), LineFilter(qty = 1))), LinePatch(qty = 8)))
        assertEquals(listOf<Any?>(8, 8, 0), quantities())
    }

    @Test
    fun findAndModifyTakesAnElementEdit() = io {
        val order = client.mutations.updateOrder(OrderFilter(id = id), edit(LineFilter(sku = "B2"), LinePatch(qty = 6)))
        assertEquals(6, order!!.lines[1].qty)
    }

    @Test
    fun editsNestAndUseStoredNames() = io {
        val booking = client.mutations.createBooking(BookingInput(label = "a", ward = WardInput(code = "W1")))
        client.mutations.updateBookings(
            BookingFilter(id = booking),
            BookingPatch(
                stays = listOf(
                    StayInput(room = "r1", guests = listOf(GuestInput(name = "ann", age = 30), GuestInput(name = "bob", age = 40))),
                    StayInput(room = "r2", guests = listOf(GuestInput(name = "ann", age = 50))))))
        val rename = GlGuestEdit(filter = GuestFilter(name = "ann"), patch = GuestPatch(name = "amy", age = 31))
        client.mutations.updateBookings(
            BookingFilter(id = booking),
            BookingPatch(
                staysUpdate = GlStayInputListUpdate(
                    update = GlStayEdit(
                        filter = StayFilter(room = "r1"),
                        patch = StayPatch(guestsUpdate = GlGuestInputListUpdate(update = rename))))))
        val names = first("bookings").getList("stays", Document::class.java)
            .map { stay -> stay.getList("guests", Document::class.java).map { it["n"] } }
        assertEquals(listOf(listOf<Any?>("amy", "bob"), listOf<Any?>("ann")), names)
        val stays = first("bookings").getList("stays", Document::class.java)
        assertEquals(Document("n", "amy").append("age", 31), stays[0].getList("guests", Document::class.java)[0])
        assertEquals(Document("n", "bob").append("age", 40), stays[0].getList("guests", Document::class.java)[1])
        assertEquals(Document("n", "ann").append("age", 50), stays[1].getList("guests", Document::class.java)[0])
    }

    private suspend fun refused(message: String, patch: OrderPatch) {
        val error = runCatching { update(patch) }.exceptionOrNull()
        assertTrue(error is IllegalArgumentException && message in error.message!!, "$error")
        assertEquals(listOf<Any?>(1, 5, 3), quantities())
    }

    @Test
    fun anEmptyElementFilterIsRefused() = io {
        refused("element filter of 'lines' is empty", edit(LineFilter(), LinePatch(qty = 9)))
    }

    @Test
    fun anEmptyElementPatchIsRefused() = io {
        refused("element patch of 'lines' changes nothing", edit(LineFilter(sku = "A1"), LinePatch()))
    }

    @Test
    fun oneOperatorPerList() = io {
        val changed = GlLineEdit(filter = LineFilter(sku = "A1"), patch = LinePatch(qty = 9))
        refused("changes 'lines' twice",
            OrderPatch(linesUpdate = GlLineInputListRequiredUpdate(push = line("C3", 1, "1.00"), update = changed)))
        refused("changes 'lines' twice",
            OrderPatch(lines = listOf(line("C3", 1, "1.00")), linesUpdate = GlLineInputListRequiredUpdate(update = changed)))
    }

    @Test
    fun setOnInsertCannotChangeAnElement() = io {
        refused("setOnInsert cannot change an element",
            edit(LineFilter(sku = "A1"), LinePatch(qtyUpdate = GlIntRequiredUpdate(setOnInsert = 1))))
    }

    @Test
    fun anElementEditOnAnOptionalListSkipsADocumentWithoutIt() = io {
        val baskets = database.getCollection("baskets", Document::class.java)
        fun stored(sku: String, qty: Int) = Document("sku", sku).append("qty", qty)
        baskets.insertMany(listOf(
            Document("_id", 1).append("owner", "o").append("status", "NEW").append("lines", listOf(stored("A1", 1), stored("B2", 2))),
            Document("_id", 2).append("owner", "o").append("status", "NEW"),
            Document("_id", 3).append("owner", "o").append("status", "NEW").append("lines", null),
            Document("_id", 4).append("owner", "o").append("status", "NEW").append("lines", listOf(stored("A1", 3)))))
        suspend fun quantities() = baskets.find().toList().map { b -> b.getList("lines", Document::class.java)?.map { it["qty"] } }

        val all = client.mutations.updateBaskets(BasketFilter(owner = "o"),
            BasketPatch(status = "DONE", linesUpdate = GlLineInputListUpdate(updateAll = LinePatch(qty = 7))))
        assertEquals(2, all.matched)
        assertEquals(2, all.modified)
        assertEquals(listOf<List<Any?>?>(listOf(7, 7), null, null, listOf(7)), quantities())
        assertEquals(listOf("DONE", "NEW", "NEW", "DONE"), baskets.find().toList().map { it.getString("status") })

        val some = client.mutations.updateBaskets(BasketFilter(owner = "o"), BasketPatch(
            linesUpdate = GlLineInputListUpdate(update = GlLineEdit(filter = LineFilter(sku = "A1"), patch = LinePatch(qty = 1)))))
        assertEquals(2, some.matched)
        assertEquals(2, some.modified)
        assertEquals(listOf<List<Any?>?>(listOf(1, 7), null, null, listOf(1)), quantities())
    }

    @Test
    fun anUpsertRefusesAnElementEdit() = io {
        val error = runCatching {
            client.mutations.saveBaskets(BasketFilter(owner = "o"), BasketPatch(linesUpdate = GlLineInputListUpdate(updateAll = LinePatch(qty = 7))))
        }.exceptionOrNull()
        assertTrue(error is IllegalArgumentException && "saveBaskets: an element edit cannot be inserted; use an update for 'lines'" in error.message!!, "$error")
        assertEquals(0L, database.getCollection("baskets", Document::class.java).countDocuments())
    }
}
