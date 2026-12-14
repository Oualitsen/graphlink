package dev.graphlink.data

import dev.graphlink.data.nativew.adapters.GLMongoAdapter
import dev.graphlink.data.nativew.client.GLDbAdapter
import dev.graphlink.data.nativew.client.GraphLinkDataClient
import dev.graphlink.data.nativew.enums.JobStatus
import dev.graphlink.data.nativew.enums.OrderStatus
import dev.graphlink.data.nativew.enums.Priority
import dev.graphlink.data.nativew.inputs.ItemNoteInput
import dev.graphlink.data.nativew.inputs.OrderItemInput
import kotlinx.coroutines.flow.first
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

private const val AT = "2026-04-01T10:00:00Z"

/** Writes whose command is written in the schema (`@glData(native: ...)`), against a real MongoDB. */
class NativeWritesTest {
    private val database = Mongo.database("graphlink_kotlin_native_writes")
    private var sent = 0
    private val client = GraphLinkDataClient(object : GLDbAdapter {
        private val adapter = GLMongoAdapter(database)

        override suspend fun execute(command: Map<String, Any?>): Map<String, Any?> {
            sent++
            return adapter.execute(command)
        }
    })
    private val firstId = ObjectId()
    private val orders get() = database.getCollection("orders", Document::class.java)
    private val jobs get() = database.getCollection("jobs", Document::class.java)

    private fun date(instant: String) = Date.from(Instant.parse(instant))

    private fun order(id: ObjectId, status: String, createdAt: String) =
        Document("_id", id).append("status", status).append("total", 10.0).append("createdAt", date(createdAt))
            .append("items", listOf(
                Document("s", "a").append("qty", 1).append("addedAt", date(createdAt)),
                Document("s", "b").append("qty", 2).append("addedAt", date(createdAt))))

    @BeforeEach
    fun seed() = io {
        database.drop()
        orders.insertMany(listOf(
            order(firstId, "NEW", "2026-01-01T00:00:00Z"),
            order(ObjectId(), "NEW", "2026-02-01T00:00:00Z"),
            order(ObjectId(), "PAID", "2026-03-01T00:00:00Z")))
        jobs.insertMany(listOf(
            Document("status", "PENDING").append("rank", 2),
            Document("status", "PENDING").append("rank", 1).append("orderId", firstId.toHexString()),
            Document("status", "DONE").append("rank", 0)))
        sent = 0
    }

    private suspend fun stored(): Document = orders.find(Document("_id", firstId)).first()

    private suspend fun items(): List<Document> = stored().getList("items", Document::class.java)

    private suspend fun count(status: String) = orders.countDocuments(Document("status", status))

    private val id get() = firstId.toHexString()

    @Test
    fun updatesOne() = io {
        assertEquals(1L, client.mutations.markPaid(id, AT).modified)
        assertEquals("PAID", stored().getString("status"))
        assertEquals(date(AT), stored().getDate("paidAt"))
        assertEquals(2L, count("PAID"))
    }

    @Test
    fun updatesEveryMatchWithMulti() = io {
        assertEquals(2L, client.mutations.cancelAll(OrderStatus.NEW).matched)
        assertEquals(2L, count("CANCELLED"))
    }

    @Test
    fun editsAnElementOfAList() = io {
        client.mutations.setItemQty(id, "b", 9)
        assertEquals(listOf(1, 9), items().map { it.getInteger("qty") })
    }

    @Test
    fun pushesAnInputUnderItsStoredNames() = io {
        client.mutations.addItem(id, OrderItemInput("c", 3, AT, Priority.HIGH, ItemNoteInput("gift")))
        assertEquals(Document("s", "c").append("qty", 3).append("addedAt", date(AT)).append("priority", "HIGH")
            .append("note", Document("t", "gift")), items()[2])
        assertEquals("gift", client.queries.orderById(id)?.items?.get(2)?.note?.text)
    }

    @Test
    fun aDottedArgumentReadsARenamedInputField() = io {
        client.mutations.setFirstItem(id, OrderItemInput("z", 7, AT, null, ItemNoteInput("n")))
        assertEquals(Document("s", "z").append("qty", 7).append("addedAt", date(AT))
            .append("note", Document("t", "n")), items()[0])
        assertEquals("z", client.queries.orderById(id)?.items?.get(0)?.sku)
    }

    @Test
    fun pushesEveryInputOfAList() = io {
        client.mutations.addItems(id, listOf(OrderItemInput("c", 3, AT), OrderItemInput("d", 4, AT)))
        val items = items()
        assertEquals(4, items.size)
        assertEquals(Document("s", "d").append("qty", 4).append("addedAt", date(AT)), items[3])
    }

