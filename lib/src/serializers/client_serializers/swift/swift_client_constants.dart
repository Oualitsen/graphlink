import 'package:graphlink/src/persisted_queries.dart';

const swiftClientException = 'GraphLinkException';
const swiftClientName = 'GraphLinkClient';

// ── Adapter ──────────────────────────────────────────────────────────────────

const swiftGraphLinkClientAdapter = '''
public typealias GraphLinkClientAdapter = (Data) async throws -> Data
''';

const swiftGraphLinkClientAdapterWithOperationName = '''
public typealias GraphLinkClientAdapter = (Data, String) async throws -> Data
''';

// ── JSON codec ──────────────────────────────────────────────────────────────
//
// Unlike Kotlin/Java/TS, there is no pluggable encoder/decoder interface —
// `JSONSerialization` is a concrete Foundation API, not a third-party codec
// choice, so `GraphLinkJson` is the one and only codec every generated
// `toJson`/`fromJson` and client file relies on.

const swiftGraphLinkJson = '''
public enum GraphLinkJson {
    public static func decode(_ data: Data) throws -> [String: Any?] {
        let obj = try JSONSerialization.jsonObject(with: data)
        return (obj as? [String: Any?]) ?? [:]
    }

    public static func encode(_ map: [String: Any?]) throws -> Data {
        try JSONSerialization.data(withJSONObject: normalize(map), options: [.sortedKeys])
    }

    /// `JSONSerialization` rejects Swift `nil` boxed inside `Any` — this
    /// substitutes `NSNull` recursively so nullable fields serialize as
    /// JSON `null` instead of crashing.
    static func normalize(_ value: Any?) -> Any {
        switch value {
        case nil: return NSNull()
        case let dict as [String: Any?]: return dict.mapValues(normalize)
        case let arr as [Any?]: return arr.map(normalize)
        case let v?: return v
        }
    }
}
''';

const swiftGraphLinkDecode = r'''
func glPresent(_ value: Any??) -> Any? {
    guard let outer = value, let inner = outer, !(inner is NSNull) else { return nil }
    return inner
}

func glIsBool(_ number: NSNumber) -> Bool {
    String(cString: number.objCType) == "c"
}

func glTypeName(_ value: Any) -> String {
    if let number = value as? NSNumber { return glIsBool(number) ? "Bool" : "number" }
    if value is String { return "String" }
    if value is [Any?] || value is [Any] { return "array" }
    if value is [String: Any?] || value is [String: Any] { return "object" }
    return String(describing: type(of: value))
}

func glRequired(_ value: Any??, _ path: String) throws -> Any {
    guard let present = glPresent(value) else { throw GraphLinkDecodeError("\(path): missing or null") }
    return present
}

func glExpected(_ expected: String, _ value: Any, _ path: String) -> GraphLinkDecodeError {
    GraphLinkDecodeError("\(path): expected \(expected), got \(glTypeName(value))")
}

func glString(_ value: Any??, _ path: String) throws -> String {
    let inner = try glRequired(value, path)
    guard let string = inner as? String else { throw glExpected("String", inner, path) }
    return string
}

func glBool(_ value: Any??, _ path: String) throws -> Bool {
    let inner = try glRequired(value, path)
    guard let number = inner as? NSNumber, glIsBool(number) else { throw glExpected("Bool", inner, path) }
    return number.boolValue
}

func glInt(_ value: Any??, _ path: String) throws -> Int {
    let inner = try glRequired(value, path)
    guard let number = inner as? NSNumber, !glIsBool(number) else { throw glExpected("Int", inner, path) }
    let integer = number.int64Value
    guard Double(integer) == number.doubleValue, let result = Int(exactly: integer) else {
        throw GraphLinkDecodeError("\(path): expected Int, got \(number)")
    }
    return result
}

func glDouble(_ value: Any??, _ path: String) throws -> Double {
    let inner = try glRequired(value, path)
    guard let number = inner as? NSNumber, !glIsBool(number) else { throw glExpected("Double", inner, path) }
    return number.doubleValue
}

func glMap(_ value: Any??, _ path: String) throws -> [String: Any?] {
    let inner = try glRequired(value, path)
    guard let map = inner as? [String: Any?] else { throw glExpected("object", inner, path) }
    return map
}

func glList(_ value: Any??, _ path: String) throws -> [Any?] {
    let inner = try glRequired(value, path)
    guard let list = inner as? [Any?] else { throw glExpected("array", inner, path) }
    return list
}

func glCast<T>(_ value: Any??, _ path: String, _ type: T.Type) throws -> T {
    let inner = try glRequired(value, path)
    guard let result = inner as? T else { throw glExpected("\(T.self)", inner, path) }
    return result
}

func glStringOrNil(_ value: Any??, _ path: String) throws -> String? {
    glPresent(value) == nil ? nil : try glString(value, path)
}

func glBoolOrNil(_ value: Any??, _ path: String) throws -> Bool? {
    glPresent(value) == nil ? nil : try glBool(value, path)
}

func glIntOrNil(_ value: Any??, _ path: String) throws -> Int? {
    glPresent(value) == nil ? nil : try glInt(value, path)
}

func glDoubleOrNil(_ value: Any??, _ path: String) throws -> Double? {
    glPresent(value) == nil ? nil : try glDouble(value, path)
}

func glMapOrNil(_ value: Any??, _ path: String) throws -> [String: Any?]? {
    glPresent(value) == nil ? nil : try glMap(value, path)
}

func glListOrNil(_ value: Any??, _ path: String) throws -> [Any?]? {
    glPresent(value) == nil ? nil : try glList(value, path)
}

func glCastOrNil<T>(_ value: Any??, _ path: String, _ type: T.Type) throws -> T? {
    glPresent(value) == nil ? nil : try glCast(value, path, type)
}
''';

// ── Cache store ──────────────────────────────────────────────────────────────
//
// Every method is `async` — not because the protocol requires concurrency,
// but so a single protocol covers both a synchronous conformer and the
// `actor`-based default (actor methods are implicitly async when called
// from outside the actor). Mirrors Kotlin's `GraphLinkCacheStore` shape.

const swiftGraphLinkCacheStore = '''
public protocol GraphLinkCacheStore: Sendable {
    func set(_ key: String, value: String) async
    func get(_ key: String) async -> String?
    func invalidate(_ key: String) async
    func invalidateAll() async
}
''';

const swiftInMemoryGraphLinkCacheStore = '''
public actor InMemoryGraphLinkCacheStore: GraphLinkCacheStore {
    private var store: [String: String] = [:]

    public init() {}

    public func set(_ key: String, value: String) {
        store[key] = value
    }

    public func get(_ key: String) -> String? {
        store[key]
    }

    public func invalidate(_ key: String) {
        store.removeValue(forKey: key)
    }

    public func invalidateAll() {
        store.removeAll()
    }
}
''';

// ── Cache metadata ────────────────────────────────────────────────────────────

const swiftGraphLinkCacheEntry = '''
public struct GraphLinkCacheEntry: Sendable {
    public let data: String
    public let expiry: Int
    public let stale: Bool

    public init(data: String, expiry: Int, stale: Bool = false) {
        self.data = data
        self.expiry = expiry
        self.stale = stale
    }

    public func isExpired() -> Bool {
        Int(Date().timeIntervalSince1970 * 1000) > expiry
    }

    public func asStale() -> GraphLinkCacheEntry {
        GraphLinkCacheEntry(data: data, expiry: expiry, stale: true)
    }

    public func toJson() -> [String: Any?] {
        ["data": data, "expiry": expiry]
    }

    public static func fromJson(_ map: [String: Any?]) throws -> GraphLinkCacheEntry {
        GraphLinkCacheEntry(
            data: try glString(map["data"], "GraphLinkCacheEntry.data"),
            expiry: try glInt(map["expiry"], "GraphLinkCacheEntry.expiry")
        )
    }
}
''';

