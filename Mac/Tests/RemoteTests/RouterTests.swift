import Foundation
import Testing
@testable import Remote

@MainActor
struct RouterTests {
    let router = Router(demo: true, gate: Gate(demo: true))
    private func post(_ path: String, _ body: String = "{}") async -> Reply {
        await router.route(.POST, path, Data(body.utf8), device: Gate.demoID)
    }

    @Test func stopWorksWhilePaused() async {
        _ = await post("/command", #"{"instruction":"Go"}"#)
        router.enabled = false
        let before = router.generation
        #expect(await post("/command", #"{"instruction":"Go"}"#).status == .serviceUnavailable)
        #expect(await post("/stop").status == .ok)
        #expect(!router.demoRunning && router.generation == before + 1)
    }

    @Test func endingASessionInterruptsItsWork() async {
        let before = router.generation
        #expect(await post("/app/end").status == .ok)
        #expect(router.generation == before + 1)
    }

    @Test func aHungCallIsLeftBehind() async throws {
        var late = 0
        let slow = await limited(.milliseconds(40), late: { late += 1 }) { () -> Int in
            try? await Task.sleep(for: .milliseconds(160))
            return 1
        }
        guard case .late = slow else { Issue.record("should have given up"); return }
        try await Task.sleep(for: .milliseconds(300))
        #expect(late == 1)
        guard case .done(7) = await limited(.seconds(5), late: { late += 1 }, { 7 }) else { Issue.record("should have finished"); return }
        #expect(late == 1)
    }
}
