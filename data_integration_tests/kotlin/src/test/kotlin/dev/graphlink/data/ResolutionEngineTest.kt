package dev.graphlink.data

import dev.graphlink.data.engine.adapters.GLMongoAdapter
import dev.graphlink.data.engine.client.GLDbAdapter
import dev.graphlink.data.engine.client.GLDbContext
import dev.graphlink.data.engine.client.GLDbErrorKind
import dev.graphlink.data.engine.client.GLDbException
import dev.graphlink.data.engine.client.GLResolveException
import dev.graphlink.data.engine.client.GraphLinkDataClient
import dev.graphlink.data.engine.inputs.EmployeeFilter
import dev.graphlink.data.engine.inputs.GlidFilter
import dev.graphlink.data.engine.inputs.ItemFilter
import dev.graphlink.data.engine.inputs.OrderFilter
import dev.graphlink.data.engine.inputs.UserFilter
import dev.graphlink.data.engine.inputs.UserPatch
import dev.graphlink.data.engine.resolvers.EmployeeResolvers
import dev.graphlink.data.engine.resolvers.ItemResolvers
import dev.graphlink.data.engine.resolvers.OrderResolvers
import dev.graphlink.data.engine.types.EmployeeRow
import dev.graphlink.data.engine.types.ItemRow
import dev.graphlink.data.engine.types.OrderRow
import kotlinx.coroutines.runBlocking
import org.bson.Document
import org.bson.types.ObjectId
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.assertThrows
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** One engine for generated and hand-written resolvers, level by level, against a real MongoDB. */
class ResolutionEngineTest {
    private val database = Mongo.database("graphlink_kotlin_engine")
    private val commands = mutableListOf<Any?>()
    private val calls = mutableListOf<String>()
    private var throughClient = false
    private val client = GraphLinkDataClient(recording(GLMongoAdapter(database)), Orders(), Items(), Employees())
    private lateinit var ann: String

    private fun recording(adapter: GLDbAdapter) = object : GLDbAdapter {
        override suspend fun execute(command: Map<String, Any?>): Map<String, Any?> {
            commands.add(command["find"] ?: command["findOneAndUpdate"])
            return adapter.execute(command)
        }
    }

    @BeforeEach
    fun seed() = io {
        database.drop()
        ann = insert("users", Document("user_name", "ann"))
        insert("users", Document("user_name", "bob"))
        for ((total, sku) in listOf(10 to "apple", 20 to "pear")) {
            val order = insert("orders", Document("user_id", ann).append("total", total))
            insert("items", Document("orderId", order).append("sku", sku))
        }
        insert("profiles", Document("userId", ann).append("bio", "hi"))
    }

    private suspend fun insert(collection: String, document: Document): String {
        database.getCollection(collection, Document::class.java).insertOne(document)
        return document.getObjectId("_id").toHexString()
    }

    private inner class Orders : OrderResolvers {
        override suspend fun items(context: GLDbContext, keys: List<String>): Map<String, List<ItemRow>> {
            calls.add("items ${keys.size}")
            val filter = ItemFilter(orderIdFilter = GlidFilter(in_ = keys))
            if (throughClient) context.client.queries.findItems(filter)
            return context.rows.findItems(filter).groupBy { it.orderId }
        }
    }

    private inner class Items : ItemResolvers {
        override suspend fun order(context: GLDbContext, keys: List<String>): Map<String, OrderRow?> {
            val filter = OrderFilter(idFilter = GlidFilter(in_ = keys))
            if (throughClient) context.client.queries.findOrders(filter)
            return context.rows.findOrders(filter).associateBy { it.id }
        }
    }

    /** Reads through the client on purpose: the recursion ends with the hierarchy. */
    private inner class Employees : EmployeeResolvers {
        override suspend fun reports(context: GLDbContext, keys: List<String>): Map<String, List<EmployeeRow>> =
            context.client.queries.findEmployees(EmployeeFilter(managerIdFilter = GlidFilter(in_ = keys)))
                .map { EmployeeRow(id = it.id, name = it.name, managerId = it.managerId) }
                .groupBy { it.managerId!! }
    }

    @Test
    fun runsOneReadPerFieldAndLevel() = io {
        val users = client.queries.userOrders()
        assertEquals(listOf<Any?>("users", "orders", "items"), commands)
        assertEquals(listOf("items 2"), calls)
        assertEquals("apple", users[0].orders!![0].items!![0].sku)
        assertTrue(users[1].orders!!.isEmpty())
    }

    @Test
    fun goesAsDeepAsTheOperationSelects() = io {
        val first = client.queries.userDeep()[0]
        assertEquals(listOf<Any?>("users", "orders", "users", "orders"), commands)
        assertEquals(2, first.orders!![0].user!!.orders!!.size)
    }

    @Test
    fun doesNotResolveWhatIsNotSelected() = io {
        assertEquals(2, client.queries.orderTotals().size)
        assertEquals(listOf<Any?>("orders"), commands)
    }

    @Test
    fun sendsNoReadForNoDocuments() = io {
        assertTrue(client.queries.findUsers(UserFilter(name = "nobody")).isEmpty())
        assertEquals(listOf<Any?>("users"), commands)
    }

    @Test
    fun failsOnASecondValueForASingleField() {
        io {
            val users = client.queries.userProfiles()
            assertEquals("hi", users[0].profile?.bio)
            assertNull(users[1].profile)
            insert("profiles", Document("userId", ann).append("bio", "again"))
        }
        val error = assertThrows<GLResolveException> { runBlocking { client.queries.userProfiles() } }
        assertTrue(error.message!!.contains("User.profile has more than one value for $ann"), error.message)
    }

    @Test
    fun resolvesTheDocumentOfAWrite() = io {
        val renamed = client.mutations.renameUser(UserFilter(id = ann), UserPatch(name = "anna"))
        assertEquals(2, renamed!!.orders!!.size)
    }

    @Test
    fun readsRowsWithoutResolving() = io {
        assertEquals(2, client.rows.findOrders().size)
        assertEquals(listOf<Any?>("orders"), commands)
        assertTrue(calls.isEmpty())
    }

    @Test
    fun failsOnAResolverThatLoopsThroughTheClient() {
        io { assertEquals("ann", client.queries.findOrders()[0].user?.name) }
        throughClient = true
        val error = assertThrows<GLResolveException> { runBlocking { client.queries.findItems() } }
        assertTrue(error.message!!.contains("resolves back into itself"), error.message)
        assertTrue(error.message!!.contains("Read with context.rows"), error.message)
    }

    @Test
    fun letsARecursionThatEndsGoThrough() = io {
        val boss = insert("employees", Document("name", "boss"))
        val lead = insert("employees", Document("name", "lead").append("managerId", boss))
        insert("employees", Document("name", "dev").append("managerId", lead))
        val found = client.queries.findEmployees(EmployeeFilter(name = "boss"))
        assertEquals("lead", found[0].reports!![0].name)
    }

    @Test
    fun aStoredKeyOfTheWrongTypeIsDecode() = io {
        for (stored in listOf<Any>(ObjectId(ann), 5, Document("a", 1), listOf(1))) {
            database.getCollection("orders", Document::class.java).deleteMany(Document())
            database.getCollection("orders", Document::class.java).insertOne(Document("user_id", stored).append("total", 1))
            val error = assertThrows<GLDbException> { client.queries.orderUsers() }
            assertEquals(GLDbErrorKind.DECODE, error.kind)
            assertTrue(error.message!!.contains("userId"), error.message)
        }
    }
}