const swiftGraphLinkTagEntry = '''
public struct GraphLinkTagEntry: Sendable {
    public var keys: Set<String>

    public init(keys: Set<String> = []) {
        self.keys = keys
    }

    public mutating func add(_ key: String) {
        keys.insert(key)
    }

    public mutating func remove(_ key: String) {
        keys.remove(key)
    }

    public func toJson() -> [String: Any?] {
        ["keys": Array(keys)]
    }

    public static func fromJson(_ map: [String: Any?]) -> GraphLinkTagEntry {
        let list = (map["keys"] as? [Any?])?.compactMap { \$0 as? String } ?? []
        return GraphLinkTagEntry(keys: Set(list))
    }

    public static func read(_ text: String) -> GraphLinkTagEntry {
        guard let map = try? GraphLinkJson.decode(text.data(using: .utf8) ?? Data()) else { return GraphLinkTagEntry() }
        return fromJson(map)
    }
}
''';

/// `cacheKey` is a plain throwing method, not a Kotlin-style `by lazy`
/// stored property — a lazily-mutated stored property on a `Sendable`
/// value type has no safe way to synchronize the first write under
/// concurrent access, whereas recomputing an FNV-1a hash over already-small
/// variable maps on demand is cheap enough not to need caching at all.
// See swiftGraphLinkPayload above for why @unchecked Sendable is used here.
const swiftGraphLinkPartialQuery = '''
public struct GraphLinkPartialQuery: @unchecked Sendable {
    public let query: String
    public let variables: [String: Any?]
    public let ttl: Int
    public let tags: [String]
    public let operationName: String
    public let elementKey: String
    public let fragmentNames: Set<String>
    public let argumentDeclarations: [String]
    public let staleIfOffline: Bool

    public init(
        query: String,
        variables: [String: Any?],
        ttl: Int,
        tags: [String],
        operationName: String,
        elementKey: String,
        fragmentNames: Set<String>,
        argumentDeclarations: [String],
        staleIfOffline: Bool
    ) {
        self.query = query
        self.variables = variables
        self.ttl = ttl
        self.tags = tags
        self.operationName = operationName
        self.elementKey = elementKey
        self.fragmentNames = fragmentNames
        self.argumentDeclarations = argumentDeclarations
        self.staleIfOffline = staleIfOffline
    }

    public func cacheKey() throws -> String {
        try GraphLinkPartialQuery.computeCacheKey(operationName, variables)
    }

    public static func computeCacheKey(_ operationName: String, _ variables: [String: Any?]) throws -> String {
        let encoded = try GraphLinkJson.encode(variables)
        let raw = operationName + ":" + (String(data: encoded, encoding: .utf8) ?? "")
        return GraphLinkPartialQuery.fnv1a(raw)
    }

    private static func fnv1a(_ input: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return String(hash)
    }
}
''';

// ── Exception ─────────────────────────────────────────────────────────────────
//
// GraphLinkError itself is not defined here — see the comment above
// swiftGraphLinkCacheEntry; it's a synthetic grammar type generated into
// Types/GraphLinkError.swift. GraphLinkException just wraps a list of it.

const swiftGraphLinkDecodeError = '''
public struct GraphLinkDecodeError: Error, Sendable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}
''';

const swiftGraphLinkException = '''
public struct GraphLinkException: Error, Sendable {
    public let errors: [GraphLinkError]

    public init(errors: [GraphLinkError]) {
        self.errors = errors
    }
}

$swiftGraphLinkDecodeError''';

// ── Resolver base ─────────────────────────────────────────────────────────────
//
// Mirrors Kotlin's `GraphLinkResolverBase` open class (see
// kotlin_client_serializer.dart's generateGraphLinkResolverBaseFile): the
// shared engine every generated `GraphLinkQueries`/`Mutations`/`Subscriptions`
// class subclasses. `GraphLinkQueries`/etc. use real Swift subclassing
// (`class GraphLinkQueries: GraphLinkResolverBase`) rather than composition —
// the most direct translation of Kotlin's `open class` inheritance.
//
// Per-tag locking: Kotlin uses one `ReentrantLock` per cache tag, pre-seeded
// from `grammar.getAllCacheTags()`. Swift has no lock primitive that's safe to
// hold across an `await` suspension point, so `GraphLinkTagLocks` (an actor)
// instead chains a `Task` per tag — each new tag-scoped operation awaits the
// previous one for that same tag before running, giving the same "only one
// mutation in flight per tag" guarantee without ever blocking a thread. No
// upfront tag list is needed: entries are created lazily on first use.
//
// `parseToObjectAndCache`/`executeFull`/`executeData`/`executeCached` mirror
// Kotlin's generic `<T : GraphLinkFullResponse>` methods using Swift's
// `<T: GraphLinkFullResponse>` protocol-constrained generics — `data`/`errors`
// FullResponse types and the `GraphLinkFullResponse` protocol already exist
// via the synthetic-type pipeline (Types/<Op>FullResponse.swift,
// Interfaces/GraphLinkFullResponse.swift), so no hand-written duplicate is
// needed here (same reasoning as swiftGraphLinkCacheEntry above).

