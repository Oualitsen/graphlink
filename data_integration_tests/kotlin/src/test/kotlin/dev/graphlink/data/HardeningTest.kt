package dev.graphlink.data

import dev.graphlink.data.users.adapters.GLMongoAdapter
import dev.graphlink.data.users.client.GraphLinkDataClient
import dev.graphlink.data.users.enums.GlSortDirection
import dev.graphlink.data.users.enums.GlUserSortField
import dev.graphlink.data.users.enums.UserStatus
import dev.graphlink.data.users.inputs.AddressFilter
import dev.graphlink.data.users.inputs.GLFindUsersOptions
import dev.graphlink.data.users.inputs.GlDateTimeRequiredUpdate
import dev.graphlink.data.users.inputs.GlFloatFilter
import dev.graphlink.data.users.inputs.GlStringFilter
import dev.graphlink.data.users.inputs.GlStringListRequiredUpdate
import dev.graphlink.data.users.inputs.UserFilter
import dev.graphlink.data.users.inputs.UserInput
import dev.graphlink.data.users.inputs.UserPatch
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

/** Edge cases of reads and writes that the feature tests do not reach. */
class HardeningTest {
    private val database = Mongo.database("graphlink_kotlin_hardening")
    private val client = GraphLinkDataClient(GLMongoAdapter(database))
    private val users = database.getCollection("users", Document::class.java)

    @BeforeEach
    fun seed() = io {
        database.drop()
        users.insertMany(Mongo.seed().getList("users", Document::class.java))
    }

    private fun raw(name: Any?) = Document("user_name", name).append("status", "ACTIVE").append("tags", emptyList<String>())
        .append("createdAt", Date(0))

    private suspend fun names(filter: UserFilter?): List<String?> =
        client.queries.findUsers(filter, GLFindUsersOptions().sort(GlUserSortField.NAME, GlSortDirection.ASC)).map { it.name }

    private fun refuses(block: suspend () -> Unit): IllegalArgumentException =
        assertThrows<IllegalArgumentException> { runBlocking { block() } }

    private fun user(createdAt: String) = UserInput(name = "zed", status = UserStatus.TRIAL, tags = emptyList(), createdAt = createdAt)

    @Test
    fun aLimitOfZeroReturnsNoRow() = io {
        assertEquals(0, client.queries.findUsers(null, GLFindUsersOptions().limit(0)).size)
    }

    @Test
    fun aNegativeLimitOrSkipIsRefusedBeforeTheDatabase() {
        refuses { client.queries.findUsers(null, GLFindUsersOptions().limit(-1)) }
        refuses { client.queries.findUsers(null, GLFindUsersOptions().skip(-1)) }
    }

    @Test
    fun pagesSortedOnEqualValuesCoverEveryDocumentOnce() = io {
        database.drop()
        for (i in 0 until 50) users.insertOne(raw("u$i"))
        val seen = sortedSetOf<String>()
        for (page in 0 until 10) {
            client.queries.findUsers(null, GLFindUsersOptions().sort(GlUserSortField.STATUS, GlSortDirection.ASC)
                .skip(page * 5).limit(5)).forEach { seen.add(it.name!!) }
        }
        assertEquals(50, seen.size)
    }

    @Test
    fun sortsBySeveralFieldsInCallOrder() = io {
        users.insertOne(raw("bob").append("age", 99.0))
        val found = client.queries.findUsers(UserFilter(name = "bob"), GLFindUsersOptions()
            .sort(GlUserSortField.NAME, GlSortDirection.ASC).sort(GlUserSortField.AGE, GlSortDirection.DESC))
        assertEquals(listOf(99.0, 25.0), found.map { it.age })
    }

    @Test
    fun anEmptyEmbeddedFilterIsNoCondition() = io {
        assertEquals(listOf("ann", "bob", "joe"), names(UserFilter(address = AddressFilter())))
        refuses { client.mutations.deleteUsers(UserFilter(address = AddressFilter())) }
    }

    @Test
    fun anEmptyOperatorFilterIsNoCondition() = io {
        assertEquals(listOf("ann", "bob", "joe"), names(UserFilter(nameFilter = GlStringFilter())))
        refuses { client.mutations.deleteUsers(UserFilter(nameFilter = GlStringFilter())) }
    }

