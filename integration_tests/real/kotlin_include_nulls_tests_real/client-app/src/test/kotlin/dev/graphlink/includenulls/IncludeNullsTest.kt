package dev.graphlink.includenulls

import dev.graphlink.includenulls.generated.client.GraphLinkClient
import dev.graphlink.includenulls.generated.enums.Color
import dev.graphlink.includenulls.generated.inputs.AddressInput
import dev.graphlink.includenulls.generated.inputs.CatalogFieldArgs
import dev.graphlink.includenulls.generated.inputs.ContactInput
import dev.graphlink.includenulls.generated.inputs.DirectoryFieldArgs
import dev.graphlink.includenulls.generated.inputs.LookupInput
import dev.graphlink.includenulls.generated.inputs.ProfileInput
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import kotlin.test.Test
import kotlin.test.assertEquals
import dev.graphlink.includenulls.withnulls.generated.client.GraphLinkClient as NullsClient
import dev.graphlink.includenulls.withnulls.generated.inputs.AddressInput as NullsAddressInput
import dev.graphlink.includenulls.withnulls.generated.inputs.ContactInput as NullsContactInput
import dev.graphlink.includenulls.withnulls.generated.inputs.DirectoryFieldArgs as NullsDirectoryFieldArgs
import dev.graphlink.includenulls.withnulls.generated.inputs.LookupInput as NullsLookupInput
import dev.graphlink.includenulls.withnulls.generated.inputs.ProfileInput as NullsProfileInput

private const val URL = "http://127.0.0.1:9902/graphql"

private val client = GraphLinkClient.create(URL)
private val nullsClient = NullsClient.create(URL)

private fun report(text: String): JsonObject = Json.parseToJsonElement(text).jsonObject

private fun assertReport(expected: String, actual: String) = assertEquals(report(expected), report(actual))

private fun valueOf(report: String, key: String): JsonElement? = report(report)[key]

private fun json(value: String): JsonElement = Json.parseToJsonElement(value)

private suspend fun profile(input: ProfileInput): String = client.mutations.saveProfile(input).saveProfile

private suspend fun contact(input: ContactInput): String = client.mutations.saveContact(input).saveContact

private const val ADDRESS = """{"street": "missing", "city": "null"}"""

private const val NULLS_ADDRESS = """{"street": "null", "city": "null"}"""

class InputsTest {
    @Test
    fun aNullIsLeftOutByDefaultAndWrittenWithTheDirectiveOnTheField() = runBlocking<Unit> {
        assertReport(
            """{"name": "missing", "age": "missing", "color": "missing", "tags": "missing", "address": "missing",
                "nickname": "null", "score": "null", "mood": "null", "aliases": "null", "home": "null"}""",
            profile(ProfileInput()),
        )
    }

    @Test
    fun withTheDirectiveOnTheInputEveryNullIsWrittenButTheOptedOutOne() = runBlocking<Unit> {
        assertReport(
            """{"reference": "r", "email": "null", "phone": "null", "fax": "missing", "color": "null",
                "labels": "null", "address": "null"}""",
            contact(ContactInput(reference = "r")),
        )
    }

    @Test
    fun aNestedInputFollowsItsOwnDirectives() = runBlocking<Unit> {
        val sent = profile(ProfileInput(address = AddressInput(), home = AddressInput()))
        assertEquals(json(ADDRESS), valueOf(sent, "address"))
        assertEquals(json(ADDRESS), valueOf(sent, "home"))
        assertEquals(json(ADDRESS), valueOf(contact(ContactInput(reference = "r", address = AddressInput())), "address"))
    }

    @Test
    fun valuesAreSentAsTheyAre() = runBlocking<Unit> {
        val sent = profile(
            ProfileInput(
                name = "ann",
                age = 3,
                color = Color.GREEN,
                tags = listOf("a", "b"),
                address = AddressInput(street = "s", city = "c"),
                nickname = "an",
                score = 0,
                mood = Color.RED,
                aliases = emptyList(),
            ),
        )
        assertReport(
            """{"name": "ann", "age": 3, "color": "GREEN", "tags": ["a", "b"], "address": {"street": "s", "city": "c"},
                "nickname": "an", "score": 0, "mood": "RED", "aliases": [], "home": "null"}""",
            sent,
        )
    }

    @Test
    fun aNullInsideAListIsWritten() = runBlocking<Unit> {
        val sent = contact(ContactInput(reference = "r", labels = listOf("a", null)))
        assertEquals(json("""["a", null]"""), valueOf(sent, "labels"))
    }

    @Test
    fun aOneOfInputLeavesNullsOut() = runBlocking<Unit> {
        assertReport("""{"email": "e", "phone": "missing"}""", client.mutations.lookup(LookupInput(email = "e")).lookup)
    }
}

class ArgumentsTest {
    @Test
    fun aNullArgumentIsLeftOutUnlessTheSchemaArgumentCarriesTheDirective() = runBlocking<Unit> {
        assertReport(
            """{"term": "missing", "limit": "null", "color": "missing", "tags": "null", "filter": "missing", "id": "i"}""",
            client.queries.searchProfiles(id = "i").searchProfiles,
        )
    }

    @Test
    fun argumentValuesAreSentAsTheyAre() = runBlocking<Unit> {
        val sent = client.queries.searchProfiles(
            term = "t",
            limit = 2,
            color = Color.RED,
            tags = listOf("x"),
            filter = AddressInput(street = "s"),
            id = "i",
        )
        assertReport(
            """{"term": "t", "limit": 2, "color": "RED", "tags": ["x"], "filter": {"street": "s", "city": "null"},
                "id": "i"}""",
            sent.searchProfiles,
        )
    }

