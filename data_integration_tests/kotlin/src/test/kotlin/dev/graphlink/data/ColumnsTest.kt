package dev.graphlink.data

import com.mongodb.client.model.Filters
import dev.graphlink.data.complex.adapters.GLMongoAdapter
import dev.graphlink.data.complex.client.GraphLinkDataClient
import dev.graphlink.data.complex.enums.GlBookingSortField
import dev.graphlink.data.complex.enums.GlPopFrom
import dev.graphlink.data.complex.enums.GlSortDirection
import dev.graphlink.data.complex.inputs.*
import kotlinx.coroutines.flow.firstOrNull
import org.bson.Document
import org.bson.types.ObjectId
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Fields stored as columns (`@glField(storage: COLUMNS)`) against a real MongoDB. */
class ColumnsTest {
    private val database = Mongo.database("graphlink_kotlin_columns")
    private val client = GraphLinkDataClient(GLMongoAdapter(database))

    @BeforeEach
    fun clean() = io { database.drop() }

    private fun booking(label: String, code: String, floor: Int?, bed: Int?, nurse: NurseInput?) =
        BookingInput(label = label, ward = WardInput(code = code, floor = floor, bed = bed?.let { BedInput(number = it) }), nurse = nurse)

    private suspend fun stored(id: String): Document =
        database.getCollection("bookings", Document::class.java).find(Filters.eq("_id", ObjectId(id))).firstOrNull()!!

    private suspend fun found(id: String) = client.queries.findBookings(BookingFilter(id = id))[0]

    private suspend fun rooms(id: String) = found(id).stays!!.map { it.room }

    @Test
    fun insertWritesTheColumnsOfTheParent() = io {
        val document = stored(client.mutations.createBooking(booking("a", "W1", 2, 7, NurseInput(name = "Ann", shift = "night"))))
        assertEquals("W1", document["ward_c"])
        assertEquals(2, document["ward_floor"])
        assertEquals(7, document["ward_bed_number"])
        assertEquals("Ann", document["rn_name"])
        assertEquals("night", document["rn_shift"])
        assertFalse(document.containsKey("ward"))
        assertFalse(document.containsKey("nurse"))
    }

    @Test
    fun anAbsentOptionalObjectWritesNothing() = io {
        val id = client.mutations.createBooking(booking("a", "W1", null, null, null))
        val document = stored(id)
        assertTrue(document.keys.none { it.startsWith("rn_") })
        assertFalse(document.containsKey("ward_bed_number"))
        val read = found(id)
        assertNull(read.nurse)
        assertNull(read.ward.bed)
        assertEquals("W1", read.ward.code)
    }

    @Test
    fun readsTheColumnsBack() = io {
        val read = found(client.mutations.createBooking(booking("a", "W1", 2, 7, NurseInput(name = "Ann"))))
        assertEquals(2, read.ward.floor)
        assertEquals(7, read.ward.bed?.number)
        assertEquals("Ann", read.nurse?.name)
        assertNull(read.nurse?.shift)
    }

    @Test
    fun filtersOnTheColumns() = io {
        client.mutations.createBooking(booking("a", "W1", 2, 7, NurseInput(name = "Ann")))
        client.mutations.createBooking(booking("b", "W2", 3, 8, null))
        assertEquals(1, client.queries.findBookings(BookingFilter(ward = WardFilter(code = "W2"))).size)
        assertEquals("a", client.queries.findBookings(BookingFilter(nurse = NurseFilter(name = "Ann")))[0].label)
        assertEquals("b", client.queries.findBookings(BookingFilter(ward = WardFilter(bed = BedFilter(number = 8))))[0].label)
    }

    @Test
    fun patchesTheColumns() = io {
        val id = client.mutations.createBooking(booking("a", "W1", 2, 7, null))
        client.mutations.updateBookings(BookingFilter(id = id),
            BookingPatch(ward = WardPatch(floor = 5, bed = BedPatch(9)), nurse = NursePatch("Joy", shift = "day")))
        val document = stored(id)
        assertEquals(5, document["ward_floor"])
        assertEquals(9, document["ward_bed_number"])
        assertEquals("day", document["rn_shift"])
        assertEquals("W1", document["ward_c"])
    }

