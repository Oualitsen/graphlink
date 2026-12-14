package dev.graphlink.data

import dev.graphlink.data.aggregate.adapters.GLMongoAdapter
import dev.graphlink.data.aggregate.client.GraphLinkDataClient
import dev.graphlink.data.aggregate.enums.Channel
import dev.graphlink.data.aggregate.enums.GlByCustomerSortField
import dev.graphlink.data.aggregate.enums.GlSortDirection
import dev.graphlink.data.aggregate.inputs.ByCustomerFilter
import dev.graphlink.data.aggregate.inputs.GLByCustomerOptions
import dev.graphlink.data.aggregate.inputs.GLPartMonthOptions
import dev.graphlink.data.aggregate.inputs.GLTruncMonthOptions
import dev.graphlink.data.aggregate.inputs.GlFloatFilter
import dev.graphlink.data.aggregate.inputs.SaleFilter
import dev.graphlink.data.aggregate.inputs.SaleTimesPatch
import org.bson.Document
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.assertThrows
import java.time.Instant
import java.util.Date
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Aggregations (`@glGroupBy` / `@glAggregate`) against a real MongoDB. */
class AggregateTest {
    private val database = Mongo.database("graphlink_kotlin_aggregate")
    private val queries = GraphLinkDataClient(GLMongoAdapter(database)).queries

    private object Missing

    private fun sale(customer: Any?, channel: String, amount: Double, units: Int, placedAt: String, note: Any?,
                     city: String, billing: Any?): Document {
        val at = Instant.parse(placedAt)
        val document = Document("channel", channel).append("amount", amount).append("units", units)
            .append("placedAt", Date.from(at)).append("day", placedAt.substring(0, 10))
            .append("stamp", at.toEpochMilli()).append("seconds", at.epochSecond)
            .append("shipping", Document("city", city))
        if (customer !== Missing) document.append("customerId", customer)
        if (note !== Missing) document.append("note", note)
        if (billing !== Missing) document.append("billing", billing)
        return document
    }

    private fun seed() = io {
        database.getCollection("sales", Document::class.java).insertMany(listOf(
            sale("c1", "WEB", 10.0, 1, "2026-01-31T23:30:00Z", "a", "Paris", Document("city", "Lyon").append("zip", "69000")),
            sale("c1", "SHOP", 20.0, 2, "2026-02-10T12:00:00Z", "a", "Paris", null),
            sale("c1", "WEB", 30.0, 3, "2026-03-31T22:30:00Z", null, "Lyon", Missing),
            sale("c2", "WEB", 5.0, 1, "2026-03-15T08:15:00Z", Missing, "Paris", Document("city", "Nice")),
            sale(Missing, "SHOP", 100.0, 5, "2027-01-01T00:30:00Z", "b", "Lyon", Missing),
            sale(null, "WEB", 1.0, 1, "2026-06-15T12:00:00Z", "b", "Paris", Missing)))
    }

    @BeforeEach
    fun empty() = io { database.drop() }

    private fun <T> counted(rows: List<T>, key: (T) -> Any?, count: (T) -> Long) =
        rows.associate { key(it).toString() to count(it) }

    private fun expected(vararg pairs: Pair<Any, Int>) = pairs.associate { it.first.toString() to it.second.toLong() }

    @Test
    fun computesEveryFunctionPerCustomerWithANullGroupForMissingAndNullKeys() = io {
        seed()
        val rows = queries.byCustomer().associateBy { it.customerId.toString() }
        assertEquals(3, rows.size)
        val c1 = rows.getValue("c1")
        assertEquals(listOf(3L, 60.0, 20.0, 10.0, 30.0, 6L, 2L),
            listOf(c1.orders, c1.total, c1.average, c1.smallest, c1.largest, c1.units, c1.channels))
        assertEquals(8.1649658, c1.spreadPop!!, 1e-6)
        assertEquals(10.0, c1.spreadSamp!!, 1e-9)
        assertEquals("2026-03-31T22:30:00Z", c1.last)
        val c2 = rows.getValue("c2")
        assertEquals(1L, c2.orders)
        assertEquals(0.0, c2.spreadPop)
        assertNull(c2.spreadSamp)
        val none = rows.getValue("null")
        assertEquals(listOf(2L, 101.0, 50.5), listOf(none.orders, none.total, none.average))
    }

