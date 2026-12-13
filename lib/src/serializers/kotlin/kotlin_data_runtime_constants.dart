/// The static files of the Kotlin database client. `GLQuery` writes MongoDB filters.
const kotlinDataRuntime = <String, String>{
  'GLDbAdapter': r'''
/**
 * Runs a command and returns its result. Values that JSON lacks are Extended JSON tags, such as {"$oid": "..."}.
 * A command written in the schema arrives as {"native": <command>} in MongoDB's own words; an adapter you write must
 * handle it too. find and aggregate return {"documents": [...]}, distinct {"values": [...]}, count {"n": ...}, update
 * {"matched", "modified", "upsertedId"}, delete {"deleted"} and findAndModify {"document"}.
 */
interface GLDbAdapter {
    suspend fun execute(command: Map<String, Any?>): Map<String, Any?>
}
''',
  'GLDbBinder': r'''
/** Fills the slots of a command template. A slot bound to null removes its key, and a parent left empty with it. */
object GLDbBinder {
    private const val SLOT = "\$gl"
    private const val LITERAL = "\$glLiteral"
    private val ABSENT = Any()

    fun bind(template: Map<String, Any?>, variables: Map<String, Any?>): Map<String, Any?> {
        val command = LinkedHashMap<String, Any?>()
        for ((key, value) in template) {
            val resolved = resolve(value, variables)
            if (resolved !== ABSENT) command[key] = resolved
        }
        return command
    }

    @Suppress("UNCHECKED_CAST")
    private fun resolve(value: Any?, variables: Map<String, Any?>): Any? {
        if (value is Map<*, *>) {
            if (value.containsKey(SLOT)) {
                val found = lookup(variables, value[SLOT] as String)
                if (found == null) return ABSENT
                return if (value.containsKey(LITERAL)) mapOf("\$literal" to found) else found
            }
            val bound = bind(value as Map<String, Any?>, variables)
            return if (bound.isEmpty() && value.isNotEmpty()) ABSENT else bound
        }
        if (value is List<*>) {
            val bound = value.map { resolve(it, variables) }.filter { it !== ABSENT }
            return if (bound.isEmpty() && value.isNotEmpty()) ABSENT else bound
        }
        return value
    }

    private fun lookup(variables: Map<String, Any?>, path: String): Any? {
        var value: Any? = variables
        for (part in path.split(".")) {
            if (value == null) return null
            value = (value as Map<*, *>)[part]
        }
        return value
    }

    /** A part of a write: in its one statement under statements, or in the command itself when statements is null. */
    fun part(command: Map<String, Any?>, statements: String?, key: String): Any? {
        val holder = if (statements == null) command else (command[statements] as List<*>?)?.first()
        return (holder as Map<*, *>?)?.get(key)
    }

    fun requireFilter(filter: Any?, operation: String) {
        if (filter == null || GLQuery.matchesAll(filter as Map<*, *>)) {
            throw GLDbException("$operation: the filter is empty or matches every document")
        }
    }

    /** Empty: no update at all, no stage, or only operators without a field. */
    fun requireUpdate(update: Any?, operation: String) {
        val empty = update == null || (update is List<*> && update.isEmpty()) ||
            (update is Map<*, *> && update.values.all { it is Map<*, *> && it.isEmpty() })
        if (empty) {
            throw GLDbException("$operation: the update changes nothing")
        }
    }

    /**
     * The options of a read, refused when a limit or a skip is negative or the time zone is empty. A sort, or a page
     * without one, ends with the tie breakers: equal sort keys have no order of their own, so pages would overlap.
     */
    fun options(store: Map<String, Any?>?, tieBreakers: List<*>): Map<String, Any?>? {
        if (store == null) return null
        for (name in listOf("limit", "skip")) {
            val value = store[name] as Number?
            if (value != null && value.toLong() < 0) throw GLDbException("options.$name cannot be negative")
        }
        if (store["timezone"] == "") throw GLDbException("options.timezone cannot be empty")
        val ordered = ((store["sort"] as List<*>?) ?: emptyList<Any?>()).toMutableList()
        if (ordered.isEmpty() && store["limit"] == null && store["skip"] == null) return store
        val used = ordered.map { (it as List<*>)[0] }.toSet()
        ordered.addAll(tieBreakers.filter { (it as List<*>)[0] !in used })
        return store + ("sort" to ordered)
    }

    fun noRows(store: Map<String, Any?>?): Boolean = (store?.get("limit") as Number?)?.toLong() == 0L

    /**
     * An upsert may insert: the document it inserts must hold the required paths, or no read can decode it. A path is
     * held when the update writes it or a path under it, or the filter says it equals a value.
     */
    fun requireInsertable(filter: Map<String, Any?>?, update: Map<String, Any?>, required: List<*>, operation: String) {
        val removing = setOf("\$unset", "\$pull", "\$pullAll", "\$pop")
        val written = HashSet<String>()
        equalities(filter, written)
        for ((operator, fields) in update) {
            if (operator !in removing && fields is Map<*, *>) fields.keys.forEach { written += it as String }
        }
        val missing = required.map { it as String }.filter { path -> written.none { it == path || it.startsWith("$path.") } }
        if (missing.isNotEmpty()) throw GLDbException("$operation: an inserted document would miss ${missing.joinToString(", ")}")
    }

    private fun equalities(filter: Map<*, *>?, out: MutableSet<String>) {
        if (filter == null) return
        for ((key, value) in filter) {
            key as String
            if (key == "\$and") {
                (value as List<*>).forEach { equalities(it as Map<*, *>, out) }
            } else if (!key.startsWith("\$")) {
                val tag = value is Map<*, *> && value.size == 1 && value.keys.first() in listOf("\$oid", "\$date", "\$numberDecimal", "\$numberLong", "\$numberInt", "\$numberDouble")
                val operators = value is Map<*, *> && !tag && value.isNotEmpty() && value.keys.all { (it as String).startsWith("\$") }
                if (!operators || (value as Map<*, *>)["\$eq"] != null) out += key
            }
        }
    }

    fun sortDocument(pairs: Any?): Map<String, Any?>? {
        val sorted = LinkedHashMap<String, Any?>()
        for (pair in pairs as? List<*> ?: return null) {
            val entry = pair as List<*>
            sorted[entry[0] as String] = entry[1]
        }
        return if (sorted.isEmpty()) null else sorted
    }

    @Suppress("UNCHECKED_CAST")
    fun document(result: Map<String, Any?>): Map<String, Any?>? = result["document"] as Map<String, Any?>?

    @Suppress("UNCHECKED_CAST")
    fun documents(result: Map<String, Any?>): List<Map<String, Any?>> = result["documents"] as List<Map<String, Any?>>
}
''',
  'GLQuery': r'''
/** Collects the conditions of a filter. */
class GLQuery {
    private val conditions = LinkedHashMap<String, Any?>()
    private val and = ArrayList<Map<String, Any?>>()
    private val nor = ArrayList<Map<String, Any?>>()

    /** An equality, operators on the same field, or both, which are AND-ed. */
    fun field(key: String, equal: Any?, operators: Map<String, Any?>?) {
        if (operators == null) {
            if (equal != null) put(key, equal)
            return
        }
        if (equal == null) {
            put(key, operators)
            return
        }
        if (operators.containsKey("\$eq")) {
            put(key, operators)
            and.add(mapOf(key to equal))
            return
        }
        val merged = LinkedHashMap<String, Any?>()
        merged["\$eq"] = equal
        merged.putAll(operators)
        put(key, merged)
    }

    fun elementMatch(key: String, operator: String, filter: Map<String, Any?>) {
        if (filter.isNotEmpty()) put(key, mapOf(operator to filter))
    }

    fun and(filters: List<Map<String, Any?>>) {
        for (filter in filters) {
            if (filter.isNotEmpty()) and.add(filter)
        }
    }

    /** No alternative matches nothing; an alternative without conditions matches everything, so nothing is added. */
    fun or(filters: List<Map<String, Any?>>) {
        if (filters.any { it.isEmpty() }) return
        and.add(if (filters.isEmpty()) mapOf("_id" to mapOf("\$in" to emptyList<Any?>())) else mapOf("\$or" to filters))
    }

    fun not(filter: Map<String, Any?>) {
        nor.add(filter)
    }

    private fun put(key: String, value: Any?) {
        if (conditions.containsKey(key)) and.add(mapOf(key to value)) else conditions[key] = value
    }

    fun toMap(): Map<String, Any?> {
        val query = LinkedHashMap<String, Any?>(conditions)
        val rest = ArrayList<Map<String, Any?>>()
        for (condition in and) {
            val only = condition.entries.singleOrNull()
            if (only != null && only.key == "\$or" && !query.containsKey("\$or")) query["\$or"] = only.value else rest.add(condition)
        }
        if (rest.isNotEmpty()) query["\$and"] = rest
        if (nor.isNotEmpty()) query["\$nor"] = ArrayList(nor)
        return query
    }

    companion object {
        fun <T> list(values: List<T>, encode: (T) -> Any?): List<Any?> =
            values.map { value -> encode(value ?: throw GLDbException("A filter list cannot hold null")) }

        /** True when the conditions alone show that every document matches: none at all, or such as {"$nin": []}. */
        fun matchesAll(filter: Map<*, *>): Boolean = filter.entries.all { alwaysTrue(it.key as String, it.value) }

        private fun matchesNone(filter: Map<*, *>): Boolean = filter.entries.any { alwaysFalse(it.key as String, it.value) }

        private fun alwaysTrue(key: String, value: Any?): Boolean = when (key) {
            "\$and" -> filters(value).all(::matchesAll)
            "\$or" -> filters(value).any(::matchesAll)
            "\$nor" -> filters(value).all(::matchesNone)
            else -> value is Map<*, *> && value.isNotEmpty() && value.entries.all { it.key == "\$nin" && isEmptyList(it.value) }
        }

        private fun alwaysFalse(key: String, value: Any?): Boolean = when (key) {
            "\$and" -> filters(value).any(::matchesNone)
            "\$or" -> filters(value).all(::matchesNone)
            "\$nor" -> filters(value).any(::matchesAll)
            else -> value is Map<*, *> && (isEmptyList(value["\$in"]) || isEmptyList(value["\$all"]))
        }

        private fun filters(value: Any?): List<Map<*, *>> = (value as List<*>).map { it as Map<*, *> }

        private fun isEmptyList(value: Any?): Boolean = value is List<*> && value.isEmpty()
    }
}
''',
  'GLUpdate': r'''
/** Collects the changes of a patch. One patch changes a field once. */
class GLUpdate {
    private val operators = LinkedHashMap<String, MutableMap<String, Any?>>()
    private val paths = HashSet<String>()
    private val filters = ArrayList<Map<String, Any?>>()
    private val lists = ArrayList<String>()
    private var edited: String? = null
    private var elements = 0
    private var changes = 0

    fun add(operator: String, path: String, value: Any?) {
        if (elements != 0 && operator == "\$setOnInsert") {
            throw GLDbException("setOnInsert cannot change an element of '$path'")
        }
        claim(path)
        changes++
        operators.getOrPut(operator) { LinkedHashMap() }[path] = value
    }

    private fun claim(path: String) {
        if (!paths.add(path)) {
            throw GLDbException("The patch changes '$path' twice")
        }
    }

    /** Changes the elements of the list at path that match the filter. */
    fun edit(path: String, filter: Map<String, Any?>, patch: (String) -> Unit) {
        if (GLQuery.matchesAll(filter)) {
            throw GLDbException("The element filter of '$path' is empty or matches every element: use updateAll")
        }
        claim(path)
        edited = edited ?: path
        val identifier = "e${filters.size}"
        filters.add(prefixed(filter, "$identifier."))
        element(path, "$path.\$[$identifier].", patch)
    }

    /** Changes every element of the list at path. */
    fun editAll(path: String, patch: (String) -> Unit) {
        claim(path)
        edited = edited ?: path
        val identifier = "e${filters.size}"
        filters.add(mapOf(identifier to mapOf("\$type" to "object")))
        element(path, "$path.\$[$identifier].", patch)
    }

    /** An upsert may insert, and an insert has no element to change. */
    fun refuseInsert(operation: String) {
        edited?.let { throw GLDbException("$operation: an element edit cannot be inserted; use an update for '$it'") }
    }

    /** The list at path is optional: a document or an element without it has nothing to change, and is not matched. */
    fun requireList(path: String) {
        val at = path.lastIndexOf(".\$[")
        if (at < 0) {
            lists.add(path)
            return
        }
        val end = path.indexOf(']', at)
        val identifier = path.substring(at + 3, end)
        val index = identifier.substring(1).toInt()
        val condition = mapOf("$identifier.${path.substring(end + 2)}" to mapOf("\$type" to "array"))
        filters[index] = mapOf("\$and" to listOf(filters[index], condition))
    }

    /** The filter of the document, with the lists it must hold. */
    fun guard(filter: Map<String, Any?>?): Map<String, Any?>? {
        val parts = listOfNotNull(filter?.takeIf { it.isNotEmpty() }) + lists.map { mapOf(it to mapOf("\$type" to "array")) }
        return when (parts.size) {
            0 -> filter
            1 -> parts.single()
            else -> mapOf("\$and" to parts)
        }
    }

    private fun element(path: String, prefix: String, patch: (String) -> Unit) {
        val before = changes
        elements++
        patch(prefix)
        elements--
        if (changes == before) {
            throw GLDbException("The element patch of '$path' changes nothing")
        }
    }

    /** The keys of a filter name fields of the element; the logical operators hold more filters. */
    private fun prefixed(filter: Map<*, *>, prefix: String): Map<String, Any?> =
        filter.entries.associate { (key, value) ->
            val name = key as String
            if (name.startsWith("\$")) name to (value as List<*>).map { prefixed(it as Map<*, *>, prefix) }
            else prefix + name to value
        }

    /** One filter per edit, in the order of their identifiers; null when there is none. */
    fun arrayFilters(): List<Map<String, Any?>>? = filters.ifEmpty { null }

    /** Writes the columns of an object: the ones the document holds are set, the others are removed. */
    fun replace(set: String, unset: String, prefix: String, document: Map<String, Any?>, columns: List<String>) {
        for (column in columns) {
            if (document.containsKey(column)) add(set, prefix + column, document[column]) else add(unset, prefix + column, "")
        }
    }

    fun addEach(operator: String, path: String, values: List<Any?>) {
        add(operator, path, mapOf("\$each" to values))
    }

    fun toMap(): Map<String, Any?> {
        if (operators.isEmpty()) {
            throw GLDbException("The patch changes nothing")
        }
        return LinkedHashMap<String, Any?>(operators)
    }
}
''',
};