String swiftGraphLinkResolverBase(bool withOpName, {bool persistedQueries = false, bool useGet = false}) => '''
actor GraphLinkTagLocks {
    private var chains: [String: Task<Void, Never>] = [:]

    func run<T: Sendable>(_ tag: String, _ operation: @Sendable @escaping () async throws -> T) async throws -> T {
        let previous = chains[tag]
        let box = Task<T, Error> {
            _ = await previous?.value
            return try await operation()
        }
        chains[tag] = Task { _ = try? await box.value }
        return try await box.value
    }
}

public final class GraphLinkEpochs: @unchecked Sendable {
    let tagLocks = GraphLinkTagLocks()
    private let lock = NSLock()
    private var counters: [String: Int] = [:]
    private struct Flight {
        let id: UUID
        let task: Task<Data, Error>
        var waiters: Int
    }

    private var flights: [String: Flight] = [:]

    public init() {}

    func shared(_ key: String, _ send: @escaping @Sendable () async throws -> Data) async throws -> Data {
        let (id, task) = join(key, send)
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            leave(key, id)
        }
    }

    private func join(_ key: String, _ send: @escaping @Sendable () async throws -> Data) -> (UUID, Task<Data, Error>) {
        lock.lock()
        defer { lock.unlock() }
        if var running = flights[key] {
            running.waiters += 1
            flights[key] = running
            return (running.id, running.task)
        }
        let id = UUID()
        let task = Task {
            defer { self.finish(key, id) }
            return try await send()
        }
        flights[key] = Flight(id: id, task: task, waiters: 1)
        return (id, task)
    }

    private func leave(_ key: String, _ id: UUID) {
        lock.lock()
        guard var flight = flights[key], flight.id == id else {
            lock.unlock()
            return
        }
        flight.waiters -= 1
        if flight.waiters <= 0 {
            flights[key] = nil
            lock.unlock()
            flight.task.cancel()
        } else {
            flights[key] = flight
            lock.unlock()
        }
    }

    private func finish(_ key: String, _ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        if flights[key]?.id == id { flights[key] = nil }
    }

    func bump(_ tag: String) {
        lock.lock()
        counters[tag, default: 0] += 1
        lock.unlock()
    }

    func value(_ tags: [String]) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return tags.reduce(counters["\\u{0000}all", default: 0]) { \$0 + counters[\$1, default: 0] }
    }
}

open class GraphLinkResolverBase: @unchecked Sendable {
    private let adapter: GraphLinkClientAdapter
    let fragmentMap: [String: String]
    let store: any GraphLinkCacheStore
    let epochs: GraphLinkEpochs
    private var tagLocks: GraphLinkTagLocks { epochs.tagLocks }${useGet ? '\n    private let getAdapter: GraphLinkClientAdapter?' : ''}${persistedQueries ? '\n    private let persisted = GraphLinkPersistedQueryState()' : ''}

    public init(adapter: @escaping GraphLinkClientAdapter, ${useGet ? 'getAdapter: GraphLinkClientAdapter? = nil, ' : ''}fragmentMap: [String: String], store: any GraphLinkCacheStore, epochs: GraphLinkEpochs = GraphLinkEpochs()) {
        self.epochs = epochs
        self.adapter = adapter${useGet ? '\n        self.getAdapter = getAdapter' : ''}
        self.fragmentMap = fragmentMap
        self.store = store
    }

${persistedQueries ? swiftPersistedCallAdapter(withOpName, useGet) : swiftPlainCallAdapter(withOpName)}

    func parseToObjectAndCache<T: GraphLinkFullResponse>(
        data: Data,
        cachedResponse: [String: Any?],
        parser: ([String: Any?]) throws -> T,
        remainingQueries: [GraphLinkPartialQuery],
        epochSnapshot: [Int],
        captureErrors: Bool
    ) async throws -> T {
        let result = try GraphLinkJson.decode(data)
        let rawData = result["data"] as? [String: Any?]
        var dataMap = rawData ?? [:]
        for (index, q) in remainingQueries.enumerated() {
            if q.ttl > 0, let inner = dataMap[q.elementKey], let value = inner {
                let cacheWrap: [String: Any?] = ["__gl_v__": value]
                let expiry = Int(Date().timeIntervalSince1970 * 1000) + q.ttl * 1000
                let cacheData = try GraphLinkJson.encode(cacheWrap)
                let entry = GraphLinkCacheEntry(data: String(data: cacheData, encoding: .utf8) ?? "", expiry: expiry)
                let entryData = try GraphLinkJson.encode(entry.toJson())
                try await glStoreIfCurrent(q.cacheKey(), value: String(data: entryData, encoding: .utf8) ?? "", tags: q.tags, epoch: epochSnapshot[index])
            }
        }
        for (k, v) in cachedResponse { dataMap[k] = v }
        var fullResponse: [String: Any?] = ["data": rawData != nil ? dataMap : nil]
        if result.keys.contains("errors") { fullResponse["errors"] = result["errors"] }
        let parsed = try parser(fullResponse)
        if captureErrors { return parsed }
        let errors = result["errors"] as? [Any?]
        if let errors, !errors.isEmpty {
            throw GraphLinkException(errors: parsed.errors ?? [])
        }
        return parsed
    }

    func executeFull<T: GraphLinkFullResponse>(
        query: String,
        fragmentNames: Set<String>,
        operationName: String,
        variables: [String: Any?],
        fromJson: ([String: Any?]) throws -> T
    ) async throws -> T {
        let fullQuery = assembleQuery(query, fragmentNames: fragmentNames)
        let payload = GraphLinkPayload(query: fullQuery, operationName: operationName, variables: variables)
        let responseData = try await glCallAdapter(payload)
        let decoded = try GraphLinkJson.decode(responseData)
        let errors = decoded["errors"] as? [Any?]
        if !(decoded["data"] is [String: Any?]) && (errors?.isEmpty ?? true) {
            throw GraphLinkException(errors: [GraphLinkError(message: "GraphQL response has no data", body: String(decoding: responseData, as: UTF8.self))])
        }
        return try fromJson(decoded)
    }

    func executeData<T: GraphLinkFullResponse>(
        query: String,
        fragmentNames: Set<String>,
        operationName: String,
        variables: [String: Any?],
        fromJson: ([String: Any?]) throws -> T
    ) async throws -> T {
        let decoded = try await executeFull(query: query, fragmentNames: fragmentNames, operationName: operationName, variables: variables, fromJson: fromJson)
        if let errors = decoded.errors, !errors.isEmpty {
            throw GraphLinkException(errors: errors)
        }
        return decoded
    }

    func executeCached<T: GraphLinkFullResponse>(
        partialQueries: [GraphLinkPartialQuery],
        operationName: String,
        directives: String,
        fromJson: ([String: Any?]) throws -> T,
        captureErrors: Bool
    ) async throws -> T {
        var responseMap: [String: Any?] = [:]
        var staleData: [String: Any?] = [:]
        for partQuery in partialQueries {
            if partQuery.ttl > 0 {
                if let entry = try? await getFromCache(partQuery.cacheKey(), tags: partQuery.tags, staleIfOffline: partQuery.staleIfOffline) {
                    let decoded = (try? GraphLinkJson.decode(entry.data.data(using: .utf8) ?? Data()))?["__gl_v__"]
                    if entry.stale {
                        staleData[partQuery.elementKey] = decoded ?? nil
                    } else {
                        responseMap[partQuery.elementKey] = decoded ?? nil
                    }
                }
            }
        }
        let remaining = partialQueries.filter { !responseMap.keys.contains(\$0.elementKey) }
        if remaining.isEmpty {
            let wrappedResponse: [String: Any?] = ["data": responseMap]
            return try fromJson(wrappedResponse)
        }
        let payload = buildPayload(remaining, operationName: operationName, directives: directives)
        let epochSnapshot = remaining.map { epochs.value(\$0.tags) }
        do {
            let responseData = try await glCallCached(payload, remaining, epochSnapshot)
            return try await parseToObjectAndCache(data: responseData, cachedResponse: responseMap, parser: fromJson, remainingQueries: remaining, epochSnapshot: epochSnapshot, captureErrors: captureErrors)
        } catch {
            for (k, v) in staleData { responseMap[k] = v }
            let remainingCount = partialQueries.filter { !responseMap.keys.contains(\$0.elementKey) }.count
            if remainingCount > 0 { throw error }
            let wrappedResponse: [String: Any?] = ["data": responseMap]
            return try fromJson(wrappedResponse)
        }
    }

    func glCallCached(_ payload: GraphLinkPayload, _ queries: [GraphLinkPartialQuery], _ snapshot: [Int]) async throws -> Data {
        if queries.contains(where: { \$0.ttl <= 0 }) { return try await glCallAdapter(payload) }
        let keys = try queries.map { try \$0.cacheKey() }.sorted().joined(separator: ",")
        let key = "\\u{0000}flight|\\(payload.operationName)|\\(keys)|\\(snapshot.reduce(0, +))"
        return try await epochs.shared(key) { try await self.glCallAdapter(payload) }
    }

    func getFromCache(_ key: String, tags: [String], staleIfOffline: Bool) async throws -> GraphLinkCacheEntry? {
        guard let result = await store.get(key) else { return nil }
        guard let entry = try? GraphLinkCacheEntry.fromJson(GraphLinkJson.decode(result.data(using: .utf8) ?? Data())) else {
            await store.invalidate(key)
            return nil
        }
        if entry.isExpired() {
            if staleIfOffline { return entry.asStale() }
            await store.invalidate(key)
            if !tags.isEmpty { try await removeKeyFromTags(key, tags: tags) }
            return nil
        }
        return entry
    }

    func invalidateAllEntries() async {
        epochs.bump("\\u{0000}all")
        try? await tagLocks.run("\\u{0000}all") { await self.store.invalidateAll() }
    }

    func invalidateByTags(_ tags: [String]) async throws {
        for tag in tags {
            epochs.bump(tag)
            try await tagLocks.run(tag) {
                let tKey = self.tagKey(tag)
                if let data = await self.store.get(tKey) {
                    let entry = GraphLinkTagEntry.read(data)
                    for k in entry.keys { await self.store.invalidate(k) }
                    await self.store.invalidate(tKey)
                }
            }
        }
    }

    func addKeyToTags(_ key: String, tags: [String]) async throws {
        for tag in tags {
            try await tagLocks.run(tag) {
                let tKey = self.tagKey(tag)
                var entry: GraphLinkTagEntry
                if let data = await self.store.get(tKey) {
                    entry = GraphLinkTagEntry.read(data)
                } else {
                    entry = GraphLinkTagEntry()
                }
                entry.add(key)
                let entryData = try GraphLinkJson.encode(entry.toJson())
                await self.store.set(tKey, value: String(data: entryData, encoding: .utf8) ?? "")
            }
        }
    }

    func glStoreIfCurrent(_ key: String, value: String, tags: [String], epoch: Int) async throws {
        let names = Array(Set(["\\u{0000}all"] + tags)).sorted()
        try await glStoreLocked(names[...], key, value, tags, epoch)
    }

    private func glStoreLocked(_ names: ArraySlice<String>, _ key: String, _ value: String, _ tags: [String], _ epoch: Int) async throws {
        guard let first = names.first else {
            guard epochs.value(tags) == epoch else { return }
            await store.set(key, value: value)
            for tag in tags {
                let tKey = tagKey(tag)
                var entry = GraphLinkTagEntry()
                if let data = await store.get(tKey) { entry = GraphLinkTagEntry.read(data) }
                entry.add(key)
                let entryData = try GraphLinkJson.encode(entry.toJson())
                await store.set(tKey, value: String(data: entryData, encoding: .utf8) ?? "")
            }
            return
        }
        try await tagLocks.run(first) { try await self.glStoreLocked(names.dropFirst(), key, value, tags, epoch) }
    }

    func removeKeyFromTags(_ key: String, tags: [String]) async throws {
        for tag in tags {
            try await tagLocks.run(tag) {
                let tKey = self.tagKey(tag)
                guard let data = await self.store.get(tKey) else { return }
                var entry = GraphLinkTagEntry.read(data)
                entry.remove(key)
                if entry.keys.isEmpty {
                    await self.store.invalidate(tKey)
                } else {
                    let entryData = try GraphLinkJson.encode(entry.toJson())
                    await self.store.set(tKey, value: String(data: entryData, encoding: .utf8) ?? "")
                }
            }
        }
    }

    private func tagKey(_ tag: String) -> String { "__tag__\\(tag)" }

    func buildPayload(_ partQueries: [GraphLinkPartialQuery], operationName: String, directives: String) -> GraphLinkPayload {
        var variables: [String: Any?] = [:]
        for q in partQueries { for (k, v) in q.variables { variables[k] = v } }
        var args: Set<String> = []
        for q in partQueries { args.formUnion(q.argumentDeclarations) }
        var queryBuilder = "query \\(operationName)"
        if !args.isEmpty {
            queryBuilder += "(" + args.joined(separator: ", ") + ")"
        }
        if !directives.isEmpty { queryBuilder += directives }
        queryBuilder += "{"
        for q in partQueries { queryBuilder += q.query + " " }
        queryBuilder += "}"
        var fragmentNames: Set<String> = []
        for q in partQueries { fragmentNames.formUnion(q.fragmentNames) }
        for fragName in fragmentNames {
            if let frag = fragmentMap[fragName] { queryBuilder += frag }
        }
        return GraphLinkPayload(query: queryBuilder, operationName: operationName, variables: variables)
    }

    func assembleQuery(_ query: String, fragmentNames: Set<String>) -> String {
        var buffer = query
        for name in fragmentNames {
            if let frag = fragmentMap[name] {
                buffer += "\\n" + frag
            }
        }
        return buffer
    }
}
''';

