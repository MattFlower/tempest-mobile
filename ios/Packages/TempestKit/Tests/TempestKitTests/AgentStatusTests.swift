import Foundation
import Testing

@testable import TempestKit

struct AgentStatusTests {
    @Test(arguments: [
        ("working", AgentStatus.working),
        ("needsInput", .needsInput),
        ("finishedUnseen", .finishedUnseen),
        ("idle", .idle),
        ("exited", .exited),
    ])
    func decodesKnownStatuses(raw: String, expected: AgentStatus) throws {
        let decoded = try JSONDecoder().decode(AgentStatus.self, from: Data("\"\(raw)\"".utf8))
        #expect(decoded == expected)
    }

    @Test func unknownStatusDecodesWithoutFailing() throws {
        let decoded = try JSONDecoder().decode(
            AgentStatus.self, from: Data(#""compacting""#.utf8))
        #expect(decoded == .unknown("compacting"))
    }

    @Test func roundTripsUnknownStatus() throws {
        let data = try JSONEncoder().encode(AgentStatus.unknown("compacting"))
        #expect(String(decoding: data, as: UTF8.self) == #""compacting""#)
    }
}
