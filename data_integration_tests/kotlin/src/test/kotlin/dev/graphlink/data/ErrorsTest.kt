package dev.graphlink.data

import com.mongodb.MongoException
import com.mongodb.kotlin.client.coroutine.MongoClient
import dev.graphlink.data.complex.enums.OrderState
import dev.graphlink.data.complex.inputs.CounterInput
import dev.graphlink.data.complex.inputs.GlLineEdit
import dev.graphlink.data.complex.inputs.GlLineInputListRequiredUpdate
import dev.graphlink.data.complex.inputs.LineFilter
import dev.graphlink.data.complex.inputs.LineInput
import dev.graphlink.data.complex.inputs.LinePatch
import dev.graphlink.data.complex.inputs.OrderFilter
import dev.graphlink.data.complex.inputs.OrderInput
import dev.graphlink.data.complex.inputs.OrderPatch
import dev.graphlink.data.users.client.GLDbErrorKind
import dev.graphlink.data.users.client.GLDbException
import dev.graphlink.data.users.client.GLStore
import dev.graphlink.data.users.inputs.UserFilter
import dev.graphlink.data.users.inputs.UserPatch
import kotlinx.coroutines.runBlocking
import org.bson.Document
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.assertThrows
import java.math.BigInteger
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** Every refusal and failure of the data layer is a GLDbException with a kind. */
class ErrorsTest {
    private val database = Mongo.database("graphlink_kotlin_errors")
    private val users = dev.graphlink.data.users.client.GraphLinkDataClient(dev.graphlink.data.users.adapters.GLMongoAdapter(database))
    private val complex = dev.graphlink.data.complex.client.GraphLinkDataClient(dev.graphlink.data.complex.adapters.GLMongoAdapter(database))
    private val natives = dev.graphlink.data.nativew.client.GraphLinkDataClient(dev.graphlink.data.nativew.adapters.GLMongoAdapter(database))

    @BeforeEach
    fun empty() = io { database.drop() }

    @Test
    fun aDuplicateKeyIsDuplicateKeyWithTheDriverErrorAsCause() = io {
        complex.mutations.createCounter(CounterInput(id = 1, hits = 1L))
        val error = assertThrows<dev.graphlink.data.complex.client.GLDbException> {
            runBlocking { complex.mutations.createCounter(CounterInput(id = 1, hits = 2L)) }
        }
        assertEquals(dev.graphlink.data.complex.client.GLDbErrorKind.DUPLICATE_KEY, error.kind)
        assertTrue(error.cause is MongoException)
    }

    @Test
    fun aRefusedArgumentIsInvalidArgument() {
        val emptied = assertThrows<GLDbException> { runBlocking { users.mutations.banUsers(UserFilter(), UserPatch(name = "x")) } }
        assertEquals(GLDbErrorKind.INVALID_ARGUMENT, emptied.kind)
        assertEquals(GLDbErrorKind.INVALID_ARGUMENT, assertThrows<GLDbException> { GLStore.oid("not an id") }.kind)
    }

    @Test
    fun anUndecodableStoredDocumentIsDecode() = io {
        database.getCollection("users", Document::class.java)
            .insertOne(Document("user_name", "x").append("tags", emptyList<String>()).append("createdAt", "2026-01-01T00:00:00Z"))
        val error = assertThrows<GLDbException> { runBlocking { users.queries.findUsers(null) } }
        assertEquals(GLDbErrorKind.DECODE, error.kind)
        assertEquals(GLDbErrorKind.DECODE, assertThrows<GLDbException> { GLStore.readOid("not a tag") }.kind)
    }

    @Test
    fun aFailureOfTheDatabaseIsDatabaseWithTheDriverErrorAsCause() {
        val unreachable = MongoClient.create("mongodb://127.0.0.1:1/?serverSelectionTimeoutMS=200&connectTimeoutMS=200")
        try {
            val client = dev.graphlink.data.users.client.GraphLinkDataClient(
                dev.graphlink.data.users.adapters.GLMongoAdapter(unreachable.getDatabase("x")))
            val error = assertThrows<GLDbException> { runBlocking { client.queries.findUsers(null) } }
            assertEquals(GLDbErrorKind.DATABASE, error.kind)
            assertTrue(error.cause is MongoException)
        } finally {
            unreachable.close()
        }
    }

    @Test
    fun everyRefusalIsAGLDbException() = io {
        val emptyFilter = assertThrows<dev.graphlink.data.nativew.client.GLDbException> { runBlocking { natives.mutations.purgeBefore(null) } }
        assertEquals(dev.graphlink.data.nativew.client.GLDbErrorKind.INVALID_ARGUMENT, emptyFilter.kind)

        val id = complex.mutations.createOrder(
            OrderInput(
                customerId = "65f100000000000000000001", createdAt = "2026-01-01T10:00:00Z", state = OrderState.DRAFT,
                lines = listOf(LineInput(sku = "A1", qty = 1, price = "10.00"))))
        val emptyElementPatch = OrderPatch(
            linesUpdate = GlLineInputListRequiredUpdate(update = GlLineEdit(filter = LineFilter(sku = "A1"), patch = LinePatch())))
        val emptyPatch = assertThrows<dev.graphlink.data.complex.client.GLDbException> {
            runBlocking { complex.mutations.updateOrders(OrderFilter(id = id), emptyElementPatch) }
        }
        assertEquals(dev.graphlink.data.complex.client.GLDbErrorKind.INVALID_ARGUMENT, emptyPatch.kind)

        database.getCollection("users", Document::class.java).insertMany(listOf(Document(), Document()))
        val twoResults = assertThrows<GLDbException> { runBlocking { users.queries.findUser(UserFilter()) } }
        assertEquals(GLDbErrorKind.DECODE, twoResults.kind)
    }

