@testable import JanusKit
import Testing

struct TorchTests {
    private func update(
        _ torch: inout TorchControl,
        hasTorch: Bool = true,
        isInUse: Bool = true,
        isRunning: Bool = true,
        isAvailable: Bool = true
    ) -> TorchState {
        torch.update(hasTorch: hasTorch, isInUse: isInUse, isRunning: isRunning, isAvailable: isAvailable)
    }

    @Test func itFollowsWhatIsWanted() {
        var torch = TorchControl()
        let before = update(&torch)
        torch.set(true)
        let on = update(&torch)
        torch.set(false)
        let off = update(&torch)
        #expect([before, on, off] == [.off, .on, .off])
    }

    @Test func withoutALightOrItsCameraThereIsNone() {
        var torch = TorchControl()
        torch.set(true)
        let noLight = update(&torch, hasTorch: false)
        #expect(noLight == .absent)
        torch.set(true)
        let otherCamera = update(&torch, isInUse: false)
        #expect(otherCamera == .absent)
        #expect(!torch.isWanted)
    }

    @Test func aLightThatWentOffStaysOff() {
        var torch = TorchControl()
        torch.set(true)
        let hot = update(&torch, isAvailable: false)
        let cooled = update(&torch)
        #expect([hot, cooled] == [.unavailable, .off])

        torch.set(true)
        let dead = update(&torch, isRunning: false)
        let running = update(&torch)
        #expect([dead, running] == [.off, .off])
    }
}