// ── Default HTTP adapter (URLSession) ────────────────────────────────────────
//
// No OkHttp-vs-JDK11-style choice the way Java/Kotlin have — `URLSession`
// is part of Foundation on every Apple platform plus Linux
// (swift-corelibs-foundation), so it's the only adapter, analogous to
// Java's `java11` default with no alternative ever generated.

// ── Upload ────────────────────────────────────────────────────────────────────
//
// Uploads are pulled lazily in 64 KiB chunks: from memory (`init(data:)`), from
// disk (`init(fileURL:)`) or from any async sequence (`init(length:chunks:)`).
// Nothing reads a file ahead of what URLSession has room to send.
const swiftGLUpload = r'''
public struct GLChunks: AsyncSequence, Sendable {
    public typealias Element = Data

    private let start: @Sendable () -> (() async throws -> Data?)

    public init(_ start: @escaping @Sendable () -> (() async throws -> Data?)) {
        self.start = start
    }

    public struct AsyncIterator: AsyncIteratorProtocol {
        fileprivate let pull: () async throws -> Data?

        public mutating func next() async throws -> Data? {
            try await pull()
        }
    }

    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(pull: start())
    }
}

private final class GLChunkCursor: @unchecked Sendable {
    var offset = 0
}

private final class GLFileChunks: @unchecked Sendable {
    private let handle: FileHandle

    init(_ url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
    }

    deinit {
        try? handle.close()
    }

    func next() throws -> Data? {
        guard let data = try handle.read(upToCount: 65536), !data.isEmpty else { return nil }
        return data
    }
}

public struct GLUpload: Sendable {
    public let mimeType: String
    public let filename: String?
    public let length: Int?
    private let source: @Sendable () -> GLChunks

    public init(data: Data, mimeType: String = "application/octet-stream", filename: String? = nil) {
        self.mimeType = mimeType
        self.filename = filename
        self.length = data.count
        self.source = {
            GLChunks {
                let cursor = GLChunkCursor()
                return {
                    guard cursor.offset < data.count else { return nil }
                    let end = min(cursor.offset + 65536, data.count)
                    defer { cursor.offset = end }
                    return data.subdata(in: cursor.offset..<end)
                }
            }
        }
    }

    public init(fileURL: URL, mimeType: String = "application/octet-stream", filename: String? = nil) throws {
        let size = try FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int
        self.mimeType = mimeType
        self.filename = filename ?? fileURL.lastPathComponent
        self.length = size
        self.source = {
            GLChunks {
                let reader = try? GLFileChunks(fileURL)
                return { try reader?.next() }
            }
        }
    }

    public init<S: AsyncSequence & Sendable>(
        length: Int?,
        mimeType: String = "application/octet-stream",
        filename: String? = nil,
        chunks: @escaping @Sendable () -> S
    ) where S.Element == Data {
        self.mimeType = mimeType
        self.filename = filename
        self.length = length
        self.source = {
            GLChunks {
                var iterator = chunks().makeAsyncIterator()
                return { try await iterator.next() }
            }
        }
    }

    public func chunks() -> GLChunks {
        source()
    }

    public func readAll() async throws -> Data {
        var out = Data()
        for try await chunk in chunks() { out.append(chunk) }
        return out
    }
}

public struct GLMultipartPart: Sendable {
    public let name: String
    public let value: String?
    public let file: GLUpload?
    public let mimeType: String?

    public init(name: String, value: String? = nil, file: GLUpload? = nil, mimeType: String? = nil) {
        self.name = name
        self.value = value
        self.file = file
        self.mimeType = mimeType
    }
}

public struct GLMultipartBody: Sendable {
    private enum Segment: Sendable {
        case bytes(Data)
        case file(GLUpload)
    }

    public let contentType: String
    public let length: Int?
    private let segments: [Segment]

    public init(parts: [GLMultipartPart]) {
        let boundary = "graphlink-" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        func quoted(_ text: String) -> String {
            text.replacingOccurrences(of: "\"", with: "%22")
                .replacingOccurrences(of: "\r", with: "%0D")
                .replacingOccurrences(of: "\n", with: "%0A")
        }
        var segments: [Segment] = []
        var total: Int? = 0
        func add(_ data: Data) {
            segments.append(.bytes(data))
            if let current = total { total = current + data.count }
        }
        for part in parts {
            var head = "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(quoted(part.name))\""
            if let file = part.file {
                head += "; filename=\"\(quoted(file.filename ?? part.name))\"\r\nContent-Type: \(file.mimeType)"
            } else if let mimeType = part.mimeType {
                head += "\r\nContent-Type: \(mimeType)"
            }
            add(Data((head + "\r\n\r\n").utf8))
            if let file = part.file {
                segments.append(.file(file))
                if let current = total, let size = file.length { total = current + size } else { total = nil }
            } else {
                add(Data((part.value ?? "").utf8))
            }
            add(Data("\r\n".utf8))
        }
        add(Data("--\(boundary)--\r\n".utf8))
        self.contentType = "multipart/form-data; boundary=\(boundary)"
        self.length = total
        self.segments = segments
    }

    public func chunks() -> GLChunks {
        let segments = self.segments
        return GLChunks {
            var index = 0
            var current: GLChunks.AsyncIterator?
            return {
                while true {
                    if var iterator = current {
                        if let chunk = try await iterator.next() {
                            current = iterator
                            return chunk
                        }
                        current = nil
                    }
                    guard index < segments.count else { return nil }
                    let segment = segments[index]
                    index += 1
                    switch segment {
                    case .bytes(let data): return data
                    case .file(let file): current = file.chunks().makeAsyncIterator()
                    }
                }
            }
        }
    }
}

public final class GLStreamedUpload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let chunks: GLChunks
    private let length: Int?
    private let onProgress: UploadProgressCallback?
    private var body = Data()
    private var pump: Task<Void, Never>?
    private var pumpError: Error?
    private var continuation: CheckedContinuation<(Data, URLResponse), Error>?
    private var task: URLSessionUploadTask?

    private init(chunks: GLChunks, length: Int?, onProgress: UploadProgressCallback?) {
        self.chunks = chunks
        self.length = length
        self.onProgress = onProgress
    }

    public static func send(
        _ request: URLRequest,
        chunks: GLChunks,
        length: Int?,
        session: URLSession,
        onProgress: UploadProgressCallback?
    ) async throws -> (Data, URLResponse) {
        if length == 0 { return try await session.upload(for: request, from: Data()) }
        var request = request
        if let length { request.setValue(String(length), forHTTPHeaderField: "Content-Length") }
        let upload = GLStreamedUpload(chunks: chunks, length: length, onProgress: onProgress)
        let task = session.uploadTask(withStreamedRequest: request)
        task.delegate = upload
        upload.task = task
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                upload.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        needNewBodyStream completionHandler: @escaping @Sendable (InputStream?) -> Void
    ) {
        pump?.cancel()
        var input: InputStream?
        var output: OutputStream?
        Stream.getBoundStreams(withBufferSize: 65536, inputStream: &input, outputStream: &output)
        guard let input, let output else {
            completionHandler(nil)
            return
        }
        let chunks = self.chunks
        pump = Task.detached { [weak self] in
            output.open()
            defer { output.close() }
            do {
                for try await chunk in chunks {
                    var offset = 0
                    while offset < chunk.count {
                        try Task.checkCancellation()
                        if output.hasSpaceAvailable {
                            let written = chunk.withUnsafeBytes { raw in
                                output.write(raw.bindMemory(to: UInt8.self).baseAddress!.advanced(by: offset), maxLength: chunk.count - offset)
                            }
                            if written < 0 { throw output.streamError ?? URLError(.networkConnectionLost) }
                            offset += written
                        } else {
                            try await Task.sleep(nanoseconds: 1_000_000)
                        }
                    }
                }
            } catch is CancellationError {
            } catch {
                self?.pumpError = error
                self?.task?.cancel()
            }
        }
        completionHandler(input)
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        if let onProgress, let length, length > 0 { onProgress(Int(totalBytesSent), length) }
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        body.append(data)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        pump?.cancel()
        let continuation = self.continuation
        self.continuation = nil
        if let failure = pumpError ?? error {
            continuation?.resume(throwing: failure)
        } else if let response = task.response {
            continuation?.resume(returning: (body, response))
        } else {
            continuation?.resume(throwing: URLError(.badServerResponse))
        }
    }
}
''';

