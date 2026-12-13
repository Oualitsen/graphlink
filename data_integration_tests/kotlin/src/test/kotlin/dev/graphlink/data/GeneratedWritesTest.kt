package dev.graphlink.data

import com.mongodb.client.model.Filters
import dev.graphlink.data.users.adapters.GLMongoAdapter
import dev.graphlink.data.users.client.GraphLinkDataClient
import dev.graphlink.data.users.enums.GlPopFrom
import dev.graphlink.data.users.enums.GlSortDirection
import dev.graphlink.data.users.enums.GlUserSortField
import dev.graphlink.data.users.enums.UserStatus
import dev.graphlink.data.users.inputs.AddressInput
import dev.graphlink.data.users.inputs.AddressPatch
import dev.graphlink.data.users.inputs.GLPopUserOptions
import dev.graphlink.data.users.inputs.GlDateTimeRequiredUpdate
import dev.graphlink.data.users.inputs.GlFloatFilter
import dev.graphlink.data.users.inputs.GlFloatUpdate
import dev.graphlink.data.users.inputs.GlStringFilter
import dev.graphlink.data.users.inputs.GlStringListRequiredUpdate
import dev.graphlink.data.users.inputs.GlStringUpdate
import dev.graphlink.data.users.inputs.UserFilter
import dev.graphlink.data.users.inputs.UserInput
import dev.graphlink.data.users.inputs.UserPatch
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

/** The writes of the generated Kotlin database client against a real MongoDB. */
class GeneratedWritesTest {
    private val database = Mongo.database("graphlink_kotlin_writes")
    private val client = GraphLinkDataClient(GLMongoAdapter(database))
    private val users = database.getCollection("users", Document::class.java)

    @BeforeEach
    fun seed() = io {
        database.drop()
        users.insertMany(Mongo.seed().getList("users", Document::class.java))
    }

    private fun named(name: String?) = UserFilter(name = name)

    private suspend fun stored(name: String): Document = users.find(Filters.eq("user_name", name)).firstOrNull()!!

    private fun input(name: String) = UserInput(name = name, status = UserStatus.TRIAL, tags = listOf("a"), createdAt = DATE)

    private fun refuses(block: suspend () -> Unit) {
        assertThrows<IllegalArgumentException> { runBlocking { block() } }
    }

    @Test
    fun createsOne() = io {
        val zed = UserInput(name = "zed", status = UserStatus.ACTIVE, tags = emptyList(), address = AddressInput(city = "Nice"), createdAt = DATE)
        val id = client.mutations.createUser(zed)
        val found = client.queries.findUser(UserFilter(id = id))!!
        assertEquals("zed", found.name)
        assertEquals("Nice", found.address?.city)
        val document = stored("zed")
        assertTrue(document["_id"] is ObjectId)
        assertTrue(document["createdAt"] is Date)
        assertFalse(document.containsKey("age"))
        assertFalse(document.get("address", Document::class.java).containsKey("zip"))
    }

    @Test
    fun createsMany() = io {
        val ids = client.mutations.createUsers(listOf(input("x"), input("y")))
        assertEquals("y", client.queries.findUser(UserFilter(id = ids[1]))?.name)
        assertEquals(emptyList(), client.mutations.createUsers(emptyList()))
        assertEquals(5L, client.queries.countUsers())
    }

    @Test
    fun updatesMany() = io {
        val result = client.mutations.banUsers(UserFilter(ageFilter = GlFloatFilter(gte = 18.0)), UserPatch(
            status = UserStatus.BANNED,
            ageUpdate = GlFloatUpdate(inc = 1.0),
            tagsUpdate = GlStringListRequiredUpdate(pushAll = listOf("x", "y")),
            createdAtUpdate = GlDateTimeRequiredUpdate(max = "2027-01-01T00:00:00Z"),
            address = AddressPatch(zip = "1000")))
        assertEquals(2L, result.matched)
        assertEquals(2L, result.modified)
        val bob = client.queries.findUser(named("bob"))!!
        assertEquals(26.0, bob.age)
        assertEquals(UserStatus.BANNED, bob.status)
        assertEquals(listOf("vip", "x", "y"), bob.tags)
        assertEquals("Paris", bob.address?.city)
        assertEquals("1000", bob.address?.zip)
        assertEquals("2027-01-01T00:00:00Z", bob.createdAt)
    }

    @Test
    fun removesFromListsAndUnsets() = io {
        client.mutations.banUsers(named("bob"), UserPatch(
            nameUpdate = GlStringUpdate(unset = true), tagsUpdate = GlStringListRequiredUpdate(pop = GlPopFrom.LAST)))
        val bob = client.queries.findUser(UserFilter(id = BOB))!!
        assertNull(bob.name)
        assertEquals(emptyList(), bob.tags)
    }

