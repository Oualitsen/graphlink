package dev.graphlink.data

import dev.graphlink.data.nativeq.adapters.GLMongoAdapter
import dev.graphlink.data.nativeq.client.GraphLinkDataClient
import dev.graphlink.data.nativeq.client.GLDbErrorKind
import dev.graphlink.data.nativeq.client.GLDbException
import dev.graphlink.data.nativeq.enums.OrderStatus
import kotlinx.coroutines.runBlocking
import org.bson.Document
import org.bson.types.ObjectId
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.assertThrows
import java.time.Instant
import java.util.Date
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Operations whose command is written in the schema (`@glData(native: ...)`), against a real MongoDB. */
class NativeQueriesTest {
    private val database = Mongo.database("graphlink_kotlin_native")
    private val client = GraphLinkDataClient(GLMongoAdapter(database))
    private val first = ObjectId()

    private fun order(id: ObjectId, customer: String, status: String, amount: Double, paidAt: String?) =
        Document("_id", id).append("customerId", customer).append("status", status).append("amount", amount)
            .append("paidAt", paidAt?.let { Date.from(Instant.parse(it)) })

    @BeforeEach
    fun seed() = io {
        database.drop()
        database.getCollection("orders", Document::class.java).insertMany(listOf(
            order(first, "c1", "PAID", 10.0, "2026-01-10T00:00:00Z"),
            order(ObjectId(), "c1", "PAID", 30.0, "2026-03-10T00:00:00Z"),
            order(ObjectId(), "c1", "NEW", 5.0, null),
            order(ObjectId(), "c2", "SHIPPED", 7.0, "2026-02-10T00:00:00Z")))
    }

    @Test
    fun findsWithArgumentsAndDropsAnEmptySlot() = io {
        assertEquals(listOf(30.0, 10.0), client.queries.paidSince("c1", "2026-01-01T00:00:00Z").map { it.total })
        assertEquals(listOf(30.0), client.queries.paidSince("c1", "2026-02-01T00:00:00Z").map { it.total })
        assertEquals(3, client.queries.paidSince("c1", null).size)
    }

    @Test
    fun decodesAProjectedObjectType() = io {
        assertEquals(listOf(7.0), client.queries.orderSummaries("c2").map { it.total })
    }

    @Test
    fun aggregatesFromAFile() = io {
        val revenue = client.queries.revenueByCustomer("2026-01-01T00:00:00Z")
        assertEquals(2, revenue.size)
        assertEquals("c1", revenue[0].customerId)
        assertEquals(40.0, revenue[0].total)
        assertEquals(2, revenue[0].orders)
        assertEquals(1, client.queries.revenueByCustomer("2026-03-01T00:00:00Z").size)
    }

    @Test
    fun distinctReturnsEnums() = io {
        assertEquals(setOf(OrderStatus.NEW, OrderStatus.PAID, OrderStatus.SHIPPED), client.queries.usedStatuses().toSet())
    }

    @Test
    fun counts() = io {
        assertEquals(3, client.queries.paidCount("2026-01-01T00:00:00Z"))
        assertEquals(1, client.queries.paidCount("2026-03-01T00:00:00Z"))
    }

    @Test
    fun anIdArgumentIsAnObjectId() = io {
        assertEquals(10.0, client.queries.orderById(first.toHexString())?.total)
        assertNull(client.queries.orderById(ObjectId().toHexString()))
    }

    @Test
    fun aSingleResultThrowsWhenThereAreMany() = io {
        assertThrows<dev.graphlink.data.nativeq.client.GLDbException> { runBlocking { client.queries.anyOrderOf("c1") } }
        assertNotNull(client.queries.anyOrderOf("c2"))
    }

    @Test
    fun enumArgumentsAndNullFilters() = io {
        assertEquals(2, client.queries.ordersWithStatus(OrderStatus.PAID).size)
        assertEquals(4, client.queries.ordersWithStatus(null).size)
    }

    @Test
    fun anEmptyPipelineStageIsDropped() = io {
        assertEquals(3, client.queries.paidOrNew(listOf(OrderStatus.PAID, OrderStatus.NEW)).size)
        assertEquals(4, client.queries.paidOrNew(null).size)
    }

    @Test
    fun aLiteralNullInANativeFilterIsKept() = io {
        assertEquals(listOf(5.0), client.queries.unpaidOf("c1").map { it.total })
        assertEquals(listOf(5.0), client.queries.unpaid().map { it.total })
    }

    @Test
    fun aNativeDateLiteralInMillisecondsRuns() = io {
        assertEquals(listOf(7.0, 30.0), client.queries.paidFromFebruary().map { it.total }.sorted())
    }

    @Test
    fun aDistinctValueOfTheWrongTypeIsDecode() = io {
        val cases = listOf(Triple("usedCustomers", "customerId", 5), Triple("usedCustomers", "customerId", null), Triple("usedStatuses", "status", 5))
        for ((query, field, bad) in cases) {
            val id = ObjectId()
            database.getCollection("orders", Document::class.java).insertOne(order(id, "c9", "PAID", 1.0, null).append(field, bad))
            val error = assertThrows<GLDbException> {
                if (query == "usedCustomers") client.queries.usedCustomers() else client.queries.usedStatuses()
            }
            assertEquals(GLDbErrorKind.DECODE, error.kind)
            assertTrue(error.message!!.contains(query), error.message)
            database.getCollection("orders", Document::class.java).deleteOne(Document("_id", id))
        }
    }

    @Test
    fun aNativeCommandHoldsAnIntegerLiteralBeyond32Bits() = io {
        assertEquals(4, client.queries.smallOrderCount())
    }

    @Test
    fun argumentsNamedLikeGeneratedCodeArePassedAsGiven() = io {
        assertEquals(3, client.queries.ordersOfCustomer("c1").size)
        assertEquals(3, client.queries.countOfCustomer("c1"))
        assertEquals(4, client.queries.ordersMatching("c1", "c2", "zz"))
        assertEquals(3, client.queries.docList("c1").size)
        assertEquals(3, client.queries.docFound("c1").size)
        assertNotNull(client.queries.docOne("c1"))
        assertEquals(3, client.queries.docCount("c1"))
        assertEquals(listOf("c1"), client.queries.docDistinct("c1"))
        assertEquals(2, client.queries.docAggregate("c1").size)
    }
}