const swiftUploadProgressCallback = '''
public typealias UploadProgressCallback = @Sendable (Int, Int) -> Void
''';

const swiftGraphLinkMultipartAdapter = '''
public typealias GraphLinkMultipartAdapter = (Data, Data, [String: GLUpload], UploadProgressCallback?) async throws -> Data
''';

const swiftDefaultGraphLinkURLSessionMultipartAdapter = r'''
public struct DefaultGraphLinkURLSessionMultipartAdapter: Sendable {
    private let url: URL
    private let headersProvider: (@Sendable () -> [String: String])?
    private let session: URLSession

    public init(url: URL, headersProvider: (@Sendable () -> [String: String])? = nil, session: URLSession = .shared) {
        self.url = url
        self.headersProvider = headersProvider
        self.session = session
    }

    public func executeMultipart(_ operations: Data, _ mapJson: Data, _ files: [String: GLUpload], _ onProgress: UploadProgressCallback?) async throws -> Data {
        var parts = [
            GLMultipartPart(name: "operations", value: String(decoding: operations, as: UTF8.self), mimeType: "application/json"),
            GLMultipartPart(name: "map", value: String(decoding: mapJson, as: UTF8.self), mimeType: "application/json"),
        ]
        for key in files.keys.sorted() { parts.append(GLMultipartPart(name: key, file: files[key])) }
        let body = GLMultipartBody(parts: parts)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(body.contentType, forHTTPHeaderField: "Content-Type")
        headersProvider?().forEach { request.setValue($1, forHTTPHeaderField: $0) }

        let (data, response) = try await GLStreamedUpload.send(request, chunks: body.chunks(), length: body.length, session: session, onProgress: onProgress)
        return try glCheckHttpStatus(response, data)
    }
}
''';

// ── WebSocket adapter (subscriptions) ───────────────────────────────────────────

const swiftGraphLinkWebSocketAdapter = '''
public protocol GraphLinkWebSocketAdapter: AnyObject, Sendable {
    func connect(onConnect: @escaping @Sendable () -> Void, onFailure: @escaping @Sendable (Error) -> Void)
    func sendMessage(_ message: String)
    func close()
    func setMessageListener(_ listener: @escaping @Sendable (String) -> Void)
    func setReconnectListener(_ onReconnect: @escaping @Sendable () -> Void)
    func setDisconnectListener(_ onDisconnect: @escaping @Sendable () -> Void)
    func connectionInitPayload() -> [String: Any?]?
}

public extension GraphLinkWebSocketAdapter {
    func setDisconnectListener(_ onDisconnect: @escaping @Sendable () -> Void) {}
    func connectionInitPayload() -> [String: Any?]? { nil }
}
''';

const swiftGraphlinkWsMessageTypes = '''
public enum GraphlinkWsMessageTypes {
    public static let connectionInit = "connection_init"
    public static let connectionAck = "connection_ack"
    public static let subscribe = "subscribe"
    public static let ping = "ping"
    public static let pong = "pong"
    public static let next = "next"
    public static let error = "error"
    public static let complete = "complete"
}
''';

// `GraphLinkAckStatus` is NOT defined here — it's a synthetic grammar enum
// (`enum GraphLinkAckStatus {none progress acknoledged}` in constants.dart's
// clientObjects) shared by every language, so it's already emitted into
// Enums/GraphLinkAckStatus.swift by the standard enum-generation pipeline.

// ── Default WebSocket adapter (URLSessionWebSocketTask) ─────────────────────────

