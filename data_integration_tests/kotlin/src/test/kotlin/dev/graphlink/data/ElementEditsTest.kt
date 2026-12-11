package dev.graphlink.data

import dev.graphlink.data.complex.adapters.GLMongoAdapter
import dev.graphlink.data.complex.client.GraphLinkDataClient
import dev.graphlink.data.complex.enums.OrderState
import dev.graphlink.data.complex.inputs.*
import kotlinx.coroutines.flow.firstOrNull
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
    fun changesEveryMatchingElement() = io {
        update(edit(LineFilter(sku = "A1"), LinePatch(qty = 9)))
        assertEquals(listOf<Any?>(9, 5, 9), quantities())
    }

    @Test
    fun changesNothingWhenNoElementMatches() = io {
        val result = update(edit(LineFilter(sku = "ZZ"), LinePatch(qty = 9)))
        assertEquals(1, result.matched)
        assertEquals(0, result.modified)
    }

    @Test
    fun changesEveryElement() = io {
        update(OrderPatch(linesUpdate = GlLineInputListRequiredUpdate(updateAll = LinePatch(qty = 7))))
        assertEquals(listOf<Any?>(7, 7, 7), quantities())
    }

    @Test
    fun changesTheParentAndIncrementsAnElementInOneWrite() = io {
        update(edit(LineFilter(sku = "B2"), LinePatch(priceUpdate = GlBigDecimalRequiredUpdate(inc = "1.50")), OrderState.PAID))
        val order = first("orders")
        assertEquals("PAID", order["state"])
        assertEquals("21.50", order.getList("lines", Document::class.java)[1]["price"].toString())
    }

    @Test
    fun theElementFilterTakesOperatorsAndLogic() = io {
        update(edit(LineFilter(or = listOf(LineFilter(sku = "B2"), LineFilter(qtyFilter = GlIntFilter(gt = 2)))), LinePatch(qty = 0)))
        assertEquals(listOf<Any?>(1, 0, 0), quantities())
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
        val rename = GlGuestEdit(filter = GuestFilter(name = "ann"), patch = GuestPatch(name = "amy"))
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
    }

    private suspend fun refused(message: String, patch: OrderPatch) {
        val error = runCatching { update(patch) }.exceptionOrNull()
        assertTrue(error is IllegalArgumentException && message in error.message!!, "$error")
    }

    @Test
    fun refusesWhatWouldChangeNothingOrTooMuch() = io {
        val changed = GlLineEdit(filter = LineFilter(sku = "A1"), patch = LinePatch(qty = 9))
        refused("element filter of 'lines' is empty", edit(LineFilter(), LinePatch(qty = 9)))
        refused("element patch of 'lines' changes nothing", edit(LineFilter(sku = "A1"), LinePatch()))
        refused("changes 'lines' twice",
            OrderPatch(linesUpdate = GlLineInputListRequiredUpdate(push = line("C3", 1, "1.00"), update = changed)))
        refused("setOnInsert cannot change an element",
            edit(LineFilter(sku = "A1"), LinePatch(qtyUpdate = GlIntRequiredUpdate(setOnInsert = 1))))
        assertEquals(listOf<Any?>(1, 5, 3), quantities())
    }
}