/// Written only when the client calls resolvers.
const kotlinResolverRuntime = <String, String>{
  'GLDbContext': r'''
/**
 * What a resolver gets besides the keys. Read with `rows`, which resolves nothing. `client` is for a value computed from
 * resolved fields. `selection` says what the operation selects under the field.
 */
class GLDbContext(val client: GraphLinkDataClient, val rows: GraphLinkDataRows, val selection: GLSelection)
''',
  'GLSelection': r'''
/** The selected paths, each with its stored path: null for what is not stored with the target. */
class GLSelection(paths: Map<String, Any?>) {
    private val paths: Map<String, String?> = paths.mapValuesTo(LinkedHashMap()) { it.value as String? }

    fun paths(): Collection<String> = paths.keys.toList()

    fun storePaths(): List<String> = paths.values.filterNotNull()

    fun storeName(path: String): String? = paths[path]

    fun contains(path: String): Boolean = paths.containsKey(path)
}
''',
  'GLResolveException': r'''
/** A resolved field could not be filled. */
class GLResolveException(message: String) : RuntimeException(message)
''',
  'GLResolutionPath': r'''
/** The resolved fields being filled above a read, with their keys. */
class GLResolutionPath private constructor(private val steps: List<Pair<String, Set<Any?>>>) {
    fun with(field: String, keys: Collection<Any?>): GLResolutionPath = GLResolutionPath(steps + (field to keys.toSet()))

    /** Fails when one of [keys] is already being resolved above: a resolver read it through the client. */
    fun check(field: String, keys: Collection<Any?>) {
        for ((resolving, held) in steps) {
            if (resolving != field) continue
            for (key in keys) {
                if (key in held) {
                    throw GLResolveException(
                        "$field resolves back into itself for key $key: ${describe(key)}. Read with context.rows.",
                    )
                }
            }
        }
    }

    private fun describe(key: Any?): String = steps.joinToString(" → ") { (field, held) ->
        "$field[${if (key in held || held.isEmpty()) key else held.first()}]"
    }

    companion object {
        val NONE = GLResolutionPath(emptyList())
    }
}
''',
  'GLResolving': r'''
/** Fills resolved fields into stored documents: one call per field and level, with every distinct key. */
object GLResolving {
    fun copies(documents: List<Map<String, Any?>>): List<MutableMap<String, Any?>> = documents.map { LinkedHashMap(it) }

    /** Returns the resolution path below the field. */
    suspend fun <K : Any> resolve(
        documents: List<MutableMap<String, Any?>>,
        field: String,
        name: String,
        inherited: GLResolutionPath,
        above: GLResolutionPath,
        key: (Map<String, Any?>) -> K?,
        resolver: suspend (List<K>, GLResolutionPath) -> Map<out K?, Any?>,
        missing: (K?) -> Any?,
    ): GLResolutionPath {
        val keys = documents.map(key)
        val distinct = keys.filterNotNull().distinct()
        inherited.check(name, distinct)
        val below = above.with(name, distinct)
        val found: Map<out K?, Any?> = if (distinct.isEmpty()) emptyMap() else resolver(distinct, below)
        for ((i, document) in documents.withIndex()) {
            val value = keys[i]
            document[field] = (if (value == null) null else found[value]) ?: missing(value)
        }
        return below
    }

    /** The documents a resolved field holds, in whatever lists, made writable in place. */
    fun documents(parents: List<MutableMap<String, Any?>>, field: String): List<MutableMap<String, Any?>> {
        val found = ArrayList<MutableMap<String, Any?>>()
        for (parent in parents) parent[field] = open(parent[field], found)
        return found
    }

    @Suppress("UNCHECKED_CAST")
    private fun open(value: Any?, found: MutableList<MutableMap<String, Any?>>): Any? = when (value) {
        is List<*> -> value.map { open(it, found) }
        is Map<*, *> -> LinkedHashMap(value as Map<String, Any?>).also { found.add(it) }
        else -> value
    }

    fun <K, V : Any> stored(found: Map<K, V?>, store: (V) -> Any?): Map<K, Any?> =
        found.mapValues { (_, value) -> value?.let(store) }

    fun <K> groupMany(rows: List<Map<String, Any?>>, key: (Map<String, Any?>) -> K): Map<K, Any?> = rows.groupBy(key)

    fun <K> groupOne(rows: List<Map<String, Any?>>, field: String, key: (Map<String, Any?>) -> K): Map<K, Any?> {
        val found = LinkedHashMap<K, Any?>()
        for (row in rows) {
            val value = key(row)
            if (found.put(value, row) != null) throw GLResolveException("$field has more than one value for $value")
        }
        return found
    }

    /** One call per key. */
    suspend fun <K, V> each(keys: List<K>, resolver: suspend (K) -> V): Map<K, V> {
        val found = LinkedHashMap<K, V>()
        for (key in keys) found[key] = resolver(key)
        return found
    }

    fun <K> required(field: String): (K?) -> Any? = { key ->
        throw GLResolveException(field + if (key == null) " has a null key" else " has no value for $key")
    }
}
''',
};