const swiftDefaultGraphLinkWebSocketAdapter = '''
public final class DefaultGraphLinkWebSocketAdapter: GraphLinkWebSocketAdapter, @unchecked Sendable {
    private let url: URL
    private let headersProvider: (@Sendable () -> [String: String])?
    private let session: URLSession
    private let maxReconnectAttempts: Int?
    private let maxReconnectDelay: TimeInterval
    private let wsProtocols: [String]

    private let lock = NSLock()
    private var webSocketTask: URLSessionWebSocketTask?
    private var messageListener: (@Sendable (String) -> Void)?
    private var reconnectListener: (@Sendable () -> Void)?
    private var disconnectListener: (@Sendable () -> Void)?
    private var disposed = false
    private var reconnectAttempts = 0
    private static let fatalCloseCodes: Set<Int> = [4400, 4401, 4403, 4409]

    public init(
        url: URL,
        headersProvider: (@Sendable () -> [String: String])? = nil,
        session: URLSession = .shared,
        maxReconnectAttempts: Int? = 10,
        maxReconnectDelay: TimeInterval = 30,
        wsProtocols: [String] = ["graphql-transport-ws"]
    ) {
        self.url = url
        self.headersProvider = headersProvider
        self.session = session
        self.maxReconnectAttempts = maxReconnectAttempts
        self.maxReconnectDelay = maxReconnectDelay
        self.wsProtocols = wsProtocols
    }

    public func connect(onConnect: @escaping @Sendable () -> Void, onFailure: @escaping @Sendable (Error) -> Void) {
        lock.lock()
        disposed = false
        reconnectAttempts = 0
        lock.unlock()
        connectInternal(onConnect: onConnect, onFailure: onFailure)
    }

    private func connectInternal(onConnect: @escaping @Sendable () -> Void, onFailure: @escaping @Sendable (Error) -> Void) {
        var request = URLRequest(url: url)
        if !wsProtocols.isEmpty {
            request.setValue(wsProtocols.joined(separator: ", "), forHTTPHeaderField: "Sec-WebSocket-Protocol")
        }
        headersProvider?().forEach { request.setValue(\$1, forHTTPHeaderField: \$0) }
        let task = session.webSocketTask(with: request)
        lock.lock()
        webSocketTask = task
        lock.unlock()
        task.resume()
        onConnect()
        listen(task: task, onFailure: onFailure)
    }

    private func listen(task: URLSessionWebSocketTask, onFailure: @escaping @Sendable (Error) -> Void) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                self.lock.lock()
                self.reconnectAttempts = 0
                self.lock.unlock()
                switch message {
                case .string(let text): self.messageListener?(text)
                case .data(let data): self.messageListener?(String(data: data, encoding: .utf8) ?? "")
                @unknown default: break
                }
                self.listen(task: task, onFailure: onFailure)
            case .failure(let error):
                self.lock.lock()
                let wasDisposed = self.disposed
                self.lock.unlock()
                if wasDisposed { return }
                self.disconnectListener?()
                let code = task.closeCode.rawValue
                if Self.fatalCloseCodes.contains(code) {
                    onFailure(NSError(domain: "GraphLinkWebSocketAdapter", code: code, userInfo: [NSLocalizedDescriptionKey: "WebSocket closed by the server with code \\(code), not retrying", NSUnderlyingErrorKey: error]))
                } else {
                    self.scheduleReconnect(onFailure: onFailure)
                }
            }
        }
    }

    private func scheduleReconnect(onFailure: @escaping @Sendable (Error) -> Void) {
        lock.lock()
        if disposed { lock.unlock(); return }
        reconnectAttempts += 1
        let attempts = reconnectAttempts
        lock.unlock()
        if let max = maxReconnectAttempts, attempts > max {
            onFailure(NSError(domain: "GraphLinkWebSocketAdapter", code: -1, userInfo: [NSLocalizedDescriptionKey: "Max reconnect attempts reached"]))
            return
        }
        let baseDelay = min(1.0 * pow(2.0, Double(min(attempts - 1, 30))), maxReconnectDelay)
        let jitter = Double.random(in: 0...1)
        DispatchQueue.global().asyncAfter(deadline: .now() + baseDelay + jitter) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let wasDisposed = self.disposed
            self.lock.unlock()
            if wasDisposed { return }
            self.connectInternal(
                onConnect: {
                    self.reconnectListener?()
                },
                onFailure: onFailure
            )
        }
    }

    public func sendMessage(_ message: String) {
        lock.lock()
        let task = webSocketTask
        lock.unlock()
        task?.send(.string(message), completionHandler: { _ in })
    }

    public func close() {
        lock.lock()
        disposed = true
        let task = webSocketTask
        lock.unlock()
        task?.cancel(with: .normalClosure, reason: nil as Data?)
    }

    public func setMessageListener(_ listener: @escaping @Sendable (String) -> Void) {
        lock.lock(); messageListener = listener; lock.unlock()
    }

    public func setReconnectListener(_ onReconnect: @escaping @Sendable () -> Void) {
        lock.lock(); reconnectListener = onReconnect; lock.unlock()
    }

    public func setDisconnectListener(_ onDisconnect: @escaping @Sendable () -> Void) {
        lock.lock(); disconnectListener = onDisconnect; lock.unlock()
    }

    public func connectionInitPayload() -> [String: Any?]? {
        guard let headers = headersProvider?(), !headers.isEmpty else { return nil }
        return headers
    }
}
''';

// ── Subscription handler (AsyncThrowingStream-based) ────────────────────────────
//
// Mirrors Kotlin's `GraphLinkSubscriptionHandler` (`callbackFlow`-based), but
// stores the `AsyncThrowingStream.Continuation` per subscription id directly
// instead of a plain yield closure — that lets server "error"/"complete"
// messages call `continuation.finish(throwing:)` / `.finish()` precisely,
// rather than Kotlin's synthetic `"__gl_error__"` sentinel map key.

