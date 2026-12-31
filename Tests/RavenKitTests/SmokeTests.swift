import Testing
@testable import RavenKit

@Test func reactionIDIsItsKey() {
    #expect(Reaction(value: "👍", key: "👍", userIDs: []).id == "👍")
}
