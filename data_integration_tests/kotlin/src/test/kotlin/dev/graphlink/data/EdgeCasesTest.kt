package dev.graphlink.data

import dev.graphlink.data.complex.enums.Status
import dev.graphlink.data.complex.inputs.CounterFilter
import dev.graphlink.data.complex.inputs.CounterInput
import dev.graphlink.data.complex.inputs.TallyInput
import dev.graphlink.data.complex.inputs.CounterPatch
import dev.graphlink.data.complex.inputs.CustomerFilter
import dev.graphlink.data.complex.inputs.CustomerInput
import dev.graphlink.data.complex.inputs.CustomerPatch
import dev.graphlink.data.complex.inputs.GlDateTimeFilter
import dev.graphlink.data.complex.inputs.ProductFilter
import dev.graphlink.data.complex.inputs.ProfileInput
import dev.graphlink.data.complex.inputs.ProfilePatch
import dev.graphlink.data.users.enums.GlSortDirection
import dev.graphlink.data.users.enums.GlUserSortField
import dev.graphlink.data.users.enums.UserStatus
import dev.graphlink.data.users.inputs.GLFindUsersOptions
import dev.graphlink.data.users.inputs.GlUserStatusFilter
import dev.graphlink.data.users.inputs.GlidFilter
import dev.graphlink.data.users.inputs.UserFilter
import dev.graphlink.data.users.inputs.UserInput
import dev.graphlink.data.users.inputs.UserPatch
import kotlinx.coroutines.flow.firstOrNull
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.runBlocking
import org.bson.Document
import org.bson.types.Decimal128
import org.bson.types.ObjectId
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.assertThrows
import java.math.BigDecimal
import java.util.Date
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlin.test.fail

/** Values a caller or another program can get wrong, on the users, complex and native-writes schemas. */
class EdgeCasesTest {
    private val ann = "65f100000000000000000002"
    private val database = Mongo.database("graphlink_kotlin_edge_cases")
    private val users = dev.graphlink.data.users.client.GraphLinkDataClient(dev.graphlink.data.users.adapters.GLMongoAdapter(database))
    private val complex = dev.graphlink.data.complex.client.GraphLinkDataClient(dev.graphlink.data.complex.adapters.GLMongoAdapter(database))
    private val nativew = dev.graphlink.data.nativew.client.GraphLinkDataClient(dev.graphlink.data.nativew.adapters.GLMongoAdapter(database))
    private val nativeq = dev.graphlink.data.nativeq.client.GraphLinkDataClient(dev.graphlink.data.nativeq.adapters.GLMongoAdapter(database))

    private fun collection(name: String) = database.getCollection(name, Document::class.java)

    @BeforeEach
    fun seed() = io {
        database.drop()
        collection("users").insertMany(Mongo.seed().getList("users", Document::class.java))
    }

    private fun refused(block: suspend () -> Unit): IllegalArgumentException {
        val error = assertThrows<IllegalArgumentException> { runBlocking { block() } }
        val kind = error.javaClass.methods.firstOrNull { it.name == "getKind" }?.invoke(error)?.toString()
        assertTrue(kind != "DATABASE" && kind != "DUPLICATE_KEY", "refused by the server, not by the client: $error")
        return error
    }

    private fun failsNaming(field: String, block: suspend () -> Unit) {
        val error = assertThrows<Throwable> { runBlocking { block() } }
        assertTrue(error.message.orEmpty().contains(field), error.toString())
    }

    private fun user(name: String, createdAt: String = "2026-04-01T10:00:00Z") =
        UserInput(name = name, status = UserStatus.TRIAL, tags = emptyList(), createdAt = createdAt)

    private fun rawUser(name: String) = Document("user_name", name).append("status", "ACTIVE").append("tags", emptyList<String>())
        .append("createdAt", Date(0))

    private suspend fun stored(name: String, id: Any): Document? = collection(name).find(Document("_id", id)).firstOrNull()

    // Users

    @Test
    fun sortsByIdDescendingAcrossPages() = io {
        collection("users").insertMany((0 until 20).map { rawUser("same") })
        val expected = collection("users").find().toList().map { it.getObjectId("_id").toHexString() }.sortedDescending()
        val seen = mutableListOf<String>()
        for (page in 0 until 5) {
            users.queries.findUsers(null, GLFindUsersOptions().sort(GlUserSortField.ID, GlSortDirection.DESC).skip(page * 5).limit(5))
                .forEach { seen.add(it.id) }
        }
        assertEquals(expected, seen)
    }

    @Test
    fun anEmptyBatchCreatesNothing() = io {
        assertEquals(emptyList(), users.mutations.createUsers(emptyList()))
        assertEquals(3L, collection("users").countDocuments())
    }

