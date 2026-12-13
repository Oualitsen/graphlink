package dev.graphlink.data

import com.fasterxml.jackson.databind.JsonNode
import com.fasterxml.jackson.databind.ObjectMapper
import dev.graphlink.data.generated.client.GLDbErrorKind
import dev.graphlink.data.generated.client.GLDbException
import dev.graphlink.data.generated.types.Appointment
import dev.graphlink.data.generated.types.Counter
import dev.graphlink.data.generated.types.Customer
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.DynamicTest
import org.junit.jupiter.api.TestFactory
import java.io.File
import java.math.BigDecimal

private typealias Doc = Map<String, Any?>

private class Model<T>(
    val fromStore: (Doc) -> T,
    val toStore: (T) -> Doc,
    val fromJson: (Doc) -> T,
    val toJson: (T) -> Doc,
) {
    fun checkWritable(json: Doc) {
        toStore(fromJson(json))
    }

    fun checkUnwritable(json: Doc, fromJsonMayRefuse: Boolean) {
        if (fromJsonMayRefuse) {
            assertThrows(Exception::class.java) { toStore(fromJson(json)) }
            return
        }
        val value = fromJson(json)
        val error = assertThrows(GLDbException::class.java) { toStore(value) }
        assertEquals(GLDbErrorKind.INVALID_ARGUMENT, error.kind)
    }

    fun check(store: Doc, expectedStore: Doc, expectedJson: Doc) {
        val value = fromStore(store)
        val expected = normalize(expectedStore)
        assertEquals(expected, normalize(wire(toStore(value))), "toStore")
        assertEquals(normalize(expectedJson), normalize(wire(toJson(value))), "toJson")
        assertEquals(expected, normalize(wire(toStore(fromStore(wire(toStore(value)))))), "toStore twice")
        assertEquals(expected, normalize(wire(toStore(fromJson(wire(toJson(value)))))), "toStore after fromJson")
    }
}

private val mapper = ObjectMapper()

private val models: Map<String, Model<*>> = mapOf(
    "Customer" to Model({ Customer.fromStore(it) }, { it.toStore() }, { Customer.fromJson(it) }, { it.toJson() }),
    "Appointment" to Model({ Appointment.fromStore(it) }, { it.toStore() }, { Appointment.fromJson(it) }, { it.toJson() }),
    "Counter" to Model({ Counter.fromStore(it) }, { it.toStore() }, { Counter.fromJson(it) }, { it.toJson() }),
)

@Suppress("UNCHECKED_CAST")
private fun map(node: JsonNode): Doc = mapper.convertValue(node, Map::class.java) as Doc

/** Through JSON text, as an adapter or an API would see the map; a number tag reads as its number, as the driver returns it. */
@Suppress("UNCHECKED_CAST")
private fun wire(value: Doc): Doc = untagLong(mapper.readValue(mapper.writeValueAsString(value), Map::class.java)) as Doc

private fun untagLong(value: Any?): Any? = when (value) {
    is List<*> -> value.map { untagLong(it) }
    is Map<*, *> -> (value["\$numberLong"] as? String)?.takeIf { value.size == 1 }?.toLong()
        ?: (value["\$numberInt"] as? String)?.takeIf { value.size == 1 }?.toInt()
        ?: (value["\$numberDouble"] as? String)?.takeIf { value.size == 1 }?.toDouble()
        ?: value.entries.associate { (key, inner) -> key to untagLong(inner) }
    else -> value
}

/** A missing key equals a null one, and numbers compare by value. */
private fun normalize(value: Any?): Any? = when (value) {
    is Number -> BigDecimal(value.toString()).stripTrailingZeros()
    is List<*> -> value.map { normalize(it) }
    is Map<*, *> -> value.filterValues { it != null }.mapValues { normalize(it.value) }
    else -> value
}

class StoreSerializationTest {
    private fun cases(section: String): List<JsonNode> =
        mapper.readTree(File(System.getenv("FIXTURES") ?: "../fixtures/store_cases.json")).get(section).toList()

    @TestFactory
    fun documentsRoundTrip(): List<DynamicTest> = cases("cases").map { c ->
        DynamicTest.dynamicTest(c.get("name").asText()) {
            models.getValue(c.get("type").asText())
                .check(map(c.get("store")), map(c.get("toStore") ?: c.get("store")), map(c.get("json")))
        }
    }

    @TestFactory
    fun unknownEnumValuesFromTheApiCannotBeStored(): List<DynamicTest> = cases("unwritable").map { c ->
        DynamicTest.dynamicTest(c.get("name").asText()) {
            models.getValue(c.get("type").asText()).checkUnwritable(map(c.get("json")), c.has("fromJsonMayRefuse"))
        }
    }

    @TestFactory
    fun edgeValuesCanBeStored(): List<DynamicTest> = cases("writable").map { c ->
        DynamicTest.dynamicTest(c.get("name").asText()) {
            models.getValue(c.get("type").asText()).checkWritable(map(c.get("json")))
        }
    }

    @TestFactory
    fun invalidDocumentsAreRejected(): List<DynamicTest> = cases("invalid").map { c ->
        DynamicTest.dynamicTest(c.get("name").asText()) {
            val model = models.getValue(c.get("type").asText())
            val error = assertThrows(GLDbException::class.java) { model.fromStore(map(c.get("store"))) }
            assertEquals(GLDbErrorKind.DECODE, error.kind)
        }
    }
}