const swiftGraphLinkSubscriptionHandler = '''
public final class GraphLinkSubscriptionHandler: @unchecked Sendable {
    private let adapter: any GraphLinkWebSocketAdapter
    private let lock = NSLock()
    private var listeners: [String: AsyncThrowingStream<[String: Any?], Error>.Continuation] = [:]
    private var payloadsToHandle: [String: GraphLinkPayload] = [:]
    private var activePayloads: [String: GraphLinkPayload] = [:]
    private var ackStatus: GraphLinkAckStatus = .none
    private var ackGeneration = 0
    private static let ackTimeout: TimeInterval = 5

    public init(adapter: any GraphLinkWebSocketAdapter) {
        self.adapter = adapter
        self.adapter.setMessageListener { [weak self] msg in self?.onMessage(msg) }
        self.adapter.setReconnectListener { [weak self] in self?.handleReconnect() }
        self.adapter.setDisconnectListener { [weak self] in self?.invalidateAckTimeout() }
    }

    public func handle(_ payload: GraphLinkPayload) -> AsyncThrowingStream<[String: Any?], Error> {
        AsyncThrowingStream { continuation in
            let uuid = UUID().uuidString
            lock.lock()
            listeners[uuid] = continuation
            activePayloads[uuid] = payload
            lock.unlock()
            initConnection(id: uuid, payload: payload)
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.listeners.removeValue(forKey: uuid)
                self.activePayloads.removeValue(forKey: uuid)
                self.lock.unlock()
            }
        }
    }

    private func initConnection(id: String, payload: GraphLinkPayload) {
        var shouldConnect = false
        var shouldSend = false
        lock.lock()
        switch ackStatus {
        case .none:
            payloadsToHandle[id] = payload
            ackStatus = .progress
            shouldConnect = true
        case .progress:
            payloadsToHandle[id] = payload
        case .acknoledged:
            shouldSend = true
        }
        lock.unlock()
        if shouldConnect {
            armAckTimeout()
            adapter.connect(
                onConnect: { [weak self] in
                    guard let self else { return }
                    self.adapter.sendMessage(self.getConnectionInit(id))
                },
                onFailure: { [weak self] error in self?.notifyAllListenersOfError(error) }
            )
        } else if shouldSend {
            adapter.sendMessage(getSubscriptionMessage(id: id, payload: payload))
        }
    }

    private func invalidateAckTimeout() {
        lock.lock()
        ackGeneration += 1
        lock.unlock()
    }

    private func armAckTimeout() {
        lock.lock()
        ackGeneration += 1
        let generation = ackGeneration
        lock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.ackTimeout) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let waiting = self.ackStatus == .progress && self.ackGeneration == generation
            self.lock.unlock()
            if !waiting { return }
            self.adapter.close()
            self.notifyAllListenersOfError(NSError(domain: "GraphLinkSubscriptionHandler", code: -2, userInfo: [NSLocalizedDescriptionKey: "WebSocket server did not send connection_ack within \\(Int(Self.ackTimeout)) s"]))
        }
    }

    private func encodeMessage(_ map: [String: Any?]) -> String {
        (try? GraphLinkJson.encode(map)).flatMap { String(data: \$0, encoding: .utf8) } ?? "{}"
    }

    private func getConnectionInit(_ id: String) -> String {
        var msg: [String: Any?] = ["type": GraphlinkWsMessageTypes.connectionInit, "id": id]
        if let initPayload = adapter.connectionInitPayload() { msg["payload"] = initPayload }
        return encodeMessage(msg)
    }

    private func getSubscriptionMessage(id: String, payload: GraphLinkPayload) -> String {
        encodeMessage([
            "type": GraphlinkWsMessageTypes.subscribe,
            "id": id,
            "payload": [
                "query": payload.query,
                "operationName": payload.operationName,
                "variables": payload.variables,
            ] as [String: Any?],
        ])
    }

    private func getPongMessage(_ id: String?) -> String {
        encodeMessage(["type": GraphlinkWsMessageTypes.pong, "id": id])
    }

    private func onMessage(_ message: String) {
        guard let data = message.data(using: .utf8), let map = try? GraphLinkJson.decode(data) else { return }
        switch map["type"] as? String {
        case GraphlinkWsMessageTypes.connectionAck: handleConnectionAck()
        case GraphlinkWsMessageTypes.ping: adapter.sendMessage(getPongMessage(map["id"] as? String))
        case GraphlinkWsMessageTypes.next: handleNextMessage(map)
        case GraphlinkWsMessageTypes.error: handleError(map)
        case GraphlinkWsMessageTypes.complete: handleComplete(map["id"] as? String)
        default: break
        }
    }

    private func handleConnectionAck() {
        lock.lock()
        ackStatus = .acknoledged
        let entries = payloadsToHandle
        payloadsToHandle.removeAll()
        lock.unlock()
        for (id, payload) in entries { adapter.sendMessage(getSubscriptionMessage(id: id, payload: payload)) }
    }

    private func handleNextMessage(_ map: [String: Any?]) {
        guard let id = map["id"] as? String else { return }
        guard let payloadMap = map["payload"] as? [String: Any?], let data = payloadMap["data"] as? [String: Any?] else { return }
        lock.lock()
        let listener = listeners[id]
        lock.unlock()
        listener?.yield(data)
    }

    private func handleError(_ map: [String: Any?]) {
        guard let id = map["id"] as? String else { return }
        lock.lock()
        let listener = listeners.removeValue(forKey: id)
        activePayloads.removeValue(forKey: id)
        lock.unlock()
        let raw = map["payload"] ?? nil
        let items: [Any?] = (raw as? [Any?]) ?? (raw.map { [\$0] } ?? [])
        let errors = items.compactMap { item in (item as? [String: Any?]).flatMap { try? GraphLinkError.fromJson(\$0) } }
        listener?.finish(throwing: GraphLinkException(errors: errors.isEmpty ? [GraphLinkError(message: "Subscription error")] : errors))
    }

    private func handleComplete(_ id: String?) {
        guard let id else { return }
        lock.lock()
        let listener = listeners.removeValue(forKey: id)
        activePayloads.removeValue(forKey: id)
        lock.unlock()
        listener?.finish()
    }

    private func notifyAllListenersOfError(_ error: Error) {
        lock.lock()
        let snapshot = Array(listeners.values)
        listeners.removeAll()
        activePayloads.removeAll()
        payloadsToHandle.removeAll()
        ackStatus = .none
        lock.unlock()
        snapshot.forEach { \$0.finish(throwing: error) }
    }

    private func handleReconnect() {
        lock.lock()
        let snapshot = activePayloads
        ackStatus = snapshot.isEmpty ? .none : .progress
        for (k, v) in snapshot { payloadsToHandle[k] = v }
        let firstId = snapshot.keys.first
        lock.unlock()
        if let firstId {
            armAckTimeout()
            adapter.sendMessage(getConnectionInit(firstId))
        }
    }
}
''';

String swiftDefaultGraphLinkURLSessionAdapter(bool withOperationName) => '''
public struct DefaultGraphLinkURLSessionAdapter: Sendable {
    private let url: URL
    private let headersProvider: (@Sendable () -> [String: String])?
    private let session: URLSession

    public init(
        url: URL,
        headersProvider: (@Sendable () -> [String: String])? = nil,
        session: URLSession = .shared
    ) {
        self.url = url
        self.headersProvider = headersProvider
        self.session = session
    }

    public func execute(_ payload: Data${withOperationName ? ', _ operationName: String' : ''}) async throws -> Data {
        var request = URLRequest(url: ${withOperationName ? 'url.appending(queryItems: [URLQueryItem(name: "operationName", value: operationName)])' : 'url'})
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        headersProvider?().forEach { request.setValue(\$1, forHTTPHeaderField: \$0) }
        request.httpBody = payload
        let (data, response) = try await session.data(for: request)
        return try glCheckHttpStatus(response, data)
    }
}

func glCheckHttpStatus(_ response: URLResponse, _ data: Data) throws -> Data {
    guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return data }
    if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["errors"] != nil || json["data"] != nil {
        return data
    }
    let body = String(decoding: data, as: UTF8.self)
    throw GraphLinkException(errors: [GraphLinkError(message: "HTTP \\(http.statusCode): \\(body)", status: http.statusCode, body: body)])
}
''';

const swiftSha256 = r'''
public enum GraphLinkSha256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    private static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
        return (x >> n) | (x << (32 - n))
    }

    private static func word(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        let b0 = UInt32(bytes[at]) << 24
        let b1 = UInt32(bytes[at + 1]) << 16
        let b2 = UInt32(bytes[at + 2]) << 8
        let b3 = UInt32(bytes[at + 3])
        return b0 | b1 | b2 | b3
    }

    private static func hexWord(_ value: UInt32) -> String {
        let digits = String(value, radix: 16)
        return String(repeating: "0", count: 8 - digits.count) + digits
    }

    public static func hex(_ input: String) -> String {
        var bytes = Array(input.utf8)
        let bitLength = UInt64(bytes.count) * 8
        bytes.append(0x80)
        while bytes.count % 64 != 56 {
            bytes.append(0)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8((bitLength >> UInt64(shift)) & 0xFF))
        }

        var state: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var w = [UInt32](repeating: 0, count: 64)
        for offset in stride(from: 0, to: bytes.count, by: 64) {
            for i in 0..<16 {
                w[i] = word(bytes, offset + i * 4)
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = state[0], b = state[1], c = state[2], d = state[3]
            var e = state[4], f = state[5], g = state[6], h = state[7]
            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ (~e & g)
                let t1 = h &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let t2 = s0 &+ maj
                h = g
                g = f
                f = e
                e = d &+ t1
                d = c
                c = b
                b = a
                a = t1 &+ t2
            }
            let working = [a, b, c, d, e, f, g, h]
            for i in 0..<8 {
                state[i] = state[i] &+ working[i]
            }
        }
        return state.map { value in hexWord(value) }.joined()
    }
}
''';