    @Test
    fun impossibleCalendarDatesAreRefused() = io {
        for (date in listOf("2026-02-30T10:00:00Z", "2026-04-31T10:00:00Z", "2026-13-01T10:00:00Z",
            "2026-04-01T24:00:00Z", "2026-04-01T10:60:00Z", "2026-04-01T10:00:00+0200")) {
            refused { users.mutations.createUser(user("zed", date)) }
        }
        assertEquals(3L, collection("users").countDocuments())
    }

    @Test
    fun aBadDateInAPatchIsRefusedBeforeTheDatabase() = io {
        val before = stored("users", ObjectId(ann))
        refused { users.mutations.banUsers(UserFilter(name = "ann"), UserPatch(createdAt = "yesterday")) }
        refused { users.mutations.banUsers(UserFilter(name = "ann"), UserPatch(createdAt = "2026-02-30T10:00:00Z")) }
        assertEquals(before, stored("users", ObjectId(ann)))
    }

    @Test
    fun aMalformedIdInAFilterIsRefused() = io {
        refused { users.queries.findUsers(UserFilter(id = "bad")) }
        refused { users.queries.findUsers(UserFilter(idFilter = GlidFilter(in_ = listOf("bad")))) }
        refused { users.mutations.deleteUsers(UserFilter(idFilter = GlidFilter(nin = listOf("bad")))) }
        assertEquals(3L, collection("users").countDocuments())
    }

    @Test
    fun aDateStoredAsTextNamesTheField() = io {
        collection("users").insertOne(rawUser("texted").append("createdAt", "2026-01-01T00:00:00Z"))
        failsNaming("createdAt") { users.queries.findUser(UserFilter(name = "texted")) }
    }

    @Test
    fun aListStoredAsAValueNamesTheField() = io {
        collection("users").insertOne(rawUser("flat").append("tags", "vip"))
        failsNaming("tags") { users.queries.findUser(UserFilter(name = "flat")) }
    }

    @Test
    fun anEmbeddedDocumentStoredAsAValueNamesTheField() = io {
        collection("users").insertOne(rawUser("flat").append("address", "Paris"))
        failsNaming("address") { users.queries.findUser(UserFilter(name = "flat")) }
    }

    @Test
    fun anUpsertCountsOnlyTheEqualitiesOfItsFilter() = io {
        val patch = UserPatch(tags = emptyList(), createdAt = "2026-04-01T10:00:00Z")
        users.mutations.saveUser(UserFilter(and = listOf(UserFilter(name = "new"), UserFilter(status = UserStatus.TRIAL))), patch)
        assertEquals(UserStatus.TRIAL, users.queries.findUser(UserFilter(name = "new"))?.status)
        val error = refused {
            users.mutations.saveUser(UserFilter(name = "other", statusFilter = GlUserStatusFilter(in_ = listOf(UserStatus.TRIAL))), patch)
        }
        assertTrue(error.message.orEmpty().contains("status"), error.toString())
        assertEquals(0L, collection("users").countDocuments(Document("user_name", "other")))
    }

    // Complex: dates, references and decimals in filters and patches

    private fun customer(name: String, born: String = "1990-05-06") = CustomerInput(
        fullName = name, ratio = 0.5, balance = "1.00", since = "2025-01-01T00:00:00Z", refs = emptyList(), amounts = emptyList(),
        status = Status.CLOSED, priorities = emptyList(), nicknames = emptyList(),
        profile = ProfileInput(first = name, last = "z", born = born), addresses = emptyList())

    @Test
    fun badValuesInAFilterAreRefused() = io {
        complex.mutations.createCustomer(customer("ann"))
        refused { complex.queries.findCustomers(CustomerFilter(since = "yesterday")) }
        refused { complex.queries.findCustomers(CustomerFilter(ownerRef = "bad")) }
        refused { complex.queries.findCustomers(CustomerFilter(balance = "abc")) }
        refused { complex.queries.findCustomers(CustomerFilter(sinceFilter = GlDateTimeFilter(gt = "2026-02-30T00:00:00Z"))) }
    }

    @Test
    fun badValuesInAPatchAreRefusedBeforeTheDatabase() = io {
        val id = complex.mutations.createCustomer(customer("ann"))
        val before = stored("customers", ObjectId(id))
        val byId = CustomerFilter(id = id)
        refused { complex.mutations.updateCustomers(byId, CustomerPatch(since = "yesterday")) }
        refused { complex.mutations.updateCustomers(byId, CustomerPatch(balance = "abc")) }
        refused { complex.mutations.updateCustomers(byId, CustomerPatch(balance = "1.2.3")) }
        refused { complex.mutations.updateCustomers(byId, CustomerPatch(ownerRef = "bad")) }
        refused { complex.mutations.updateCustomers(byId, CustomerPatch(profile = ProfilePatch(born = "1990-02-30"))) }
        assertEquals(before, stored("customers", ObjectId(id)))
    }