    @Test
    fun anEmptyStringIsAValueNotAMissingCondition() = io {
        users.insertOne(raw(""))
        assertEquals(listOf(""), names(UserFilter(name = "")))
        assertEquals(1L, client.mutations.deleteUsers(UserFilter(name = "")).deleted)
        assertEquals(3L, client.queries.countUsers())
    }

    @Test
    fun valuesThatLookLikeOperatorsAreCompared() = io {
        users.insertOne(raw("\$gt"))
        users.insertOne(raw("a.b"))
        assertEquals(listOf("\$gt"), names(UserFilter(name = "\$gt")))
        assertEquals(listOf("a.b"), names(UserFilter(nameFilter = GlStringFilter(in_ = listOf("a.b")))))
        client.mutations.banUsers(UserFilter(name = "\$gt"), UserPatch(name = "\$set"))
        assertEquals(listOf("\$set"), names(UserFilter(name = "\$set")))
    }

    @Test
    fun regexOptionsWithoutARegexAreRefusedBeforeTheDatabase() {
        refuses { names(UserFilter(nameFilter = GlStringFilter(regexOptions = "i"))) }
    }

    @Test
    fun readsAnExplicitNullLikeAMissingField() = io {
        users.insertOne(raw("nil").append("age", null).append("address", null))
        val nil = client.queries.findUser(UserFilter(name = "nil"))!!
        assertNull(nil.age)
        assertNull(nil.address)
    }

    @Test
    fun isNullAlsoFindsAnExplicitNull() = io {
        users.insertOne(raw("nil").append("age", null))
        assertTrue("nil" in names(UserFilter(ageFilter = GlFloatFilter(isNull = true))))
    }

    @Test
    fun ignoresFieldsTheSchemaDoesNotDeclare() = io {
        users.insertOne(raw("old").append("legacy", Document("x", 1)).append("address", Document("city", "Nice").append("street", "x")))
        assertEquals("Nice", client.queries.findUser(UserFilter(name = "old"))!!.address?.city)
    }

    @Test
    fun readsAFloatStoredAsAnInteger() = io {
        users.insertOne(raw("int").append("age", 30))
        users.insertOne(raw("long").append("age", 31L))
        assertEquals(30.0, client.queries.findUser(UserFilter(name = "int"))!!.age)
        assertEquals(31.0, client.queries.findUser(UserFilter(name = "long"))!!.age)
    }

    @Test
    fun aValueOfTheWrongTypeNamesTheField() {
        io { users.insertOne(raw(42)) }
        val error = assertThrows<RuntimeException> { runBlocking { client.queries.findUsers() } }
        assertTrue(error.message.orEmpty().contains("name"), error.toString())
    }

    @Test
    fun aMissingRequiredFieldNamesTheField() {
        io { users.insertOne(Document("user_name", "broken").append("tags", emptyList<String>()).append("createdAt", Date(0))) }
        val error = refuses { client.queries.findUser(UserFilter(name = "broken")) }
        assertTrue(error.message.orEmpty().contains("status"), error.message)
    }

    @Test
    fun anUnknownEnumValueNamesTheValue() {
        io { users.insertOne(raw("enum").append("status", "DELETED")) }
        val error = refuses { client.queries.findUser(UserFilter(name = "enum")) }
        assertTrue(error.message.orEmpty().contains("DELETED"), error.message)
    }

    @Test
    fun writesADateWithAnOffsetAsTheSameInstant() = io {
        val id = client.mutations.createUser(user("2026-04-01T12:00:00+02:00"))
        assertEquals("2026-04-01T10:00:00Z", client.queries.findUser(UserFilter(id = id))!!.createdAt)
    }

    @Test
    fun keepsTheMillisecondsOfADate() = io {
        val id = client.mutations.createUser(user("2026-04-01T10:00:00.123Z"))
        assertEquals("2026-04-01T10:00:00.123Z", client.queries.findUser(UserFilter(id = id))!!.createdAt)
    }

    @Test
    fun aDateBelowTheMillisecondIsRefusedNotTruncated() {
        refuses { client.mutations.createUser(user("2026-04-01T10:00:00.123456Z")) }
    }