const swiftPersistedQueries = """
public enum GraphLinkPersistedQueries {
    public static let minQueryLength = ${persistedQueryMinLength}
    public static let notFound = "PersistedQueryNotFound"
    public static let notSupported = "PersistedQueryNotSupported"

    public static func extensions(_ hash: String) -> [String: Any?] {
        ["persistedQuery": ["version": 1, "sha256Hash": hash] as [String: Any?]]
    }

    public static func failure(_ response: Data) -> String? {
        guard response.range(of: Data("PersistedQuery".utf8)) != nil
                || response.range(of: Data("PERSISTED_QUERY".utf8)) != nil,
              let decoded = try? GraphLinkJson.decode(response),
              let errors = decoded["errors"] as? [Any] else { return nil }
        for item in errors {
            guard let error = item as? [String: Any] else { continue }
            let message = error["message"] as? String
            let code = (error["extensions"] as? [String: Any])?["code"] as? String
            if message == notFound || code == "PERSISTED_QUERY_NOT_FOUND" { return notFound }
            if message == notSupported || code == "PERSISTED_QUERY_NOT_SUPPORTED" { return notSupported }
        }
        return nil
    }
}

final class GraphLinkPersistedQueryState: @unchecked Sendable {
    private let lock = NSLock()
    private var hashes: [String: String] = [:]
    private var persistedUnsupported = false
    private var getRefused = false

    func hash(for query: String) -> String {
        lock.withLock {
            if let cached = hashes[query] { return cached }
            let hash = GraphLinkSha256.hex(query)
            hashes[query] = hash
            return hash
        }
    }

    var unsupported: Bool {
        get { lock.withLock { persistedUnsupported } }
        set { lock.withLock { persistedUnsupported = newValue } }
    }

    var getUnsupported: Bool {
        get { lock.withLock { getRefused } }
        set { lock.withLock { getRefused = newValue } }
    }
}
""";

const swiftPersistedQueriesGet = '''
public struct GraphLinkGetNotSupported: Error {
    public let message: String?

    public init(message: String? = nil) {
        self.message = message
    }
}

public enum GraphLinkGetRequest {
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    private static func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    private static func json(_ map: [String: Any?]) throws -> String {
        String(decoding: try GraphLinkJson.encode(map), as: UTF8.self)
    }

    public static func queryString(_ payload: Data) throws -> String {
        let body = try GraphLinkJson.decode(payload)
        var parts: [String] = []
        if let operationName = body["operationName"] as? String {
            parts.append("operationName=" + escape(operationName))
        }
        if let variables = body["variables"] as? [String: Any?], !variables.isEmpty {
            parts.append("variables=" + escape(try json(variables)))
        }
        let extensions = (body["extensions"] as? [String: Any?]) ?? [:]
        parts.append("extensions=" + escape(try json(extensions)))
        return parts.joined(separator: "&")
    }
}
''';

String swiftDefaultGraphLinkURLSessionGetAdapter(bool withOperationName) => '''
public struct DefaultGraphLinkURLSessionGetAdapter: Sendable {
    private let url: URL
    private let headersProvider: (@Sendable () -> [String: String])?
    private let session: URLSession

    public init(
        url: URL,
        headersProvider: (@Sendable () -> [String: String])? = nil,
        session: URLSession = .shared
    ) {
        self.url = url
        self.headersProvider = headersProvider
        self.session = session
    }

    public func execute(_ payload: Data${withOperationName ? ', _ operationName: String' : ''}) async throws -> Data {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw URLError(.badURL) }
        let query = try GraphLinkGetRequest.queryString(payload)
        components.percentEncodedQuery = [components.percentEncodedQuery, query].compactMap { \$0 }.joined(separator: "&")
        guard let requestUrl = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: requestUrl)
        request.httpMethod = "GET"
        headersProvider?().forEach { request.setValue(\$1, forHTTPHeaderField: \$0) }
        let (data, response) = try await session.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 405 {
            throw GraphLinkGetNotSupported(message: "GET is not allowed")
        }
        return data
    }
}
''';

String swiftPlainCallAdapter(bool withOpName) => '''
    func glCallAdapter(_ payload: GraphLinkPayload) async throws -> Data {
        let body = try GraphLinkJson.encode(payload.toJson())
        return try await adapter(body${withOpName ? ', payload.operationName' : ''})
    }''';

String swiftPersistedCallAdapter(bool withOpName, bool useGet) => '''
    func glHash(_ query: String) -> String {
        persisted.hash(for: query)
    }

    private func glSend(_ body: [String: Any?]) async throws -> Data {
        let data = try GraphLinkJson.encode(body)
        return try await adapter(data${withOpName ? ', (body["operationName"] as? String) ?? ""' : ''})
    }
${useGet ? swiftGlSendHashOnly(withOpName) : ''}
    func glCallAdapter(_ payload: GraphLinkPayload) async throws -> Data {
        if persisted.unsupported || payload.query.utf8.count <= GraphLinkPersistedQueries.minQueryLength {
            return try await glSend(payload.toJson())
        }
        let extensions = GraphLinkPersistedQueries.extensions(glHash(payload.query))
        let hashOnly: [String: Any?] = [
            "operationName": payload.operationName,
            "variables": payload.variables,
            "extensions": extensions,
        ]
        let response = try await ${useGet ? 'glSendHashOnly(payload, hashOnly)' : 'glSend(hashOnly)'}
        guard let failure = GraphLinkPersistedQueries.failure(response) else { return response }
        var body = payload.toJson()
        if failure == GraphLinkPersistedQueries.notSupported {
            persisted.unsupported = true
        } else {
            body["extensions"] = extensions
        }
        return try await glSend(body)
    }''';

String swiftGlSendHashOnly(bool withOpName) => '''

    private func glSendHashOnly(_ payload: GraphLinkPayload, _ body: [String: Any?]) async throws -> Data {
        guard let getAdapter, !persisted.getUnsupported, !payload.query.hasPrefix("mutation") else {
            return try await glSend(body)
        }
        do {
            return try await getAdapter(try GraphLinkJson.encode(body)${withOpName ? ', (body["operationName"] as? String) ?? ""' : ''})
        } catch is GraphLinkGetNotSupported {
            persisted.getUnsupported = true
            return try await glSend(body)
        }
    }
''';


const swiftDomainError = r'''
open class GraphLinkDomainError: Error, @unchecked Sendable {
    public let message: String

    public init(message: String = "") {
        self.message = message
    }
}

extension GraphLinkDomainError: LocalizedError {
    public var errorDescription: String? { message.isEmpty ? String(describing: type(of: self)) : message }
}
''';

const swiftDomainMatcherHeader = r'''
public struct GraphLinkDomainMatcher {
    public let status: Int?
    public let field: [String]?
    public let value: String
    public let build: ([String: Any?], String) throws -> GraphLinkDomainError

    public init(status: Int? = nil, field: [String]?, value: String, build: @escaping ([String: Any?], String) throws -> GraphLinkDomainError) {
        self.status = status
        self.field = field
        self.value = value
        self.build = build
    }
''';

const swiftDomainMatcherGraphQl = r'''

    public static func resolve(_ error: Error, responseKey: String, matchers: [GraphLinkDomainMatcher]) -> Error {
        guard let exception = error as? GraphLinkException else { return error }
        for entry in exception.errors {
            guard let key = entry.path?.first as? String, key == responseKey else { continue }
            let extensions = entry.extensions ?? [:]
            for matcher in matchers {
                var found: Any? = ["message": entry.message, "extensions": extensions] as [String: Any?]
                for segment in matcher.field ?? [] {
                    found = (found as? [String: Any?])?[segment] ?? nil
                }
                guard let text = found as? String, text == matcher.value else { continue }
                if let typed = try? matcher.build(extensions, entry.message) {
                    return typed
                }
            }
        }
        return error
    }
''';

const swiftDomainMatcherRest = r'''

    public static func resolveRest(_ error: Error, matchers: [GraphLinkDomainMatcher]) -> Error {
        guard let failure = error as? RestError else { return error }
        var body: [String: Any?]?
        if let data = failure.body.data(using: .utf8),
           let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            body = object.mapValues { $0 as Any? }
        }
        for matcher in matchers {
            if let status = matcher.status, status != failure.status { continue }
            if let path = matcher.field {
                var found: Any? = body
                for segment in path {
                    found = (found as? [String: Any?])?[segment] ?? nil
                }
                guard let text = found as? String, text == matcher.value else { continue }
            }
            let message = (body?["message"] as? String) ?? ""
            if let typed = try? matcher.build(body ?? [:], message) {
                return typed
            }
        }
        return error
    }
''';

