import Foundation
import StoreNulls

private typealias Doc = [String: Any?]

/// Exact form, a null included: a number tag reads as its number, as the driver returns it.
private func plain(_ value: Any?) -> NSObject {
    if let map = value as? Doc {
        if map.count == 1, let tag = map.keys.first, ["$glLong", "$glInt", "$glDouble"].contains(tag),
            let text = map[tag] as? String, let number = Double(text) {
            return number as NSNumber
        }
        return map.mapValues { plain($0) } as NSDictionary
    }
    if let list = value as? [Any?] { return list.map { plain($0) } as NSArray }
    guard let present = value, !(present is NSNull) else { return NSNull() }
    return present as? NSObject ?? "\(present)" as NSString
}

private func exact(_ value: Doc) throws -> NSObject {
    plain(try GraphLinkJson.decode(GraphLinkJson.encode(value)))
}

func checkStoreNulls() throws -> (passed: Int, failures: [String]) {
    let data = try Data(contentsOf: URL(fileURLWithPath: "../fixtures/store_nulls_cases.json"))
    let table = try GraphLinkJson.decode(data)
    let list = table["cases"] as? [Any?] ?? []
    var passed = 0
    var failures: [String] = list.isEmpty ? ["nulls: no cases"] : []
    for item in list {
        guard let c = item as? Doc, let name = c["name"] as? String, let store = c["store"] as? Doc,
            let toStore = c["toStore"] as? Doc, let toJson = c["toJson"] as? Doc
        else {
            failures.append("nulls: a malformed case")
            continue
        }
        let stored: Doc
        let written: Doc
        if c["type"] as? String == "Customer" {
            let value = try Customer.fromStore(store)
            stored = try value.toStore()
            written = value.toJson()
        } else {
            let value = try Appointment.fromStore(store)
            stored = try value.toStore()
            written = value.toJson()
        }
        var same = true
        for (side, expected, actual) in [("toStore", toStore, stored), ("toJson", toJson, written)] {
            let wanted = try exact(expected)
            let got = try exact(actual)
            if !wanted.isEqual(got) {
                same = false
                failures.append("nulls / \(name): \(side)\nexpected \(wanted)\nactual \(got)")
            }
        }
        if same { passed += 1 }
    }
    return (passed, failures)
}
