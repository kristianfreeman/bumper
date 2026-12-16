@testable import AppCore
import JellyfinAPI
import Testing

/// Picture fetches take turns: the newest on-screen one first, a card that
/// scrolled away leaves the queue, and pictures wait for a page's metadata.
@Suite("Fetch gate")
struct FetchGateTests {
    /// Waits until `n` fetches are queued (each `enter` is a hop onto the actor).
    private func queued(_ gate: FetchGate, _ n: Int) async {
        while await gate.waiting < n { await Task.yield() }
    }

    @Test func theNewestOnScreenGoesFirst() async throws {
        let gate = FetchGate(limit: 1, busyLimit: 1, traffic: MetadataTraffic())
        try await gate.enter(urgent: true)
        let order = Order()
        let a = Task { try await gate.enter(urgent: true); await order.add("a") }
        await queued(gate, 1)
        let b = Task { try await gate.enter(urgent: true); await order.add("b") }
        await queued(gate, 2)
        await gate.leave()
        try await b.value
        await gate.leave()
        try await a.value
        #expect(await order.names == ["b", "a"])
    }

    @Test func aCardThatScrolledAwayLeavesTheQueue() async throws {
        let gate = FetchGate(limit: 1, busyLimit: 1, traffic: MetadataTraffic())
        try await gate.enter(urgent: true)
        let gone = Task { try await gate.enter(urgent: true) }
        await queued(gate, 1)
        gone.cancel()
        await #expect(throws: CancellationError.self) { try await gone.value }
        #expect(await gate.waiting == 0)
    }

    @Test func prefetchesWaitForMetadata() async throws {
        let traffic = MetadataTraffic()
        let gate = FetchGate(limit: 4, busyLimit: 1, traffic: traffic)
        traffic.begin()
        let prefetch = Task { try await gate.enter(urgent: false) }
        await queued(gate, 1)
        traffic.end()
        await gate.pump()
        try await prefetch.value
        #expect(await gate.waiting == 0)
    }

    @Test func backgroundWorkDoesNotMarkMetadataTrafficBusy() async {
        #expect(!MetadataTraffic.isBackground)
        let wasBackground = await MetadataTraffic.asBackground {
            MetadataTraffic.isBackground
        }
        #expect(wasBackground)
        #expect(!MetadataTraffic.isBackground)
    }

    private actor Order {
        var names: [String] = []
        func add(_ name: String) { names.append(name) }
    }
}
