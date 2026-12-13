package dev.graphlink.data

import dev.graphlink.data.aggregate.adapters.GLMongoAdapter
import dev.graphlink.data.aggregate.client.GraphLinkDataClient
import dev.graphlink.data.aggregate.enums.GlByCustomerSortField
import dev.graphlink.data.aggregate.enums.GlSortDirection
import dev.graphlink.data.aggregate.inputs.ByCustomerFilter
import dev.graphlink.data.aggregate.inputs.GLByCustomerOptions
import dev.graphlink.data.aggregate.inputs.GLPartHourOptions
import dev.graphlink.data.aggregate.inputs.GLTruncMonthOptions
import dev.graphlink.data.aggregate.inputs.GlFloatFilter
import dev.graphlink.data.aggregate.inputs.GlLongFilter
import dev.graphlink.data.aggregate.types.ByCustomer
import kotlinx.coroutines.runBlocking
import org.bson.Document
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.assertThrows
import java.time.Instant
import java.util.Date
import kotlin.test.assertEquals
import kotlin.test.assertNull

/** Edge cases of declared aggregations that the feature tests do not reach. */
class AggregateHardeningTest {
    private val database = Mongo.database("graphlink_kotlin_aggregate_hardening")
    private val queries = GraphLinkDataClient(GLMongoAdapter(database)).queries
    private val sales = database.getCollection("sales", Document::class.java)

    @BeforeEach
    fun empty() = io { database.drop() }

    private fun sale(customer: String?, amount: Any?, units: Any?, placedAt: String): Document {
        val at = Instant.parse(placedAt)
        return Document("customerId", customer).append("channel", "WEB").append("amount", amount).append("units", units)
            .append("placedAt", Date.from(at)).append("day", placedAt.substring(0, 10))
            .append("stamp", at.toEpochMilli()).append("seconds", at.epochSecond)
            .append("shipping", Document("city", "Paris"))
    }

    private suspend fun insert(vararg documents: Document) {
        sales.insertMany(documents.toList())
    }

    private suspend fun threeCustomers() = insert(sale("c1", 10.0, 1, "2026-01-10T10:00:00Z"), sale("c1", 20.0, 1, "2026-01-11T10:00:00Z"),
        sale("c2", 5.0, 1, "2026-01-12T10:00:00Z"), sale("c3", 100.0, 1, "2026-01-13T10:00:00Z"))

    private suspend fun fiftyCustomers() {
        for (i in 0 until 50) insert(sale("c$i", 1.0, 1, "2026-01-10T10:00:00Z"))
    }

    private fun customers(rows: List<ByCustomer>) = rows.map { it.customerId }

    private fun refuses(block: suspend () -> Unit) = assertThrows<IllegalArgumentException> { runBlocking { block() } }

    @Test
    fun aLimitOfZeroReturnsNoRow() = io {
        threeCustomers()
        assertEquals(0, queries.byCustomer(null, null, GLByCustomerOptions().limit(0)).size)
    }

    @Test
    fun aNegativeLimitOrSkipIsRefusedBeforeTheDatabase() {
        io { threeCustomers() }
        refuses { queries.byCustomer(null, null, GLByCustomerOptions().limit(-1)) }
        refuses { queries.byCustomer(null, null, GLByCustomerOptions().skip(-1)) }
    }

    @Test
    fun pagesWithoutASortCoverEveryGroupOnce() = io {
        fiftyCustomers()
        val seen = sortedSetOf<String>()
        for (page in 0 until 10) seen.addAll(customers(queries.byCustomer(null, null, GLByCustomerOptions().skip(page * 5).limit(5))).filterNotNull())
        assertEquals(50, seen.size)
    }

    @Test
    fun pagesSortedOnEqualValuesCoverEveryGroupOnce() = io {
        fiftyCustomers()
        val seen = sortedSetOf<String>()
        for (page in 0 until 10) seen.addAll(customers(queries.byCustomer(null, null, GLByCustomerOptions()
            .sort(GlByCustomerSortField.ORDERS, GlSortDirection.DESC).skip(page * 5).limit(5))).filterNotNull())
        assertEquals(50, seen.size)
    }

