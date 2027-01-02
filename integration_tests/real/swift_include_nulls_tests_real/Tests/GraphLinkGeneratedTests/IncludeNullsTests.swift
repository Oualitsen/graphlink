import Foundation
import XCTest
import GraphLinkGenerated
import GraphLinkGeneratedWithNulls

private typealias Client = GraphLinkGenerated.GraphLinkClient
private typealias Color = GraphLinkGenerated.Color
private typealias AddressInput = GraphLinkGenerated.AddressInput
private typealias ProfileInput = GraphLinkGenerated.ProfileInput
private typealias ContactInput = GraphLinkGenerated.ContactInput
private typealias LookupInput = GraphLinkGenerated.LookupInput
private typealias DirectoryFieldArgs = GraphLinkGenerated.DirectoryFieldArgs
private typealias NullsClient = GraphLinkGeneratedWithNulls.GraphLinkClient

private let url = URL(string: "http://127.0.0.1:9903/graphql")!

private func report(_ text: String) throws -> NSDictionary {
    try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary)
}

private func assertReport(_ text: String, _ expected: [String: Any], file: StaticString = #filePath, line: UInt = #line) throws {
    XCTAssertEqual(try report(text), expected as NSDictionary, file: file, line: line)
}

private let address = ["street": "missing", "city": "null"]

final class IncludeNullsTests: XCTestCase {
    private let client = Client(adapter: GraphLinkGenerated.DefaultGraphLinkURLSessionAdapter(url: url).execute)
    private let nullsClient = NullsClient(adapter: GraphLinkGeneratedWithNulls.DefaultGraphLinkURLSessionAdapter(url: url).execute)

    private func profile(_ input: ProfileInput) async throws -> NSDictionary {
        try report(try await client.mutations.saveProfile(profile: input).saveProfile)
    }

    private func contact(_ input: ContactInput) async throws -> NSDictionary {
        try report(try await client.mutations.saveContact(contact: input).saveContact)
    }

    private func value(_ map: NSDictionary, _ key: String) -> NSObject? {
        map[key] as? NSObject
    }

    // MARK: inputs

    func test_aNullIsLeftOutByDefaultAndWrittenWithTheDirectiveOnTheField() async throws {
        let sent = try await profile(ProfileInput())
        XCTAssertEqual(sent, [
            "name": "missing",
            "age": "missing",
            "color": "missing",
            "tags": "missing",
            "address": "missing",
            "nickname": "null",
            "score": "null",
            "mood": "null",
            "aliases": "null",
            "home": "null",
        ] as NSDictionary)
    }

    func test_withTheDirectiveOnTheInputEveryNullIsWrittenButTheOptedOutOne() async throws {
        let sent = try await contact(ContactInput(reference: "r"))
        XCTAssertEqual(sent, [
            "reference": "r",
            "email": "null",
            "phone": "null",
            "fax": "missing",
            "color": "null",
            "labels": "null",
            "address": "null",
        ] as NSDictionary)
    }

    func test_aNestedInputFollowsItsOwnDirectives() async throws {
        let sent = try await profile(ProfileInput(address: AddressInput(), home: AddressInput()))
        XCTAssertEqual(value(sent, "address"), address as NSDictionary)
        XCTAssertEqual(value(sent, "home"), address as NSDictionary)
        let other = try await contact(ContactInput(reference: "r", address: AddressInput()))
        XCTAssertEqual(value(other, "address"), address as NSDictionary)
    }

    func test_valuesAreSentAsTheyAre() async throws {
        let sent = try await profile(ProfileInput(
            name: "ann",
            age: 3,
            color: .green,
            tags: ["a", "b"],
            address: AddressInput(street: "s", city: "c"),
            nickname: "an",
            score: 0,
            mood: .red,
            aliases: []
        ))
        XCTAssertEqual(sent, [
            "name": "ann",
            "age": 3,
            "color": "GREEN",
            "tags": ["a", "b"],
            "address": ["street": "s", "city": "c"],
            "nickname": "an",
            "score": 0,
            "mood": "RED",
            "aliases": [String](),
            "home": "null",
        ] as NSDictionary)
    }

    func test_aNullInsideAListIsWritten() async throws {
        let sent = try await contact(ContactInput(reference: "r", labels: ["a", nil]))
        XCTAssertEqual(value(sent, "labels"), ["a", NSNull()] as NSArray)
    }

    func test_aOneOfInputLeavesNullsOut() async throws {
        let sent = try await client.mutations.lookup(by: LookupInput(email: "e"))
        try assertReport(sent.lookup, ["email": "e", "phone": "missing"])
    }

    // MARK: arguments

    func test_aNullArgumentIsLeftOutUnlessTheSchemaArgumentCarriesTheDirective() async throws {
        let sent = try await client.queries.searchProfiles(id: "i")
        try assertReport(sent.searchProfiles,
                         ["term": "missing", "limit": "null", "color": "missing", "tags": "null", "filter": "missing", "id": "i"])
    }

    func test_argumentValuesAreSentAsTheyAre() async throws {
        let sent = try await client.queries.searchProfiles(
            term: "t", limit: 2, color: .red, tags: ["x"], filter: AddressInput(street: "s"), id: "i")
        try assertReport(sent.searchProfiles, [
            "term": "t",
            "limit": 2,
            "color": "RED",
            "tags": ["x"],
            "filter": ["street": "s", "city": "null"],
            "id": "i",
        ])
    }

