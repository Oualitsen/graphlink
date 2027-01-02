package dev.graphlink.data

import com.fasterxml.jackson.databind.JsonNode
import com.fasterxml.jackson.databind.ObjectMapper
import dev.graphlink.data.nulls.types.Appointment
import dev.graphlink.data.nulls.types.Customer
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.DynamicTest
import org.junit.jupiter.api.TestFactory
import java.io.File
import java.math.BigDecimal

private val json = ObjectMapper()

@Suppress("UNCHECKED_CAST")
private fun document(node: JsonNode): Map<String, Any?> = json.convertValue(node, Map::class.java) as Map<String, Any?>

/** Through JSON text; a number tag reads as its number, and numbers compare by value. */
private fun roundTrip(value: Map<String, Any?>): Any? = plain(json.readValue(json.writeValueAsString(value), Map::class.java))

private fun plain(value: Any?): Any? = when (value) {
    is Number -> BigDecimal(value.toString()).stripTrailingZeros()
    is List<*> -> value.map { plain(it) }
    is Map<*, *> -> listOf("\$glLong", "\$glInt", "\$glDouble")
        .firstNotNullOfOrNull { tag -> (value[tag] as? String)?.takeIf { value.size == 1 } }
        ?.let { plain(BigDecimal(it)) }
        ?: value.entries.associate { (key, inner) -> key to plain(inner) }
    else -> value
}

class StoreNullsTest {
    @TestFactory
    fun toStoreWritesTheNullsToJsonLeavesOut(): List<DynamicTest> =
        json.readTree(File("../fixtures/store_nulls_cases.json")).get("cases").toList().map { c ->
            DynamicTest.dynamicTest(c.get("name").asText()) {
                val store = document(c.get("store"))
                val (stored, written) = if (c.get("type").asText() == "Customer") {
                    Customer.fromStore(store).let { it.toStore() to it.toJson() }
                } else {
                    Appointment.fromStore(store).let { it.toStore() to it.toJson() }
                }
                assertEquals(roundTrip(document(c.get("toStore"))), roundTrip(stored), "toStore")
                assertEquals(roundTrip(document(c.get("toJson"))), roundTrip(written), "toJson")
            }
        }
}