    @Test
    fun badBirthdaysAreRefused() = io {
        for (born in listOf("1990-02-30", "1990-13-01", "06/05/1990", "1990-05-06T00:00:00Z")) {
            refused { complex.mutations.createCustomer(customer("zed", born)) }
        }
        assertEquals(0L, collection("customers").countDocuments())
    }

    @Test
    fun aLongBeyondTheDoublePrecisionReadsExactly() = io {
        collection("counters").insertOne(Document("_id", 1).append("hits", 9007199254740993L))
        assertEquals(9007199254740993L, complex.queries.findCounter(CounterFilter(id = 1))?.hits)
    }

    @Test
    fun aLongIsStoredAsA64BitInteger() = io {
        complex.mutations.createCounter(CounterInput(id = 2, hits = 9000000000L))
        assertEquals(1L, collection("counters").countDocuments(Document("_id", 2).append("hits", Document("\$type", "long"))))
    }

    @Test
    fun aSmallLongIsStoredAsA64BitInteger() = io {
        complex.mutations.createCounter(CounterInput(id = 3, hits = 5L))
        complex.mutations.saveCounter(CounterFilter(id = 4), CounterPatch(hits = 7L))
        assertEquals(1L, collection("counters").countDocuments(Document("_id", 3).append("hits", Document("\$type", "long"))))
        assertEquals(1L, collection("counters").countDocuments(Document("_id", 4).append("hits", Document("\$type", "long"))))
    }

    @Test
    fun aScalarWithAnIntJsonTypeIsStoredAsA64BitInteger() = io {
        complex.mutations.createTally(TallyInput(id = 1, n = 5L))
        assertEquals(1L, collection("tallies").countDocuments(Document("_id", 1).append("n", Document("\$type", "long"))))
    }

    @Test
    fun aLongWrittenInANativeCommandIsStoredAsA64BitInteger() = io {
        complex.mutations.createCounter(CounterInput(id = 3, hits = 1L))
        complex.mutations.setCounterHits(3)
        assertEquals(1L, collection("counters").countDocuments(Document("_id", 3).append("hits", Document("\$type", "long").append("\$eq", 5))))
    }

    @Test
    fun aLongLiteralInANativeCommandIsStoredAsA64BitInteger() = io {
        complex.mutations.createCounter(CounterInput(id = 3, hits = 1L))
        complex.mutations.createCounter(CounterInput(id = 4, hits = 1L))
        collection("counters").insertOne(Document("_id", 5))
        complex.mutations.setCounterHitsLiteral(3)
        complex.mutations.setCounterHitsTo(4, 6L)
        complex.mutations.incCounterHitsLiteral(5)
        complex.mutations.upsertCounterHitsLiteral(6)
        for ((id, hits) in mapOf(3 to 5, 4 to 6, 5 to 2, 6 to 7)) {
            assertEquals(1L, collection("counters").countDocuments(Document("_id", id).append("hits", Document("\$type", "long").append("\$eq", hits))), "counter $id")
        }
    }

    @Test
    fun aWholeNumberFloatIsStoredAsADouble() = io {
        complex.mutations.createCustomer(customer("ann").copy(ratio = 2.0))
        assertEquals(1L, collection("customers").countDocuments(Document("ratio", Document("\$type", "double"))))
    }

    @Test
    fun anIntIsStoredAsA32BitInteger() = io {
        complex.mutations.createCounter(CounterInput(id = 7, hits = 1L))
        assertEquals(1L, collection("counters").countDocuments(Document("_id", Document("\$type", "int"))))
    }

    @Test
    fun anIntBeyond32BitsIsRefused() {
        for (value in listOf(3000000000L, -2147483649L)) {
            val error = assertThrows<dev.graphlink.data.complex.client.GLDbException> { dev.graphlink.data.complex.client.GLStore.whole(value) }
            assertEquals(dev.graphlink.data.complex.client.GLDbErrorKind.INVALID_ARGUMENT, error.kind)
        }
    }

    @Test
    fun aLongWrittenFromAnIntArgumentIsStoredAsA64BitInteger() = io {
        complex.mutations.createCounter(CounterInput(id = 3, hits = 1L))
        complex.mutations.addCounterHits(3, 4)
        assertEquals(1L, collection("counters").countDocuments(Document("_id", 3).append("hits", Document("\$type", "long").append("\$eq", 5))))
    }

    @Test
    fun anUpsertedLongFromTheFilterIsStoredAsA64BitInteger() = io {
        complex.mutations.upsertCounterByHits(8)
        assertEquals(1L, collection("counters").countDocuments(Document("_id", 8).append("hits", Document("\$type", "long").append("\$eq", 5))))
    }