    func test_aHandWrittenOperationFollowsTheConfigOnly() async throws {
        let sent = try report(try await client.queries.searchByHand(id: "i").searchProfiles)
        XCTAssertEqual(value(sent, "term"), "missing" as NSString)
        XCTAssertEqual(value(sent, "limit"), "missing" as NSString)
    }

    func test_aCachedQueryDoesNotBringALeftOutVariableBack() async throws {
        let sent = try await client.queries.cachedSearch(id: "i")
        try assertReport(sent.cachedSearch, ["term": "missing", "limit": "null", "id": "i"])
    }

    func test_argumentsGroupedIntoAnInputKeepTheirDirective() async throws {
        let absent = try await client.queries.directory()
        try assertReport(absent.directory.entries, ["entriesFilter": "missing", "entriesPage": "missing"])
        let empty = try await client.queries.directory(fieldArgs: DirectoryFieldArgs())
        try assertReport(empty.directory.entries, ["entriesFilter": "missing", "entriesPage": "null"])
    }

    // MARK: the same schema with includeNulls

    func test_withIncludeNullsEveryNullableFieldIsWritten() async throws {
        let nested = ["street": "null", "city": "null"]
        let sent = try await nullsClient.mutations.saveProfile(
            profile: GraphLinkGeneratedWithNulls.ProfileInput(address: GraphLinkGeneratedWithNulls.AddressInput()))
        try assertReport(sent.saveProfile, [
            "name": "null",
            "age": "null",
            "color": "null",
            "tags": "null",
            "address": nested,
            "nickname": "null",
            "score": "null",
            "mood": "null",
            "aliases": "null",
            "home": "null",
        ])
    }

    func test_withIncludeNullsAFieldWithIfFalseIsStillLeftOut() async throws {
        let sent = try await nullsClient.mutations.saveContact(contact: GraphLinkGeneratedWithNulls.ContactInput(reference: "r"))
        let received = try report(sent.saveContact)
        XCTAssertEqual(value(received, "fax"), "missing" as NSString)
        XCTAssertEqual(value(received, "email"), "null" as NSString)
    }

    func test_withIncludeNullsAOneOfInputStillLeavesNullsOut() async throws {
        let sent = try await nullsClient.mutations.lookup(by: GraphLinkGeneratedWithNulls.LookupInput(phone: "p"))
        try assertReport(sent.lookup, ["email": "missing", "phone": "p"])
    }

    func test_withIncludeNullsEveryNullableArgumentIsWritten() async throws {
        let nulls = ["term": "null", "limit": "null", "color": "null", "tags": "null", "filter": "null", "id": "i"]
        try assertReport(try await nullsClient.queries.searchProfiles(id: "i").searchProfiles, nulls)
        let byHand = try report(try await nullsClient.queries.searchByHand(id: "i").searchProfiles)
        XCTAssertEqual(value(byHand, "term"), "null" as NSString)
        XCTAssertEqual(value(byHand, "limit"), "null" as NSString)
        try assertReport(try await nullsClient.queries.cachedSearch(id: "i").cachedSearch, ["term": "null", "limit": "null", "id": "i"])
        let entries = try await nullsClient.queries.directory(fieldArgs: GraphLinkGeneratedWithNulls.DirectoryFieldArgs())
        try assertReport(entries.directory.entries, ["entriesFilter": "null", "entriesPage": "null"])
    }

    // MARK: arguments with a default

    func test_aNullIsSentWithTheDirectiveAndMeansTheDefaultWithoutIt() async throws {
        let sent = try await client.queries.withDefaults(limit: nil, plain: nil, tags: nil, plainTags: nil, id: "i")
        try assertReport(sent.withDefaults, ["limit": "null", "plain": "missing", "tags": "null", "plainTags": "missing", "id": "i"])
        let grouped = try await client.queries.catalog(fieldArgs: GraphLinkGenerated.CatalogFieldArgs(itemsSize: nil))
        try assertReport(grouped.catalog.items, ["itemsSize": "null"])
    }

    func test_anArgumentLeftOutTakesItsDefault() async throws {
        let sent = try await client.queries.withDefaults(id: "i")
        try assertReport(sent.withDefaults, ["limit": 10, "plain": 10, "tags": ["a"], "plainTags": ["a"], "id": "i"])
    }

    // MARK: variables of a hand written operation

    func test_handWrittenVariablesFollowTheirOwnDirective() async throws {
        let sent = try await client.queries.searchWithDirectives(tags: nil, id: "i")
        try assertReport(sent.searchProfiles, [
            "term": "null", "limit": "missing", "color": "missing", "tags": "null", "filter": "null", "id": "i",
        ])
        let values = try await client.queries.searchWithDirectives(term: "t", color: Color.red, filter: AddressInput(), id: "i")
        try assertReport(values.searchProfiles, [
            "term": "t", "limit": "missing", "color": "RED", "tags": ["a"], "filter": address, "id": "i",
        ])
    }

    func test_handWrittenVariablesFollowTheirDirectiveInACachedQuery() async throws {
        let sent = try await client.queries.cachedWithDirectives(id: "i")
        try assertReport(sent.cachedSearch, ["term": "null", "limit": "missing", "id": "i"])
    }

    func test_handWrittenVariablesOptOutOfIncludeNulls() async throws {
        let sent = try await nullsClient.queries.searchWithDirectives(tags: nil, id: "i")
        try assertReport(sent.searchProfiles, [
            "term": "null", "limit": "null", "color": "missing", "tags": "null", "filter": "null", "id": "i",
        ])
    }
}