    @Test
    fun runsAPipelineAndUpserts() = io {
        assertNull(client.mutations.saveTotals(id, 25.0).upsertedId)
        assertEquals(25.0, stored().getDouble("total"))
        assertNotNull(stored().getDate("paidAt"))
        val missing = ObjectId().toHexString()
        assertEquals(missing, client.mutations.saveTotals(missing, 5.0).upsertedId)
        assertEquals(4L, orders.countDocuments())
    }

    @Test
    fun leavesWhatANullArgumentNames() = io {
        client.mutations.rename(id, null, OrderStatus.PAID)
        assertEquals(10.0, stored().getDouble("total"))
        assertEquals("PAID", stored().getString("status"))
    }

    @Test
    fun refusesAnUpdateLeftEmpty() = io {
        assertThrows<IllegalArgumentException> { io { client.mutations.rename(id, null, null) } }
        assertThrows<IllegalArgumentException> { io { client.mutations.recompute(id, null) } }
        assertEquals(0, sent)
    }

    @Test
    fun deletesOneOrEveryMatch() = io {
        assertEquals(1L, client.mutations.purgeOne(OrderStatus.NEW).deleted)
        assertEquals(1L, count("NEW"))
        assertEquals(2L, client.mutations.purgeBefore("2027-01-01T00:00:00Z").deleted)
    }

    @Test
    fun refusesAFilterLeftEmpty() = io {
        assertThrows<IllegalArgumentException> { io { client.mutations.purgeBefore(null) } }
        assertThrows<IllegalArgumentException> { io { client.mutations.cancelAll(null) } }
        assertEquals(0, sent)
        assertEquals(3L, orders.countDocuments())
    }

    @Test
    fun deletesEverythingWhenTheFieldAllowsAnEmptyFilter() = io {
        assertEquals(3L, client.mutations.wipe(null).deleted)
    }

    @Test
    fun returnsTheDocumentAfterTheChangeAndResolvesIt() = io {
        val claimed = client.mutations.claimNext("w1")!!
        assertEquals(1, claimed.rank)
        assertEquals(JobStatus.RUNNING, claimed.status)
        assertEquals("w1", claimed.worker)
        assertEquals(10.0, claimed.order?.total)
    }

    @Test
    fun returnsTheDocumentBeforeTheChange() = io {
        assertNull(client.mutations.peekNext("w1")?.worker)
        assertEquals("w1", client.mutations.peekNext("w2")?.worker)
    }

    @Test
    fun sortsByTheKeysInTheOrderTheyAreWritten() = io {
        assertEquals(listOf(1, 2, 0), client.queries.jobsByState().map { it.rank })
        assertEquals(1, client.mutations.reserveNext("w1")?.rank)
    }

    @Test
    fun removesAndReturnsTheDocument() = io {
        assertEquals(JobStatus.DONE, client.mutations.takeJob(JobStatus.DONE)?.status)
        assertNull(client.mutations.takeJob(JobStatus.DONE))
        assertEquals(2L, jobs.countDocuments())
    }

    @Test
    fun aLiteralNullInANativeSetClearsTheField() = io {
        val job = jobs.find(Document("rank", 1)).first()
        jobs.updateOne(Document("_id", job["_id"]), Document("\$set", Document("worker", "w1")))
        client.mutations.unassign((job["_id"] as ObjectId).toHexString(), JobStatus.DONE)
        val after = jobs.find(Document("_id", job["_id"])).first()
        assertEquals(true, after.containsKey("worker"))
        assertNull(after["worker"])
        assertEquals("DONE", after.getString("status"))
    }

    @Test
    fun aNumberLiteralOnAScalarStoredAsANumberIsStoredInItsDeclaredType() = io {
        val timers = database.getCollection("timers", Document::class.java)
        timers.insertOne(Document())
        client.mutations.resetDeadlines()
        assertEquals(1L, timers.countDocuments(Document("deadline", Document("\$type", "long"))))
        assertEquals(86400000L, (timers.find().first()["deadline"] as Number).toLong())
    }

    @Test
    fun aNativeDeleteWithALiteralNullDeletesOnlyTheMatchingDocuments() = io {
        orders.updateOne(Document("_id", firstId), Document("\$set", Document("paidAt", date(AT))))
        assertEquals(1L, client.mutations.purgeUnpaid(OrderStatus.NEW).deleted)
        assertEquals("NEW", stored().getString("status"))
        assertEquals(2L, orders.countDocuments())
    }

    @Test
    fun argumentsNamedLikeGeneratedCodeArePassedAsGivenByAWrite() = io {
        assertEquals(0L, client.mutations.docUpdate("nobody").matched)
        assertEquals(0L, client.mutations.docDelete("nobody").deleted)
        assertNull(client.mutations.docModify("nobody"))
        assertNotNull(client.mutations.docUpsert("nobody", "someone").upsertedId)
    }
}
