package dev.graphlink.data

import com.fasterxml.jackson.databind.ObjectMapper
import dev.graphlink.data.users.adapters.GLMongoAdapter
import dev.graphlink.data.users.client.GLDbBinder
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.runBlocking
import org.bson.Document
import org.junit.jupiter.api.DynamicTest
import org.junit.jupiter.api.TestFactory
import java.io.File
import java.math.BigDecimal
import kotlin.test.assertEquals
import kotlin.test.assertNotNull

class CommandContractTest {
    private val database = Mongo.database("graphlink_kotlin_command_contract")

    @Suppress("UNCHECKED_CAST")
    private val commands = (ObjectMapper().readValue(File("../cases/binder_cases.json"), Map::class.java)["commands"] as List<Map<String, Any?>>)

    @TestFactory
    fun expectedCommandsBehaveOnARealDatabase(): List<DynamicTest> =
        commands.map { c -> DynamicTest.dynamicTest(c["name"] as String) { runBlocking { run(c) } } }

    @TestFactory
    fun planAndVarsBindToTheCommand(): List<DynamicTest> =
        commands.map { c ->
            DynamicTest.dynamicTest(c["name"] as String) {
                @Suppress("UNCHECKED_CAST")
                val bound = GLDbBinder.bind(c["plan"] as Map<String, Any?>, c["vars"] as Map<String, Any?>)
                assertEquals(comparable(c["command"]), comparable(bound))
            }
        }

    @Suppress("UNCHECKED_CAST")
    private suspend fun run(c: Map<String, Any?>) {
        database.drop()
        val seed = Mongo.seed()
        for (collection in seed.keys) {
            database.getCollection(collection, Document::class.java).insertMany(seed.getList(collection, Document::class.java))
        }
        val adapter = GLMongoAdapter(database)
        if (c.containsKey("error")) {
            val failure = org.junit.jupiter.api.assertThrows<dev.graphlink.data.users.client.GLDbException> {
                runBlocking { adapter.execute(c["command"] as Map<String, Any?>) }
            }
            assertEquals(c["error"], failure.kind.name, c["name"] as String)
            return
        }
        val expected = c["result"] as Map<String, Any?>
        val actual = adapter.execute(c["command"] as Map<String, Any?>).toMutableMap()
        for (key in listOf("upsertedId", "insertedId")) {
            if (expected[key] == "*") {
                assertNotNull(actual[key], key)
                actual[key] = "*"
            }
        }
        assertEquals(comparable(expected), comparable(actual), c["name"] as String)
        val collection = (c["collection"] ?: "users") as String
        if (c.containsKey("after")) {
            val stored = adapter.execute(mapOf("find" to collection, "sort" to listOf(listOf("_id", 1))))["documents"]
            assertEquals(comparable(c["after"]), comparable(stored), c["name"] as String)
        }
        val types = ((c["types"] as Map<String, Any?>?)?.get(collection) as Map<String, Any?>?) ?: emptyMap()
        for ((path, type) in types) {
            val wrong = database.getCollection(collection, Document::class.java)
                .countDocuments(Document(path, Document("\$exists", true).append("\$not", Document("\$type", type))))
            assertEquals(0L, wrong, "$collection.$path is not of type $type")
        }
    }

    /** Numbers by value: the table says 2, the driver returns Int, Long or Double. */
    private fun comparable(value: Any?): Any? = when (value) {
        is Number -> BigDecimal(value.toString()).stripTrailingZeros()
        is List<*> -> value.map(::comparable)
        is Map<*, *> ->
            if (value.size == 1 && value.containsKey("\$numberLong")) comparable((value["\$numberLong"] as String).toLong())
            else value.entries.associate { it.key to comparable(it.value) }
        else -> value
    }
}