    @Test
    fun aLongBeyond64BitsIsRefused() {
        val beyond = BigInteger.ONE.shiftLeft(63)
        assertEquals(GLDbErrorKind.INVALID_ARGUMENT, assertThrows<GLDbException> { GLStore.wide(beyond) }.kind)
        assertEquals(GLDbErrorKind.INVALID_ARGUMENT, assertThrows<GLDbException> { GLStore.wide(beyond.negate() - BigInteger.ONE) }.kind)
    }

    @Test
    fun aFailedNativeWriteIsDatabase() = io {
        database.getCollection("counters", Document::class.java).insertOne(Document("_id", 1).append("hits", "many"))
        val error = assertThrows<dev.graphlink.data.complex.client.GLDbException> { runBlocking { complex.mutations.incCounterHitsLiteral(1) } }
        assertEquals(dev.graphlink.data.complex.client.GLDbErrorKind.DATABASE, error.kind)
        assertTrue(error.cause is MongoException)
    }

    @Test
    fun aDecimalBeyond34DigitsIsRefused() {
        for (value in listOf("1.0000000000000000000000000000000000001", "12345678901234567890123456789012345", "1e7000", "1e-7000")) {
            assertEquals(GLDbErrorKind.INVALID_ARGUMENT, assertThrows<GLDbException> { GLStore.decimal(value) }.kind)
        }
        assertEquals(1, GLStore.decimal("1.000000000000000000000000000000000")?.size)
    }

    @Test
    fun aDateWithALowercaseTOrZIsRefused() {
        for (value in listOf("2026-01-01t10:00:00Z", "2026-01-01T10:00:00z")) {
            val error = assertThrows<GLDbException> { GLStore.date(value) }
            assertEquals(GLDbErrorKind.INVALID_ARGUMENT, error.kind)
            assertTrue(error.message.orEmpty().contains("T and Z"))
        }
    }

    @Test
    fun aMalformedTagSentToTheAdapterIsAnInvalidArgument() = io {
        val command = mapOf("find" to "x", "filter" to mapOf("at" to mapOf("\$glDate" to mapOf("x" to 1))))
        val error = assertThrows<GLDbException> { runBlocking { dev.graphlink.data.users.adapters.GLMongoAdapter(database).execute(command) } }
        assertEquals(GLDbErrorKind.INVALID_ARGUMENT, error.kind)
    }

    private suspend fun seedTaken() {
        val collection = database.getCollection("users", Document::class.java)
        collection.createIndex(Document("user_name", 1), com.mongodb.client.model.IndexOptions().unique(true))
        fun base(name: String) = Document("user_name", name).append("status", "ACTIVE").append("tags", emptyList<String>())
            .append("createdAt", java.util.Date(0))
        collection.insertMany(listOf(base("ann"), base("bob").append("age", "old")))
    }

    @Test
    fun aDuplicateKeyOnAnUpdateIsDuplicateKey() = io {
        seedTaken()
        val error = assertThrows<GLDbException> {
            runBlocking { users.mutations.banUsers(UserFilter(name = "ann"), UserPatch(name = "bob")) }
        }
        assertEquals(GLDbErrorKind.DUPLICATE_KEY, error.kind)
    }

    @Test
    fun aDuplicateKeyOnFindOneAndUpdateIsDuplicateKey() = io {
        seedTaken()
        val error = assertThrows<GLDbException> {
            runBlocking { users.mutations.renameUser(UserFilter(name = "ann"), UserPatch(name = "bob")) }
        }
        assertEquals(GLDbErrorKind.DUPLICATE_KEY, error.kind)
    }

    @Test
    fun aRefusedFindOneAndUpdateThrows() = io {
        seedTaken()
        val error = assertThrows<GLDbException> {
            runBlocking {
                users.mutations.renameUser(UserFilter(name = "bob"), UserPatch(ageUpdate = dev.graphlink.data.users.inputs.GlFloatUpdate(inc = 1.0)))
            }
        }
        assertEquals(GLDbErrorKind.DATABASE, error.kind)
    }

    @Test
    fun aRefusedCountIsDatabase() = io {
        val error = assertThrows<GLDbException> {
            runBlocking { users.queries.countUsers(UserFilter(nameFilter = dev.graphlink.data.users.inputs.GlStringFilter(regex = "("))) }
        }
        assertEquals(GLDbErrorKind.DATABASE, error.kind)
    }

    @Test
    fun aRefusedNativeDistinctIsDatabase() = io {
        val client = dev.graphlink.data.nativeq.client.GraphLinkDataClient(dev.graphlink.data.nativeq.adapters.GLMongoAdapter(database))
        val error = assertThrows<dev.graphlink.data.nativeq.client.GLDbException> { runBlocking { client.queries.customersLike("(") } }
        assertEquals(dev.graphlink.data.nativeq.client.GLDbErrorKind.DATABASE, error.kind)
    }

    @Test
    fun aRefusedFindIsDatabase() = io {
        val error = assertThrows<GLDbException> {
            runBlocking { users.queries.findUsers(UserFilter(nameFilter = dev.graphlink.data.users.inputs.GlStringFilter(regex = "("))) }
        }
        assertEquals(GLDbErrorKind.DATABASE, error.kind)
    }
}
