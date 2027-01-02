import Foundation
import Store

private typealias Doc = [String: Any?]

private struct Model {
    let fromStore: (Doc) throws -> Any
    let toStore: (Any) throws -> Doc
    let fromJson: (Doc) throws -> Any
    let toJson: (Any) throws -> Doc
}

private let models: [String: Model] = [
    "Customer": Model(
        fromStore: { try Customer.fromStore($0) },
        toStore: { try ($0 as! Customer).toStore() },
        fromJson: { try Customer.fromJson($0) },
        toJson: { ($0 as! Customer).toJson() }),
    "Appointment": Model(
        fromStore: { try Appointment.fromStore($0) },
        toStore: { try ($0 as! Appointment).toStore() },
        fromJson: { try Appointment.fromJson($0) },
        toJson: { ($0 as! Appointment).toJson() }),
    "Counter": Model(
        fromStore: { try Counter.fromStore($0) },
        toStore: { try ($0 as! Counter).toStore() },
        fromJson: { try Counter.fromJson($0) },
        toJson: { ($0 as! Counter).toJson() }),
]

private struct Case {
    let name: String
    let model: Model
    let store: Doc
    let toStore: Doc
    let json: Doc
}

private struct Failure: Error, CustomStringConvertible {
    let description: String
}

private func require<T>(_ value: T?, _ message: String) throws -> T {
    guard let present = value else { throw Failure(description: message) }
    return present
}

private func cases(_ section: String) throws -> [Case] {
    let path = ProcessInfo.processInfo.environment["FIXTURES"] ?? "../fixtures/store_cases.json"
    let table = try GraphLinkJson.decode(Data(contentsOf: URL(fileURLWithPath: path)))
    let list = try require(table[section] as? [Any?], "no section \(section)")
    if list.isEmpty { throw Failure(description: "empty section \(section)") }
    return try list.map { item in
        let c = try require(item as? Doc, "a case is not an object")
        let name = try require(c["name"] as? String, "a case has no name")
        let store = try require((c["store"] ?? c["json"]) as? Doc, "\(name): no document")
        return Case(
            name: name,
            model: try require((c["type"] as? String).flatMap { models[$0] }, "\(name): unknown type"),
            store: store,
            toStore: (c["toStore"] as? Doc) ?? store,
            json: (c["json"] as? Doc) ?? [:])
    }
}

/// Through JSON text, as an adapter or an API would see the map.
private func wire(_ value: Doc) throws -> Doc {
    untagLong(try GraphLinkJson.decode(GraphLinkJson.encode(value))) as! Doc
}

/// A number tag reads as its number, as the driver returns it.
private func untagLong(_ value: Any?) -> Any? {
    if let map = value as? [String: Any?] {
        if map.count == 1, let text = map["$glLong"] as? String, let number = Int64(text) { return number }
        if map.count == 1, let text = map["$glInt"] as? String, let number = Int64(text) { return number }
        if map.count == 1, let text = map["$glDouble"] as? String, let number = Double(text) { return number }
        return map.mapValues { untagLong($0) }
    }
    if let list = value as? [Any?] { return list.map { untagLong($0) } }
    return value
}

/// A missing key equals a null one; booleans are not numbers.
private func normalize(_ value: Any?) -> NSObject {
    guard let present = value, !(present is NSNull) else { return NSNull() }
    if let map = present as? Doc {
        let result = NSMutableDictionary()
        for (key, item) in map {
            let normalized = normalize(item)
            if !(normalized is NSNull) { result[key] = normalized }
        }
        return result
    }
    if let list = present as? [Any?] { return list.map { normalize($0) } as NSArray }
    if let number = present as? NSNumber, String(cString: number.objCType) == "c" {
        return ["bool", number.stringValue] as NSArray
    }
    return present as! NSObject
}

private func assertSame(_ expected: Doc, _ actual: Doc, _ message: String) throws {
    let wanted = normalize(try wire(expected))
    let got = normalize(try wire(actual))
    if !wanted.isEqual(got) {
        throw Failure(description: "\(message)\nexpected \(wanted)\nactual \(got)")
    }
}

private func expectFailure(_ message: String, kind: GLDbErrorKind, _ body: () throws -> Void) throws {
    do {
        try body()
    } catch let error as GLDbException {
        if error.kind != kind {
            throw Failure(description: "\(message): expected \(kind), got \(error.kind): \(error)")
        }
        return
    } catch {
        throw Failure(description: "\(message): expected a GLDbException, got \(type(of: error)): \(error)")
    }
    throw Failure(description: message)
}

private var passed = 0
private var failures: [String] = []

private func run(_ section: String, _ check: (Case) throws -> Void) {
    do {
        for c in try cases(section) {
            do {
                try check(c)
                passed += 1
            } catch {
                failures.append("\(section) / \(c.name): \(error)")
            }
        }
    } catch {
        failures.append("\(section): \(error)")
    }
}

run("cases") { c in
    let value = try c.model.fromStore(c.store)
    try assertSame(c.toStore, c.model.toStore(value), "toStore")
    try assertSame(c.json, c.model.toJson(value), "toJson")
    let again = try c.model.fromStore(c.model.toStore(value))
    try assertSame(c.toStore, c.model.toStore(again), "toStore twice")
    let fromJson = try c.model.fromJson(wire(c.model.toJson(value)))
    try assertSame(c.toStore, c.model.toStore(fromJson), "toStore after fromJson")
}

run("invalid") { c in
    try expectFailure("fromStore accepted the document", kind: .decode) { _ = try c.model.fromStore(c.store) }
}

run("unwritable") { c in
    let value = try c.model.fromJson(c.json)
    try expectFailure("the unknown value was stored", kind: .invalidArgument) { _ = try c.model.toStore(value) }
}

run("writable") { c in
    _ = try c.model.toStore(c.model.fromJson(c.json))
}

let numberChecks: [(String, () throws -> Void)] = [
    ("real of NaN", { _ = try GLStore.real(Double.nan) }),
    ("real of an infinity", { _ = try GLStore.real(Double.infinity) }),
    ("real of a negative infinity", { _ = try GLStore.real(-Double.infinity) }),
    ("wide of an unsigned value beyond 64 bits", { _ = try GLStore.wide(UInt64.max) }),
    ("whole of a fraction", { _ = try GLStore.whole(1.5) }),
]
for (name, body) in numberChecks {
    do {
        try expectFailure("\(name) was written", kind: .invalidArgument, body)
        passed += 1
    } catch {
        failures.append("numbers / \(name): \(error)")
    }
}

do {
    let nulls = try checkStoreNulls()
    passed += nulls.passed
    failures += nulls.failures
} catch {
    failures.append("nulls: \(error)")
}

failures.forEach { print("FAILED \($0)") }
print("\(passed) passed, \(failures.count) failed")
exit(failures.isEmpty ? 0 : 1)