    @Test
    fun combinesHavingConditions() = io {
        threeCustomers()
        val twoOrders = ByCustomerFilter(orders = 2L)
        val big = ByCustomerFilter(totalFilter = GlFloatFilter(gt = 50.0))
        val byName = GLByCustomerOptions().sort(GlByCustomerSortField.CUSTOMER_ID, GlSortDirection.ASC)
        assertEquals(listOf("c1", "c3"), customers(queries.byCustomer(null, ByCustomerFilter(or = listOf(twoOrders, big)), byName)))
        assertEquals(listOf("c2", "c3"), customers(queries.byCustomer(null, ByCustomerFilter(not = twoOrders), byName)))
        assertEquals(listOf("c1", "c2", "c3"), customers(queries.byCustomer(null, ByCustomerFilter(), byName)))
        assertEquals(listOf("c1", "c2", "c3"), customers(queries.byCustomer(null, ByCustomerFilter(ordersFilter = GlLongFilter()), byName)))
    }

    @Test
    fun readsAmountsStoredAsIntegers() = io {
        insert(sale("c1", 10, 1, "2026-01-10T10:00:00Z"), sale("c1", 20L, 1, "2026-01-11T10:00:00Z"))
        val c1 = queries.byCustomer().single()
        assertEquals(listOf(30.0, 10.0, 20.0, 15.0), listOf(c1.total, c1.smallest, c1.largest, c1.average))
    }

    @Test
    fun sumsAnIntegerFieldStoredWithMixedNumberTypes() = io {
        insert(sale("c1", 1.0, 1, "2026-01-10T10:00:00Z"), sale("c1", 1.0, 2.0, "2026-01-11T10:00:00Z"),
            sale("c1", 1.0, 3L, "2026-01-12T10:00:00Z"))
        assertEquals(6L, queries.byCustomer().single().units)
    }

    @Test
    fun sumsBeyondTheIntRange() = io {
        insert(sale("c1", 1.0, Int.MAX_VALUE, "2026-01-10T10:00:00Z"), sale("c1", 1.0, Int.MAX_VALUE, "2026-01-11T10:00:00Z"))
        assertEquals(2L * Int.MAX_VALUE, queries.byCustomer().single().units)
    }

    @Test
    fun totalsOverMissingAmountsAreZeroAndNull() = io {
        insert(Document("customerId", "c1").append("channel", "WEB").append("units", 1)
            .append("placedAt", Date(0)).append("shipping", Document("city", "Paris")))
        val totals = queries.totals()
        assertEquals(1L, totals.orders)
        assertEquals(0.0, totals.total)
        assertNull(totals.average)
        assertNull(totals.largest)
    }

    @Test
    fun acceptsAFixedOffsetAsTheTimeZone() = io {
        insert(sale("c1", 1.0, 1, "2026-01-31T23:30:00Z"))
        assertEquals("2026-01-31T18:30:00Z", queries.truncMonth(null, GLTruncMonthOptions().timezone("+05:30")).single().start)
        assertEquals(5, queries.partHour(null, GLPartHourOptions().timezone("+05:30")).single().value)
    }

    @Test
    fun keepsTheStartOfAMonthAcrossADaylightSavingChange() = io {
        insert(sale("c1", 1.0, 1, "2026-03-31T10:00:00Z"), sale("c1", 1.0, 1, "2026-11-02T10:00:00Z"))
        val starts = queries.truncMonth(null, GLTruncMonthOptions().timezone("America/New_York")).map { it.start }.sorted()
        assertEquals(listOf("2026-03-01T05:00:00Z", "2026-11-01T04:00:00Z"), starts)
    }

    @Test
    fun anEmptyTimeZoneIsRefusedBeforeTheDatabase() {
        io { insert(sale("c1", 1.0, 1, "2026-01-31T23:30:00Z")) }
        refuses { queries.truncMonth(null, GLTruncMonthOptions().timezone("")) }
    }
}