    @Test
    fun aHandWrittenOperationFollowsTheConfigOnly() = runBlocking<Unit> {
        val sent = client.queries.searchByHand(id = "i").searchProfiles
        assertEquals(json("\"missing\""), valueOf(sent, "term"))
        assertEquals(json("\"missing\""), valueOf(sent, "limit"))
    }

    @Test
    fun aCachedQueryDoesNotBringALeftOutVariableBack() = runBlocking<Unit> {
        assertReport("""{"term": "missing", "limit": "null", "id": "i"}""", client.queries.cachedSearch(id = "i").cachedSearch)
    }

    @Test
    fun argumentsGroupedIntoAnInputKeepTheirDirective() = runBlocking<Unit> {
        val absent = client.queries.directory()
        assertReport("""{"entriesFilter": "missing", "entriesPage": "missing"}""", absent.directory.entries)
        val empty = client.queries.directory(fieldArgs = DirectoryFieldArgs())
        assertReport("""{"entriesFilter": "missing", "entriesPage": "null"}""", empty.directory.entries)
    }
}

class IncludeNullsConfigTest {
    @Test
    fun everyNullableFieldIsWritten() = runBlocking<Unit> {
        val sent = nullsClient.mutations.saveProfile(NullsProfileInput(address = NullsAddressInput()))
        assertReport(
            """{"name": "null", "age": "null", "color": "null", "tags": "null", "address": $NULLS_ADDRESS,
                "nickname": "null", "score": "null", "mood": "null", "aliases": "null", "home": "null"}""",
            sent.saveProfile,
        )
    }

    @Test
    fun aFieldWithIfFalseIsStillLeftOut() = runBlocking<Unit> {
        val sent = nullsClient.mutations.saveContact(NullsContactInput(reference = "r")).saveContact
        assertEquals(json("\"missing\""), valueOf(sent, "fax"))
        assertEquals(json("\"null\""), valueOf(sent, "email"))
    }

    @Test
    fun aOneOfInputStillLeavesNullsOut() = runBlocking<Unit> {
        val sent = nullsClient.mutations.lookup(NullsLookupInput(phone = "p"))
        assertReport("""{"email": "missing", "phone": "p"}""", sent.lookup)
    }

    @Test
    fun everyNullableArgumentIsWritten() = runBlocking<Unit> {
        val nulls = """{"term": "null", "limit": "null", "color": "null", "tags": "null", "filter": "null", "id": "i"}"""
        assertReport(nulls, nullsClient.queries.searchProfiles(id = "i").searchProfiles)
        val byHand = nullsClient.queries.searchByHand(id = "i").searchProfiles
        assertEquals(json("\"null\""), valueOf(byHand, "term"))
        assertEquals(json("\"null\""), valueOf(byHand, "limit"))
        assertReport("""{"term": "null", "limit": "null", "id": "i"}""", nullsClient.queries.cachedSearch(id = "i").cachedSearch)
        val entries = nullsClient.queries.directory(fieldArgs = NullsDirectoryFieldArgs())
        assertReport("""{"entriesFilter": "null", "entriesPage": "null"}""", entries.directory.entries)
    }
}

class ArgumentsWithADefaultTest {
    @Test
    fun aNullIsSentWithTheDirectiveAndMeansTheDefaultWithoutIt() = runBlocking<Unit> {
        val sent = client.queries.withDefaults(limit = null, plain = null, tags = null, plainTags = null, id = "i")
        assertReport(
            """{"limit": "null", "plain": "missing", "tags": "null", "plainTags": "missing", "id": "i"}""",
            sent.withDefaults,
        )
        val grouped = client.queries.catalog(fieldArgs = CatalogFieldArgs(itemsSize = null))
        assertReport("""{"itemsSize": "null"}""", grouped.catalog.items)
    }

    @Test
    fun anArgumentLeftOutTakesItsDefault() = runBlocking<Unit> {
        assertReport(
            """{"limit": 10, "plain": 10, "tags": ["a"], "plainTags": ["a"], "id": "i"}""",
            client.queries.withDefaults(id = "i").withDefaults,
        )
    }
}

class VariablesOfAHandWrittenOperationTest {
    @Test
    fun followTheirOwnDirective() = runBlocking<Unit> {
        assertReport(
            """{"term": "null", "limit": "missing", "color": "missing", "tags": "null", "filter": "null", "id": "i"}""",
            client.queries.searchWithDirectives(tags = null, id = "i").searchProfiles,
        )
        assertReport(
            """{"term": "t", "limit": "missing", "color": "RED", "tags": ["a"], "filter": $ADDRESS, "id": "i"}""",
            client.queries.searchWithDirectives(term = "t", color = Color.RED, filter = AddressInput(), id = "i").searchProfiles,
        )
    }

    @Test
    fun followItInACachedQuery() = runBlocking<Unit> {
        assertReport(
            """{"term": "null", "limit": "missing", "id": "i"}""",
            client.queries.cachedWithDirectives(id = "i").cachedSearch,
        )
    }

    @Test
    fun optOutOfIncludeNulls() = runBlocking<Unit> {
        assertReport(
            """{"term": "null", "limit": "null", "color": "missing", "tags": "null", "filter": "null", "id": "i"}""",
            nullsClient.queries.searchWithDirectives(tags = null, id = "i").searchProfiles,
        )
    }
}