    @Test
    fun upserts() = io {
        val patch = UserPatch(status = UserStatus.TRIAL,
            createdAtUpdate = GlDateTimeRequiredUpdate(setOnInsert = DATE),
            tagsUpdate = GlStringListRequiredUpdate(setOnInsert = listOf("new")))
        val inserted = client.mutations.saveUser(named("zed"), patch)
        assertEquals(0L, inserted.matched)
        assertEquals("zed", client.queries.findUser(UserFilter(id = inserted.upsertedId))?.name)
        val matched = client.mutations.saveUser(named("zed"), patch)
        assertEquals(1L, matched.matched)
        assertNull(matched.upsertedId)
    }

    private fun members(type: Class<*>): Set<String> =
        type.declaredFields.filter { !it.isSynthetic && !java.lang.reflect.Modifier.isStatic(it.modifiers) }.map { it.name }.toSet()

    @Test
    fun refusesUnknownMembersInsteadOfDroppingTheirCondition() = io {
        val declared = members(dev.graphlink.data.users.types.User::class.java)
        val filter = members(UserFilter::class.java)
        val patch = members(UserPatch::class.java)
        for (member in filter) {
            assertTrue(member in listOf("and", "or", "not") || member in declared || member.removeSuffix("Filter") in declared, member)
        }
        for (member in patch) {
            assertTrue(member in declared || member.removeSuffix("Update") in declared, member)
        }
        for (typo in listOf("gtt", "nmae", "agee")) {
            assertFalse(typo in filter || typo in patch, typo)
        }
        assertFalse("ageFilter" in patch)
        assertEquals(3L, client.queries.countUsers())
    }

    @Test
    fun deletes() = io {
        assertEquals(1L, client.mutations.deleteUsers(named("joe")).deleted)
        assertEquals(2L, client.queries.countUsers())
    }

    @Test
    fun updatesAndReturnsOne() = io {
        assertEquals("robert", client.mutations.renameUser(UserFilter(id = BOB), UserPatch(name = "robert"))?.name)
        assertNull(client.mutations.renameUser(named("nobody"), UserPatch(name = "x")))
    }

    @Test
    fun popsOneInSortOrder() = io {
        val popped = client.mutations.popUser(UserFilter(ageFilter = GlFloatFilter(gt = 0.0)),
            GLPopUserOptions().sort(GlUserSortField.AGE, GlSortDirection.DESC))
        assertEquals("ann", popped?.name)
        assertEquals(2L, client.queries.countUsers())
    }

    @Test
    fun refusesToWriteWithoutAFilter() = io {
        refuses { client.mutations.deleteUsers(UserFilter()) }
        refuses { client.mutations.deleteUsers(UserFilter(name = null)) }
        refuses { client.mutations.deleteUsers(UserFilter(and = emptyList())) }
        refuses { client.mutations.deleteUsers(UserFilter(and = listOf(UserFilter()))) }
        refuses { client.mutations.deleteUsers(UserFilter(or = listOf(named("bob"), named(null)))) }
        assertEquals(3L, client.queries.countUsers())
    }

    @Test
    fun refusesToWriteWithAFilterThatMatchesEveryDocument() = io {
        val excludingNone = UserFilter(nameFilter = GlStringFilter(nin = emptyList()))
        val nothing = UserFilter(nameFilter = GlStringFilter(in_ = emptyList()))
        for (filter in listOf(
            excludingNone,
            UserFilter(and = listOf(excludingNone)),
            UserFilter(or = listOf(named("bob"), excludingNone)),
            UserFilter(not = nothing),
            UserFilter(not = UserFilter(or = emptyList())),
        )) {
            refuses { client.mutations.deleteUsers(filter) }
        }
        assertEquals(3L, client.queries.countUsers())
        assertEquals(3L, client.queries.countUsers(excludingNone))
    }

    @Test
    fun writesWhenAnotherConditionNarrowsTheFilter() = io {
        val nobody = UserFilter(not = named("bob"), nameFilter = GlStringFilter(in_ = emptyList()))
        assertEquals(0L, client.mutations.deleteUsers(nobody).deleted)
        assertEquals(0L, client.mutations.deleteUsers(UserFilter(not = UserFilter())).deleted)
        assertEquals(1L, client.mutations.deleteUsers(UserFilter(name = "bob", nameFilter = GlStringFilter(nin = emptyList()))).deleted)
        assertEquals(2L, client.queries.countUsers())
    }

    @Test
    fun refusesAPatchThatCannotBeApplied() = io {
        refuses { client.mutations.banUsers(named("bob"), UserPatch()) }
        refuses { client.mutations.banUsers(named("bob"), UserPatch(age = 1.0, ageUpdate = GlFloatUpdate(inc = 1.0))) }
        refuses { client.mutations.banUsers(named("bob"), UserPatch(ageUpdate = GlFloatUpdate(setOnInsert = 1.0))) }
        assertEquals(25.0, client.queries.findUser(named("bob"))?.age)
    }

    companion object {
        const val BOB = "65f100000000000000000001"
        const val DATE = "2026-04-01T10:00:00Z"
    }
}