    @Test
    fun filtersBeforeAndAfterTheGroupingSortsSkipsAndLimits() = io {
        seed()
        val web = queries.byCustomer(SaleFilter(channel = Channel.WEB))
        assertEquals(expected("c1" to 2, "c2" to 1, "null" to 1), counted(web, { it.customerId }, { it.orders }))
        assertEquals(2, queries.byCustomer(having = ByCustomerFilter(totalFilter = GlFloatFilter(gt = 50.0))).size)
        assertEquals(1, queries.byCustomer(having = ByCustomerFilter(orders = 3)).size)

        val desc = GLByCustomerOptions().sort(GlByCustomerSortField.TOTAL, GlSortDirection.DESC)
        assertEquals(listOf(101.0, 60.0, 5.0), queries.byCustomer(options = desc).map { it.total })
        val page = GLByCustomerOptions().sort(GlByCustomerSortField.TOTAL, GlSortDirection.DESC).skip(1).limit(1)
        assertEquals(listOf(60.0), queries.byCustomer(options = page).map { it.total })
    }

    @Test
    fun groupsByAPathIntoAnEmbeddedObjectAndBySeveralKeys() = io {
        seed()
        assertEquals(expected("Paris/69000" to 1, "Paris/null" to 3, "Lyon/null" to 2),
            counted(queries.byCity(), { "${it.city}/${it.billingZip}" }, { it.orders }))
        assertEquals(expected("WEB/c1" to 2, "SHOP/c1" to 1, "WEB/c2" to 1, "SHOP/null" to 1, "WEB/null" to 1),
            counted(queries.byChannelAndCustomer(), { "${it.channel}/${it.customerId}" }, { it.orders }))
    }

    @Test
    fun countsAndCollectsWhatHasAValueWhetherMissingOrNull() = io {
        seed()
        val stats = queries.noteStats()
        assertEquals(listOf(4L, 2L), listOf(stats.withNote, stats.notes))
        assertEquals(listOf("a", "a", "b", "b"), stats.all.sorted())
        assertEquals(listOf("a", "b"), stats.distinct.sorted())
    }

    @Test
    fun keepsMissingAndNullValuesInOneGroup() = io {
        seed()
        assertEquals(expected("a" to 2, "b" to 2, "null" to 2), counted(queries.byNote(), { it.note }, { it.orders }))
    }

    @Test
    fun totalsOfEveryDocumentAreOneRow() = io {
        seed()
        val totals = queries.totals()
        assertEquals(listOf(6L, 166.0, 100.0), listOf(totals.orders, totals.total, totals.largest))
        assertEquals(166.0 / 6, totals.average!!, 1e-9)
        assertEquals(listOf("c1", "c2"), totals.customers.sorted())
    }

    @Test
    fun aSingleRowIsZerosEmptyListsAndNulls() = io {
        val totals = queries.totals()
        assertEquals(listOf(0L, 0.0), listOf(totals.orders, totals.total))
        assertNull(totals.average)
        assertNull(totals.largest)
        assertTrue(totals.customers.isEmpty())
        val stats = queries.noteStats()
        assertEquals(listOf(0L, 0L), listOf(stats.withNote, stats.notes))
        assertTrue(stats.all.isEmpty())
    }

    @Test
    fun groupedResultsAreEmptyLists() = io {
        assertTrue(queries.byCustomer().isEmpty())
        seed()
        assertTrue(queries.byCustomer(SaleFilter(customerId = "nobody")).isEmpty())
    }

    @Test
    fun truncatesToEveryUnitInUtc() = io {
        seed()
        assertEquals(expected("2026-01-01T00:00:00Z" to 5, "2027-01-01T00:00:00Z" to 1),
            counted(queries.truncYear(), { it.start }, { it.orders }))
        assertEquals(expected("2026-01-01T00:00:00Z" to 4, "2026-04-01T00:00:00Z" to 1, "2027-01-01T00:00:00Z" to 1),
            counted(queries.truncQuarter(), { it.start }, { it.orders }))
        assertEquals(expected("2026-01-01T00:00:00Z" to 1, "2026-02-01T00:00:00Z" to 1, "2026-03-01T00:00:00Z" to 2,
            "2026-06-01T00:00:00Z" to 1, "2027-01-01T00:00:00Z" to 1),
            counted(queries.truncMonth(), { it.start }, { it.orders }))
        assertEquals(expected("2026-01-26T00:00:00Z" to 1, "2026-02-09T00:00:00Z" to 1, "2026-03-30T00:00:00Z" to 1,
            "2026-03-09T00:00:00Z" to 1, "2026-06-15T00:00:00Z" to 1, "2026-12-28T00:00:00Z" to 1),
            counted(queries.truncWeek(), { it.start }, { it.orders }))
        assertEquals(6, queries.truncDay().size)
        assertEquals(6, queries.truncHour().size)
        assertEquals(6, queries.truncMinute().size)
    }

