package dev.graphlink.data

import com.mongodb.client.model.Filters
import dev.graphlink.data.resolved.adapters.GLMongoAdapter
import dev.graphlink.data.resolved.client.GLDbContext
import dev.graphlink.data.resolved.client.GLResolveException
import dev.graphlink.data.resolved.client.GraphLinkDataClient
import dev.graphlink.data.resolved.enums.Mood
import dev.graphlink.data.resolved.enums.Region
import dev.graphlink.data.resolved.inputs.OrderFilter
import dev.graphlink.data.resolved.inputs.UserFilter
import dev.graphlink.data.resolved.inputs.UserInput
import dev.graphlink.data.resolved.inputs.UserPatch
import dev.graphlink.data.resolved.resolvers.OrderResolvers
import dev.graphlink.data.resolved.resolvers.UserResolvers
import dev.graphlink.data.resolved.resolvers.UserStatsKey
import dev.graphlink.data.resolved.types.Order
import dev.graphlink.data.resolved.types.Order_TotalUserUserId
import dev.graphlink.data.resolved.types.Stats
import dev.graphlink.data.resolved.types.Stats_Visits
import dev.graphlink.data.resolved.types.User
import dev.graphlink.data.resolved.types.User_Name
import kotlinx.coroutines.flow.firstOrNull
import kotlinx.coroutines.runBlocking
import org.bson.Document
import org.bson.types.ObjectId
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.assertThrows
import java.util.Date
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** `@glResolved` with hand-written resolvers against a real MongoDB. */
class ResolvedFieldsTest {
    private val database = Mongo.database("graphlink_kotlin_resolved")
    private val calls = mutableListOf<String>()
    private val users = Users()
    private val client = GraphLinkDataClient(GLMongoAdapter(database), users, Orders())
    private lateinit var ann: String
    private lateinit var bob: String
    private lateinit var joe: String

    @BeforeEach
    fun seed() = io {
        database.drop()
        ann = client.mutations.createUser(UserInput(name = "ann", region = Region.NORTH, nickname = "a"))
        bob = client.mutations.createUser(UserInput(name = "bob", region = Region.NORTH))
        joe = client.mutations.createUser(UserInput(name = "joe", region = Region.SOUTH, nickname = "a"))
        order(ann, 10)
        order(ann, 20)
        order(joe, 5)
        calls.clear()
    }

    private suspend fun order(user: String, total: Int) {
        database.getCollection("orders", Document::class.java)
            .insertOne(Document("userId", user).append("amount", total).append("createdAt", Date()))
    }

    /** Reads the orders through the client the context carries. */
    private inner class Users : UserResolvers {
        var withoutStats = false

        override suspend fun orders_TotalUserUserId(context: GLDbContext, keys: List<String>): Map<String, List<Order_TotalUserUserId>?> {
            calls.add("orders ${keys.size} ${context.selection.storePaths()}")
            return keys.associateWith { key ->
                context.client.queries.plainOrders(OrderFilter(userId = key))
                    .map { Order_TotalUserUserId(userId = key, total = it.total, user = User_Name(name = "owner of ${it.total}")) }
            }.filterValues { it.isNotEmpty() }
        }

        override suspend fun stats_Visits(context: GLDbContext, key: UserStatsKey): Stats_Visits? {
            calls.add("stats ${key.region} ${context.selection.paths()}")
            return if (withoutStats) null else Stats_Visits(visits = if (key.id == ann) 3 else 0)
        }

        override suspend fun password(context: GLDbContext, keys: List<String>): Map<String, String?> {
            calls.add("password ${keys.size}")
            return mapOf(ann to "secret")
        }

        override suspend fun mood(context: GLDbContext, keys: List<String>): Map<String, Mood?> {
            calls.add("mood $keys")
            return mapOf("a" to Mood.GOOD)
        }

        override suspend fun rank(context: GLDbContext, keys: List<Region>): Map<Region, Int> {
            calls.add("rank $keys")
            return keys.associateWith { if (it == Region.NORTH) 1 else 2 }
        }

        override suspend fun orders(context: GLDbContext, keys: List<String>): Map<String, List<Order>?> {
            calls.add("all orders")
            return emptyMap()
        }

        override suspend fun stats(context: GLDbContext, key: UserStatsKey): Stats? {
            calls.add("all stats")
            return Stats(visits = 1)
        }
    }

    private inner class Orders : OrderResolvers {
        override suspend fun user(context: GLDbContext, keys: List<String>): Map<String, User?> {
            calls.add("user ${keys.size}")
            return emptyMap()
        }
    }

    @Test
    fun resolvesOnlyWhatIsSelectedInOneCall() = io {
        val found = client.queries.userOrders()
        assertEquals(listOf("orders 3 [userId, amount]"), calls)
        val first = found.single { it.id == ann }
        assertEquals(2, first.orders!!.size)
        assertEquals("owner of 10", first.orders!![0].user?.name)
        assertTrue(found.single { it.id == bob }.orders!!.isEmpty())
    }

    @Test
    fun callsNothingWhenNothingResolvedIsSelected() = io {
        assertEquals(3, client.queries.userNames().size)
        assertTrue(calls.isEmpty())
    }

    @Test
    fun callsOncePerKeyWithoutBatching() = io {
        assertEquals(3, client.queries.userStats().single { it.name == "ann" }.stats.visits)
        assertEquals(listOf("stats NORTH [visits]", "stats NORTH [visits]", "stats SOUTH [visits]"), calls)
    }

    @Test
    fun failsWhenANonNullFieldHasNoValue() {
        users.withoutStats = true
        assertThrows<GLResolveException> { runBlocking { client.queries.userStats() } }
    }

    @Test
    fun sharesKeysAndSkipsNullOnes() = io {
        val found = client.queries.userMoods()
        assertEquals(listOf("password 3", "mood [a]", "rank [NORTH, SOUTH]"), calls)
        for (user in found) {
            assertEquals(if (user.id == ann) "secret" else null, user.password)
            assertEquals(if (user.id == bob) null else Mood.GOOD, user.mood)
            assertEquals(if (user.id == joe) 2 else 1, user.rank)
        }
    }

    @Test
    fun doesNotAskForNoDocuments() = io {
        assertTrue(client.queries.userOrders(UserFilter(name = "nobody")).isEmpty())
        assertNull(client.queries.findUser(UserFilter(name = "nobody")))
        assertTrue(calls.isEmpty())
    }

    @Test
    fun resolvesAWholeEntityAndTheDocumentOfAWrite() = io {
        val user: User = client.queries.findUser(UserFilter(name = "ann"))!!
        assertEquals("secret", user.password)
        assertTrue(user.orders!!.isEmpty())
        calls.clear()
        assertEquals("anna", client.mutations.renameUser(UserFilter(id = ann), UserPatch(name = "anna"))?.name)
        assertFalse(calls.isEmpty())
    }

    @Test
    fun neverStoresAResolvedField() = io {
        val user = client.queries.findUser(UserFilter(id = ann))!!
        assertFalse(user.toStore().containsKey("password"))
        assertFalse(user.toStore().containsKey("orders"))
        val stored = database.getCollection("users", Document::class.java).find(Filters.eq("_id", ObjectId(ann))).firstOrNull()!!
        assertEquals("ann", stored["user_name"])
    }
}