    @Test
    fun anIntBeyond32BitsInTheStoreIsDecode() = io {
        collection("Product").insertOne(Document("_id", "p").append("title", "t").append("price", Decimal128.parse("1.00"))
            .append("stock", 3000000000L))
        val error = assertThrows<dev.graphlink.data.complex.client.GLDbException> {
            runBlocking { complex.queries.findProduct(ProductFilter(sku = "p")) }
        }
        assertEquals(dev.graphlink.data.complex.client.GLDbErrorKind.DECODE, error.kind)
        assertTrue(error.message.orEmpty().contains("stock"), error.toString())
    }

    @Test
    fun aDecimalStoredAsADoubleReadsAsItsText() = io {
        collection("Product").insertOne(Document("_id", "p").append("title", "t").append("price", 1.5).append("stock", 1))
        val price = complex.queries.findProduct(ProductFilter(sku = "p"))!!.price
        assertEquals(0, BigDecimal("1.5").compareTo(BigDecimal(price)))
    }

    // Native writes

    @Test
    fun aStringArgumentOfAPipelineUpdateIsALiteral() = io {
        val job = ObjectId()
        collection("jobs").insertOne(Document("_id", job).append("status", "PENDING").append("rank", 1))
        for (worker in listOf("\$status", "\$\$ROOT", "\$\$NOW")) {
            nativew.mutations.assignWorker(job.toHexString(), worker)
            val stored = stored("jobs", job)?.get("worker")
            if (stored != worker) fail("\"$worker\" was evaluated by the pipeline and stored $stored")
        }
    }

    // Native queries

    private suspend fun orders() {
        collection("orders").insertMany(listOf(
            Document("_id", ObjectId()).append("customerId", "c1").append("status", "PAID").append("amount", 7.5),
            Document("_id", ObjectId()).append("customerId", "c2").append("status", "NEW").append("amount", 15.0)))
    }

    @Test
    fun aStringArgumentOfAnyAggregationStageIsALiteral() = io {
        orders()
        val evaluated = mutableListOf<String>()
        suspend fun check(stage: String, expected: Any, read: suspend () -> Any) {
            val got = try { read() } catch (error: RuntimeException) { "error ${error.message}" }
            if (got.toString() != expected.toString()) evaluated.add("$stage $got")
        }
        for (s in listOf("\$status", "\$\$ROOT")) {
            check("\$facet $s", listOf(s, s)) { nativeq.queries.echoFacet(s).flatMap { r -> r.a.map { it.x } } }
            check("\$lookup let $s", listOf(s, s, s, s)) { nativeq.queries.echoLookup(s).flatMap { r -> r.o.map { it.x } } }
            check("\$setWindowFields $s", listOf(s, s)) { nativeq.queries.echoWindow(s).map { it.x } }
            check("\$unionWith $s", listOf(s, s)) { nativeq.queries.echoUnion(s).map { it.x } }
            check("\$sortByCount $s", listOf("$s=2")) { nativeq.queries.countBy(s).map { "${it.key}=${it.count}" } }
        }
        assertEquals(emptyList(), evaluated, "arguments read as field paths")
    }

    @Test
    fun aListArgumentIsTheBoundariesOfABucketStage() = io {
        orders()
        assertEquals(listOf("0.0=1", "10.0=1"), nativeq.queries.amountBuckets(listOf(0.0, 10.0, 20.0)).map { "${it.low}=${it.count}" })
    }

    // Numbers

    @Test
    fun anIntWithAFractionIsRefusedBeforeTheDatabase() = io {
        // An Int cannot hold 1.5: the compiler refuses it, and so does reflection.
        val score = CustomerInput::class.java.getDeclaredField("score").apply { isAccessible = true }
        assertThrows<IllegalArgumentException> { score.set(customer("ann"), 1.5) }
        val patch = CustomerPatch::class.java.getDeclaredField("score").apply { isAccessible = true }
        assertThrows<IllegalArgumentException> { patch.set(CustomerPatch(), 2.5) }
        assertEquals(0L, collection("customers").countDocuments())
    }

    @Test
    fun nanAndInfinitiesAreRefusedBeforeTheDatabase() = io {
        val bad = listOf(Double.NaN, Double.POSITIVE_INFINITY, Double.NEGATIVE_INFINITY)
        for (ratio in bad) {
            refused { complex.mutations.createCustomer(customer("ann").copy(ratio = ratio)) }
        }
        assertEquals(0L, collection("customers").countDocuments())
        val id = complex.mutations.createCustomer(customer("ann"))
        val before = stored("customers", ObjectId(id))
        for (ratio in bad) {
            refused { complex.mutations.updateCustomers(CustomerFilter(id = id), CustomerPatch(ratio = ratio)) }
        }
        assertEquals(before, stored("customers", ObjectId(id)))
    }
}