    @Test
    fun replacesTheColumns() = io {
        val id = client.mutations.createBooking(booking("a", "W1", 2, 7, NurseInput(name = "Ann", shift = "night")))
        client.mutations.replaceBookings(BookingFilter(id = id),
            BookingReplace(ward = WardInput(code = "W9"), nurse = NurseInput(name = "Joy")))
        val document = stored(id)
        assertEquals("W9", document["ward_c"])
        assertFalse(document.containsKey("ward_floor"))
        assertFalse(document.containsKey("ward_bed_number"))
        assertEquals("Joy", document["rn_name"])
        assertFalse(document.containsKey("rn_shift"))
        val read = found(id)
        assertNull(read.ward.bed)
        assertEquals("Joy", read.nurse?.name)
    }

    @Test
    fun unsetsTheColumns() = io {
        val id = client.mutations.createBooking(booking("a", "W1", 2, 7, NurseInput(name = "Ann", shift = "night")))
        client.mutations.updateBookings(BookingFilter(id = id), BookingPatch(nurseUpdate = GlNurseUpdate(unset = true)))
        val document = stored(id)
        assertFalse(document.containsKey("rn_name"))
        assertFalse(document.containsKey("rn_shift"))
        assertEquals("W1", document["ward_c"])
        assertNull(found(id).nurse)
    }

    @Test
    fun setsEmptiesAndUnsetsAListOfEmbeddedDocuments() = io {
        val id = client.mutations.createBooking(booking("a", "W1", 2, 7, null))
        client.mutations.replaceBookings(BookingFilter(id = id),
            BookingReplace(stays = listOf(StayInput(room = "1", nights = 2), StayInput(room = "2"))))
        assertEquals(2, found(id).stays?.size)
        client.mutations.replaceBookings(BookingFilter(id = id), BookingReplace(stays = emptyList()))
        assertEquals(0, found(id).stays?.size)
        assertTrue(stored(id).containsKey("stays"))
        client.mutations.updateBookings(BookingFilter(id = id), BookingPatch(staysUpdate = GlStayInputListUpdate(unset = true)))
        assertFalse(stored(id).containsKey("stays"))
        assertNull(found(id).stays)
    }

    @Test
    fun changesAListOfEmbeddedDocumentsElementByElement() = io {
        val id = client.mutations.createBooking(booking("a", "W1", 2, 7, null))
        val only = BookingFilter(id = id)
        val two = StayInput(room = "2")
        client.mutations.updateBookings(only, BookingPatch(staysUpdate = GlStayInputListUpdate(push = StayInput(room = "1", nights = 2))))
        client.mutations.updateBookings(only, BookingPatch(staysUpdate = GlStayInputListUpdate(pushAll = listOf(two, StayInput(room = "3", nights = 1)))))
        assertEquals(listOf("1", "2", "3"), rooms(id))
        client.mutations.updateBookings(only, BookingPatch(staysUpdate = GlStayInputListUpdate(pop = GlPopFrom.FIRST)))
        assertEquals(listOf("2", "3"), rooms(id))
        client.mutations.updateBookings(only, BookingPatch(staysUpdate = GlStayInputListUpdate(pull = StayFilter(nights = 1))))
        assertEquals(listOf("2"), rooms(id))
        client.mutations.updateBookings(only, BookingPatch(staysUpdate = GlStayInputListUpdate(pullAll = listOf(two))))
        assertEquals(0, rooms(id).size)
    }

    @Test
    fun sortsOnTheColumns() = io {
        client.mutations.createBooking(booking("a", "W2", 1, null, null))
        client.mutations.createBooking(booking("b", "W1", 1, null, null))
        val labels = client.queries.findBookings(null, GLFindBookingsOptions().sort(GlBookingSortField.WARD_CODE, GlSortDirection.ASC))
            .map { it.label }
        assertEquals(listOf("b", "a"), labels)
    }
}
