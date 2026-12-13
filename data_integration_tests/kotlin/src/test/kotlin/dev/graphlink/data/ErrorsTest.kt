package dev.graphlink.data

import com.mongodb.MongoException
import com.mongodb.kotlin.client.coroutine.MongoClient
import dev.graphlink.data.complex.inputs.CounterInput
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
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** Every refusal and failure of the data layer is a GLDbException with a kind. */
class ErrorsTest {
    private val database = Mongo.database("graphlink_kotlin_errors")
    private val users = dev.graphlink.data.users.client.GraphLinkDataClient(dev.graphlink.data.users.adapters.GLMongoAdapter(database))
    private val complex = dev.graphlink.data.complex.client.GraphLinkDataClient(dev.graphlink.data.complex.adapters.GLMongoAdapter(database))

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
}
