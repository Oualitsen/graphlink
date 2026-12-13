package dev.graphlink.data

import dev.graphlink.data.users.adapters.GLMongoAdapter
import dev.graphlink.data.users.client.GraphLinkDataClient
import dev.graphlink.data.users.enums.GlSortDirection
import dev.graphlink.data.users.enums.GlUserSortField
import dev.graphlink.data.users.enums.UserStatus
import dev.graphlink.data.users.inputs.AddressFilter
import dev.graphlink.data.users.inputs.GLFindUserOptions
import dev.graphlink.data.users.inputs.GLFindUsersOptions
import dev.graphlink.data.users.inputs.GlFloatFilter
import dev.graphlink.data.users.inputs.GlStringFilter
import dev.graphlink.data.users.inputs.GlStringListFilter
import dev.graphlink.data.users.inputs.GlUserStatusFilter
import dev.graphlink.data.users.inputs.GlidFilter
import dev.graphlink.data.users.inputs.UserFilter
import kotlinx.coroutines.runBlocking
import org.bson.Document
import org.junit.jupiter.api.BeforeAll
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.TestInstance
import org.junit.jupiter.api.assertThrows
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** The generated Kotlin database client against a real MongoDB. */
@TestInstance(TestInstance.Lifecycle.PER_CLASS)
class GeneratedClientTest {
    private val database = Mongo.database("graphlink_kotlin_client")
    private val client = GraphLinkDataClient(GLMongoAdapter(database))

    @BeforeAll
    fun seed() = runBlocking {
        database.drop()
        database.getCollection("users", Document::class.java).insertMany(Mongo.seed().getList("users", Document::class.java))
        Unit
    }

    private suspend fun names(filter: UserFilter?): List<String?> =
        client.queries.findUsers(filter, GLFindUsersOptions().sort(GlUserSortField.NAME, GlSortDirection.ASC)).map { it.name }

    @Test
    fun findsEverythingDecoded() = io {
        val users = client.queries.findUsers()
        assertEquals(3, users.size)
        val bob = users.single { it.id == BOB }
        assertEquals("bob", bob.name)
        assertEquals(UserStatus.ACTIVE, bob.status)
        assertEquals("Paris", bob.address?.city)
        assertEquals("2026-01-01T10:00:00Z", bob.createdAt)
    }

    @Test
    fun filtersByEqualityAndId() = io {
        assertEquals(listOf("ann"), names(UserFilter(name = "ann")))
        assertEquals(listOf("bob"), names(UserFilter(id = BOB)))
        assertEquals(listOf("ann", "joe"), names(UserFilter(idFilter = GlidFilter(ne = BOB))))
    }

    @Test
    fun filtersWithOperators() = io {
        assertEquals(listOf("bob"), names(UserFilter(
            statusFilter = GlUserStatusFilter(in_ = listOf(UserStatus.ACTIVE, UserStatus.TRIAL)),
            ageFilter = GlFloatFilter(gte = 18.0, lt = 30.0))))
        assertEquals(listOf("bob"), names(UserFilter(age = 25.0, ageFilter = GlFloatFilter(gt = 10.0))))
        assertEquals(listOf("ann"), names(UserFilter(nameFilter = GlStringFilter(regex = "^an"))))
        assertEquals(emptyList(), names(UserFilter(statusFilter = GlUserStatusFilter(in_ = emptyList()))))
    }

    @Test
    fun filtersListsAndEmbeddedDocuments() = io {
        assertEquals(listOf("bob"), names(UserFilter(tags = "vip")))
        assertEquals(listOf("ann"), names(UserFilter(tagsFilter = GlStringListFilter(size = 0))))
        assertEquals(listOf("ann"), names(UserFilter(address = AddressFilter(city = "Lyon"))))
    }

    @Test
    fun combinesFilters() = io {
        val vip = UserFilter(tags = "vip")
        val inLyon = UserFilter(address = AddressFilter(city = "Lyon"))
        assertEquals(listOf("ann", "bob"), names(UserFilter(or = listOf(vip, inLyon))))
        assertEquals(listOf("joe"), names(UserFilter(not = UserFilter(or = listOf(vip, inLyon)))))
        assertEquals(emptyList(), names(UserFilter(and = listOf(vip, inLyon))))
        assertEquals(emptyList(), names(UserFilter(or = emptyList())))
    }

    @Test
    fun pages() = io {
        val page = client.queries.findUsers(null,
            GLFindUsersOptions().sort(GlUserSortField.CREATED_AT, GlSortDirection.DESC).limit(1).skip(1))
        assertEquals(listOf("ann"), page.map { it.name })
    }

    @Test
    fun findsOne() = io {
        assertEquals("bob", client.queries.findUser(UserFilter(name = "bob"))?.name)
        assertNull(client.queries.findUser(UserFilter(name = "nobody")))
        assertThrows<dev.graphlink.data.users.client.GLDbException> { runBlocking { client.queries.findUser(UserFilter()) } }
        assertEquals("joe", client.queries.findUser(UserFilter(), GLFindUserOptions().sort(GlUserSortField.AGE, GlSortDirection.ASC))?.name)
    }

    @Test
    fun countsAndChecks() = io {
        assertEquals(3L, client.queries.countUsers())
        assertEquals(1L, client.queries.countUsers(UserFilter(status = UserStatus.BANNED)))
        assertTrue(client.queries.hasUser(UserFilter(name = "bob")))
    }

    @Test
    fun fetchesOnlyTheSelection() = io {
        assertEquals("bob", client.queries.userNames(UserFilter(id = BOB))[0].name)
    }

    companion object {
        const val BOB = "65f100000000000000000001"
    }
}