const kotlinMongoAdapter = r'''
import com.mongodb.client.model.CountOptions
import com.mongodb.client.model.FindOneAndDeleteOptions
import com.mongodb.ErrorCategory
import com.mongodb.MongoBulkWriteException
import com.mongodb.MongoException
import com.mongodb.client.model.FindOneAndUpdateOptions
import com.mongodb.client.result.UpdateResult
import com.mongodb.client.model.ReturnDocument
import com.mongodb.client.model.UpdateOptions
import com.mongodb.kotlin.client.coroutine.MongoCollection
import com.mongodb.kotlin.client.coroutine.MongoDatabase
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.toList
import org.bson.BsonDocument
import org.bson.BsonValue
import org.bson.Document
import org.bson.codecs.DecoderContext
import org.bson.codecs.DocumentCodec
import org.bson.types.Decimal128
import org.bson.types.ObjectId
import java.math.BigDecimal
import java.time.DateTimeException
import java.time.OffsetDateTime
import java.util.Date

/** Runs the commands with the official coroutine driver. */
open class GLMongoAdapter(private val database: MongoDatabase) : GLDbAdapter {
    @Suppress("UNCHECKED_CAST")
    override suspend fun execute(command: Map<String, Any?>): Map<String, Any?> =
        try {
            run(command)
        } catch (error: GLDbException) {
            throw error
        } catch (error: MongoException) {
            throw GLDbException(error.message.orEmpty(), kind = kindOf(error), cause = error)
        } catch (error: CancellationException) {
            throw error
        } catch (error: IllegalArgumentException) {
            throw GLDbException(error.message.orEmpty(), kind = GLDbErrorKind.INVALID_ARGUMENT, cause = error)
        } catch (error: DateTimeException) {
            throw GLDbException(error.message.orEmpty(), kind = GLDbErrorKind.INVALID_ARGUMENT, cause = error)
        } catch (error: ClassCastException) {
            throw GLDbException(error.message.orEmpty(), kind = GLDbErrorKind.INVALID_ARGUMENT, cause = error)
        } catch (error: RuntimeException) {
            throw GLDbException(error.message.orEmpty(), kind = GLDbErrorKind.DATABASE, cause = error)
        }

    private fun kindOf(error: MongoException): GLDbErrorKind {
        if (error is MongoBulkWriteException && error.writeErrors.any { it.category == ErrorCategory.DUPLICATE_KEY }) {
            return GLDbErrorKind.DUPLICATE_KEY
        }
        return if (ErrorCategory.fromErrorCode(error.code) == ErrorCategory.DUPLICATE_KEY) GLDbErrorKind.DUPLICATE_KEY else GLDbErrorKind.DATABASE
    }

    private suspend fun run(command: Map<String, Any?>): Map<String, Any?> {
        if (command.containsKey("native")) return nativeCommand(command["native"] as Map<String, Any?>)
        if (command.containsKey("find")) {
            val found = collection(command, "find").find(filter(command)).sort(sort(command)).projection(projection(command))
            (command["limit"] as Number?)?.let { found.limit(it.toInt()) }
            (command["skip"] as Number?)?.let { found.skip(it.toInt()) }
            return mapOf("documents" to rows(found))
        }
        if (command.containsKey("count")) return mapOf("n" to collection(command, "count").countDocuments(filter(command)))
        if (command.containsKey("insertOne")) {
            val document = document(command["document"] as Map<*, *>)
            collection(command, "insertOne").insertOne(document)
            return mapOf("insertedId" to fromBson(document["_id"]))
        }
        if (command.containsKey("insertMany")) {
            val documents = (command["documents"] as List<*>).map { document(it as Map<*, *>) }
            try {
                collection(command, "insertMany").insertMany(documents)
            } catch (error: MongoBulkWriteException) {
                val written = error.writeResult.insertedCount
                throw GLDbException("insertMany failed after $written of ${documents.size} documents: ${error.message}",
                    documents.take(written).map { plainId(it["_id"]) }, kindOf(error), error)
            }
            return mapOf("insertedIds" to documents.map { fromBson(it["_id"]) })
        }
        if (command.containsKey("updateMany")) {
            val options = UpdateOptions().upsert(command["upsert"] == true)
            command["arrayFilters"]?.let { options.arrayFilters(documents(it)) }
            return updated(collection(command, "updateMany").updateMany(filter(command), update(command), options))
        }
        if (command.containsKey("deleteMany")) {
            return mapOf("deleted" to collection(command, "deleteMany").deleteMany(filter(command)).deletedCount)
        }
        if (command.containsKey("findOneAndUpdate")) {
            val options = FindOneAndUpdateOptions().returnDocument(ReturnDocument.AFTER).sort(sort(command)).projection(projection(command))
            command["arrayFilters"]?.let { options.arrayFilters(documents(it)) }
            return one(collection(command, "findOneAndUpdate").findOneAndUpdate(filter(command), update(command), options))
        }
        if (command.containsKey("findOneAndDelete")) {
            val options = FindOneAndDeleteOptions().sort(sort(command)).projection(projection(command))
            return one(collection(command, "findOneAndDelete").findOneAndDelete(filter(command), options))
        }
        throw GLDbException("Unknown command: ${command.keys}")
    }

    private suspend fun nativeCommand(command: Map<String, Any?>): Map<String, Any?> {
        if (command.containsKey("findAndModify")) return findAndModify(command)
        if (command.containsKey("update")) return nativeUpdate(command)
        if (command.containsKey("delete")) {
            val statement = (command["deletes"] as List<*>)[0] as Map<*, *>
            val filter = optional(statement["q"])
            val collection = collection(command, "delete")
            val deleted = if ((statement["limit"] as Number).toInt() == 1) collection.deleteOne(filter) else collection.deleteMany(filter)
            return mapOf("deleted" to deleted.deletedCount)
        }
        if (command.containsKey("find")) {
            val found = collection(command, "find").find(filter(command)).projection(projection(command))
            (command["sort"] as Map<*, *>?)?.let { found.sort(document(it)) }
            (command["limit"] as Number?)?.let { found.limit(it.toInt()) }
            (command["skip"] as Number?)?.let { found.skip(it.toInt()) }
            return mapOf("documents" to rows(found))
        }
        if (command.containsKey("aggregate")) {
            val pipeline = (command["pipeline"] as List<*>).map { document(it as Map<*, *>) }
            val aggregated = collection(command, "aggregate").aggregate(pipeline)
            if (command["allowDiskUse"] == true) aggregated.allowDiskUse(true)
            return mapOf("documents" to rows(aggregated))
        }
        if (command.containsKey("distinct")) {
            val reply = database.runCommand<BsonDocument>(
                Document("distinct", command["distinct"]).append("key", command["key"]).append("query", query(command)))
            return mapOf("values" to reply.getArray("values").map { fromBson(value(it)) })
        }
        if (command.containsKey("count")) {
            val options = CountOptions()
            (command["limit"] as Number?)?.let { options.limit(it.toInt()) }
            (command["skip"] as Number?)?.let { options.skip(it.toInt()) }
            return mapOf("n" to collection(command, "count").countDocuments(query(command), options))
        }
        throw GLDbException("Unknown native command: ${command.keys}")
    }

    private suspend fun nativeUpdate(command: Map<String, Any?>): Map<String, Any?> {
        val statement = (command["updates"] as List<*>)[0] as Map<*, *>
        val collection = collection(command, "update")
        val filter = optional(statement["q"])
        val many = statement["multi"] == true
        val options = UpdateOptions().upsert(statement["upsert"] == true)
        statement["arrayFilters"]?.let { options.arrayFilters(documents(it)) }
        val update = statement["u"]
        return updated(
            if (update is List<*>) {
                val stages = documents(update)
                if (many) collection.updateMany(filter, stages, options) else collection.updateOne(filter, stages, options)
            } else {
                val changes = optional(update)
                if (many) collection.updateMany(filter, changes, options) else collection.updateOne(filter, changes, options)
            },
        )
    }

    private suspend fun findAndModify(command: Map<String, Any?>): Map<String, Any?> {
        val collection = collection(command, "findAndModify")
        val filter = query(command)
        val sort = (command["sort"] as Map<*, *>?)?.let { document(it) }
        val fields = (command["fields"] as Map<*, *>?)?.let { document(it) }
        if (command["remove"] == true) {
            return one(collection.findOneAndDelete(filter, FindOneAndDeleteOptions().sort(sort).projection(fields)))
        }
        val options = FindOneAndUpdateOptions().sort(sort).projection(fields).upsert(command["upsert"] == true)
            .returnDocument(if (command["new"] == true) ReturnDocument.AFTER else ReturnDocument.BEFORE)
        command["arrayFilters"]?.let { options.arrayFilters(documents(it)) }
        val update = command["update"]
        return one(
            if (update is List<*>) collection.findOneAndUpdate(filter, documents(update), options)
            else collection.findOneAndUpdate(filter, optional(update), options),
        )
    }

    private fun updated(updated: UpdateResult): Map<String, Any?> {
        val result = linkedMapOf<String, Any?>("matched" to updated.matchedCount, "modified" to updated.modifiedCount)
        updated.upsertedId?.let { result["upsertedId"] = fromBson(value(it)) }
        return result
    }

    private fun optional(map: Any?): Document = (map as Map<*, *>?)?.let { document(it) } ?: Document()

    private fun documents(maps: Any?): List<Document> = (maps as List<*>).map { document(it as Map<*, *>) }

    private fun collection(command: Map<String, Any?>, name: String): MongoCollection<Document> =
        database.getCollection(command[name] as String, Document::class.java)

    private suspend fun rows(found: Flow<Document>): List<Any?> = found.map { row(it) }.toList()

    private fun one(found: Document?): Map<String, Any?> = mapOf("document" to found?.let { row(it) })

    private fun filter(command: Map<String, Any?>): Document = (command["filter"] as Map<*, *>?)?.let { document(it) } ?: Document()

    private fun query(command: Map<String, Any?>): Document = (command["query"] as Map<*, *>?)?.let { document(it) } ?: Document()

    private fun update(command: Map<String, Any?>): Document = document(command["update"] as Map<*, *>)

    private fun projection(command: Map<String, Any?>): Document? = (command["projection"] as Map<*, *>?)?.let { document(it) }

    private fun sort(command: Map<String, Any?>): Document? {
        val sort = command["sort"] as List<*>? ?: return null
        val ordered = Document()
        for (entry in sort) {
            val pair = entry as List<*>
            ordered.append(pair[0] as String, pair[1])
        }
        return ordered
    }

    private fun value(value: BsonValue?): Any? =
        if (value == null || value.isNull) null
        else DocumentCodec().decode(BsonDocument("value", value).asBsonReader(), DecoderContext.builder().build())["value"]

    private fun document(map: Map<*, *>): Document {
        val document = Document()
        for ((key, value) in map) document[key as String] = toBson(value)
        return document
    }

    private fun toBson(value: Any?): Any? {
        if (value is Map<*, *>) {
            val only = value.entries.singleOrNull()
            when (only?.key) {
                "\$oid" -> return ObjectId(only.value as String)
                "\$date" -> return Date.from(OffsetDateTime.parse(only.value as String).toInstant())
                "\$numberDecimal" -> return Decimal128(BigDecimal(only.value as String))
                "\$numberLong" -> return (only.value as String).toLong()
                "\$numberInt" -> return (only.value as String).toInt()
                "\$numberDouble" -> return (only.value as String).toDouble()
            }
            return document(value)
        }
        if (value is List<*>) return value.map { toBson(it) }
        return value
    }

    private fun plainId(id: Any?): Any? = if (id is ObjectId) id.toHexString() else id

    private fun fromBson(value: Any?): Any? = when (value) {
        is ObjectId -> mapOf("\$oid" to value.toHexString())
        is Date -> mapOf("\$date" to value.toInstant().toString())
        is Decimal128 -> mapOf("\$numberDecimal" to value.toString())
        is Map<*, *> -> value.entries.associateTo(LinkedHashMap<String, Any?>()) { (key, inner) -> key as String to fromBson(inner) }
        is List<*> -> value.map { fromBson(it) }
        else -> value
    }

    @Suppress("UNCHECKED_CAST")
    private fun row(document: Document): Map<String, Any?> = fromBson(document) as Map<String, Any?>
}
''';