    @Test
    fun cutsThePartsOfADate() = io {
        seed()
        assertEquals(expected(2026 to 5, 2027 to 1), counted(queries.partYear(), { it.value }, { it.orders }))
        assertEquals(expected(2026 to 6), counted(queries.partIsoWeekYear(), { it.value }, { it.orders }))
        assertEquals(expected(5 to 1, 7 to 1, 14 to 1, 11 to 1, 25 to 1, 53 to 1), counted(queries.partIsoWeek(), { it.value }, { it.orders }))
        assertEquals(expected(1 to 5, 2 to 1), counted(queries.partQuarter(), { it.value }, { it.orders }))
        assertEquals(expected(1 to 2, 2 to 1, 3 to 2, 6 to 1), counted(queries.partMonth(), { it.value }, { it.orders }))
        assertEquals(expected(31 to 2, 10 to 1, 15 to 2, 1 to 1), counted(queries.partDayOfMonth(), { it.value }, { it.orders }))
        assertTrue(queries.partDayOfWeek().all { it.value in 1..7 })
        assertEquals(6, queries.partDayOfYear().size)
        assertEquals(expected(23 to 1, 12 to 2, 22 to 1, 8 to 1, 0 to 1), counted(queries.partHour(), { it.value }, { it.orders }))
    }

    @Test
    fun cutsADateAndALongThatHoldsMillisecondsOrSecondsWrittenBackAsStored() = io {
        seed()
        assertEquals(expected("2026-01-01" to 1, "2026-02-01" to 1, "2026-03-01" to 2, "2026-06-01" to 1, "2027-01-01" to 1),
            counted(queries.byDay(), { it.start }, { it.orders }))
        assertTrue(queries.byStamp().all { it.start % 86400000L == 0L })
        val bySeconds = queries.bySeconds()
        assertTrue(bySeconds.all { it.start % 86400L == 0L })
        assertEquals(setOf(1, 2, 3, 6), bySeconds.map { it.month }.toSet())
    }

    @Test
    fun cutsInTheTimeZoneOfTheOptions() = io {
        seed()
        val months = queries.truncMonth(options = GLTruncMonthOptions().timezone("Europe/Paris"))
        assertEquals(expected("2026-01-31T23:00:00Z" to 2, "2026-02-28T23:00:00Z" to 1, "2026-03-31T22:00:00Z" to 1,
            "2026-05-31T22:00:00Z" to 1, "2026-12-31T23:00:00Z" to 1), counted(months, { it.start }, { it.orders }))
        val parts = queries.partMonth(options = GLPartMonthOptions().timezone("Europe/Paris"))
        assertEquals(expected(2 to 2, 3 to 1, 4 to 1, 6 to 1, 1 to 1), counted(parts, { it.value }, { it.orders }))
        assertThrows<RuntimeException> { io { queries.truncMonth(options = GLTruncMonthOptions().timezone("Not/AZone")) } }
    }

    @Test
    fun aNumberScalarIsStoredInItsDeclaredType() = io {
        val sales = database.getCollection("sales", Document::class.java)
        sales.insertOne(sale("c1", "WEB", 10.0, 1, "2026-01-31T23:30:00Z", Missing, "Paris", Missing))
        GraphLinkDataClient(GLMongoAdapter(database)).mutations
            .retimeSales(SaleFilter(customerId = "c1"), SaleTimesPatch(stamp = 86400000L, seconds = 86400L))
        assertEquals(1L, sales.countDocuments(Document("stamp", Document("\$type", "long")).append("seconds", Document("\$type", "long"))))
    }

    @Test
    fun cutsADayFromAnEpochStoredAsInt32() = io {
        val sales = database.getCollection("sales", Document::class.java)
        sales.insertOne(sale("c1", "WEB", 10.0, 1, "1970-01-02T10:00:00Z", Missing, "Paris", Missing)
            .append("stamp", 122400000).append("seconds", 122400))
        assertEquals(1L, sales.countDocuments(Document("stamp", Document("\$type", "int")).append("seconds", Document("\$type", "int"))))
        assertEquals(listOf(86400000L), queries.byStamp().map { it.start })
        assertEquals(listOf(86400L to 1), queries.bySeconds().map { it.start to it.month })
    }
}