    @Test
    fun aDateWithoutAnOffsetIsRefused() {
        refuses { client.mutations.createUser(user("2026-04-01T10:00:00")) }
        io { assertEquals(3L, client.queries.countUsers()) }
    }

    @Test
    fun aTextThatIsNoDateIsRefused() {
        refuses { client.mutations.createUser(user("yesterday")) }
        io { assertEquals(3L, client.queries.countUsers()) }
    }

    @Test
    fun readsADateBefore1970() = io {
        users.insertOne(raw("old").append("createdAt", Date.from(Instant.parse("1969-07-20T20:17:00Z"))))
        assertEquals("1969-07-20T20:17:00Z", client.queries.findUser(UserFilter(name = "old"))!!.createdAt)
    }

    @Test
    fun aMalformedIdIsRefused() {
        refuses { client.queries.findUser(UserFilter(id = "not-an-id")) }
    }

    @Test
    fun upsertsWithTheIdOfTheFilter() = io {
        val id = ObjectId().toHexString()
        val result = client.mutations.saveUser(UserFilter(id = id), UserPatch(name = "zed", status = UserStatus.TRIAL,
            createdAtUpdate = GlDateTimeRequiredUpdate(setOnInsert = "2026-04-01T10:00:00Z"),
            tagsUpdate = GlStringListRequiredUpdate(setOnInsert = listOf("new"))))
        assertEquals(id, result.upsertedId)
        assertEquals("zed", client.queries.findUser(UserFilter(id = id))!!.name)
    }

    @Test
    fun anUpsertThatInsertsADocumentItCannotReadBackIsRefused() {
        refuses { client.mutations.saveUser(UserFilter(name = "zed"), UserPatch(name = "zed")) }
        io { assertEquals(3L, client.queries.countUsers()) }
    }

    @Test
    fun aFailedBatchReportsTheIdsItWrote() = io {
        val complex = dev.graphlink.data.complex.client.GraphLinkDataClient(dev.graphlink.data.complex.adapters.GLMongoAdapter(database))
        val cup = dev.graphlink.data.complex.inputs.ProductInput(sku = "cup", title = "Cup", price = "1.00", stock = 1)
        val pen = dev.graphlink.data.complex.inputs.ProductInput(sku = "pen", title = "Pen", price = "1.00", stock = 1)
        val failed = assertThrows<dev.graphlink.data.complex.client.GLDbException> {
            runBlocking { complex.mutations.createProducts(listOf(pen, cup, cup)) }
        }
        assertEquals(listOf<Any?>("pen", "cup"), failed.written)
        assertEquals(2, complex.queries.findProducts().size)
    }

    @Test
    fun popReturnsNullWhenNothingMatches() = io {
        assertNull(client.mutations.popUser(UserFilter(name = "nobody")))
        assertEquals(3L, client.queries.countUsers())
    }

    @Test
    fun renamingToTheSameValueStillReturnsTheDocument() = io {
        val bob = client.mutations.renameUser(UserFilter(id = "65f100000000000000000001"), UserPatch(name = "bob"))
        assertNotNull(bob)
        assertEquals("bob", bob.name)
    }

    private suspend fun seedNames() {
        users.deleteMany(Document())
        users.insertMany(listOf(raw("bob"), raw("ann"), raw(null), Document("status", "ACTIVE").append("tags", emptyList<String>())
            .append("createdAt", java.util.Date(0))))
    }

    @Test
    fun isNullCombinesWithNe() = io {
        seedNames()
        assertEquals(listOf<String?>("ann"), names(UserFilter(nameFilter = GlStringFilter(ne = "bob", isNull = false))))
    }

    @Test
    fun isNullCombinesWithEq() = io {
        seedNames()
        assertEquals(emptyList<String?>(), names(UserFilter(nameFilter = GlStringFilter(eq = "bob", isNull = true))))
    }

    @Test
    fun anUpdateWithIsNullAndNeLeavesTheExcludedDocument() = io {
        seedNames()
        client.mutations.banUsers(UserFilter(nameFilter = GlStringFilter(ne = "bob", isNull = false)), UserPatch(status = UserStatus.BANNED))
        assertEquals(listOf<String?>("ann"), names(UserFilter(status = UserStatus.BANNED)))
    }
}
