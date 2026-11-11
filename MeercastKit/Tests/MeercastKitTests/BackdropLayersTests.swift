import Testing

@testable import MeercastKit

@Suite
struct BackdropLayersTests {
    @Test func drawsTheNewBackdropOverTheSettledOneUntilItSettles() {
        var layers = BackdropLayers<String>()

        layers.request("A")
        layers.didSettle("A")
        layers.request("B")
        #expect(layers.layers == ["A", "B"])

        layers.didSettle("B")
        #expect(layers.layers == ["B"])
    }

    @Test func keepsTheSettledBackdropThroughRapidRequests() {
        var layers = BackdropLayers<String>()

        layers.request("A")
        layers.didSettle("A")
        layers.request("B")
        layers.request("C")
        #expect(layers.layers == ["A", "C"])

        // B loads after C was asked for: it is no longer shown.
        layers.didSettle("B")
        #expect(layers.layers == ["A", "C"])

        layers.didSettle("C")
        #expect(layers.layers == ["C"])
    }

    @Test func returningToTheSettledBackdropDropsThePendingOne() {
        var layers = BackdropLayers<String>()

        layers.request("A")
        layers.didSettle("A")
        layers.request("B")
        layers.request("A")
        #expect(layers.layers == ["A"])

        layers.didSettle("B")
        #expect(layers.layers == ["A"])
    }

    @Test func returningToTheSameBackdropKeepsItPending() {
        var layers = BackdropLayers<String>()

        layers.request("A")
        layers.request("A")
        #expect(layers.layers == ["A"])

        layers.didSettle("A")
        #expect(layers.layers == ["A"])
    }

    @Test func clearsEverythingWithoutABackdrop() {
        var layers = BackdropLayers<String>()

        layers.request("A")
        layers.didSettle("A")
        layers.request("B")
        layers.request(nil)
        #expect(layers.layers.isEmpty)
    }
}
