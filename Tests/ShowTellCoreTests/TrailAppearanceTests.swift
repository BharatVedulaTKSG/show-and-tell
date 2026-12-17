import CoreGraphics
import PointerCore
import XCTest
@testable import ShowTellCore

final class TrailAppearanceTests: XCTestCase {
    func testDefaultIsEmberAtEightPointsThinnerThanBefore() {
        let appearance = TrailAppearance.default
        XCTAssertEqual(appearance.preset, .ember)
        XCTAssertEqual(appearance.width, 8)
        XCTAssertLessThan(appearance.lineWidth, 15, "noticeably thinner than the old 15 pt live line")
        XCTAssertEqual(appearance.glowWidth, appearance.lineWidth * 2)
    }

    func testEmberMatchesTheOriginalInk() {
        XCTAssertEqual(TrailAppearance.Preset.ember.start.ink, TrailInk.start)
        XCTAssertEqual(TrailAppearance.Preset.ember.end.ink, TrailInk.end)
        // And so the bands drawn for Ember are the ones drawn before trails had an appearance.
        XCTAssertEqual(TrailAppearance.default.bands(count: 12, maxOpacity: 0.68), TrailInk.bands(count: 12, maxOpacity: 0.68))
    }

    func testPresetsAreDistinctAndRecognised() {
        let all = TrailAppearance.Preset.allCases
        XCTAssertEqual(all.map(\.rawValue), ["ember", "ocean", "mint", "violet", "rose", "snow", "graphite"])
        XCTAssertEqual(Set(all.map(\.start)).count, all.count)
        XCTAssertEqual(Set(all.map(\.end)).count, all.count)
        for preset in all {
            let appearance = TrailAppearance(preset: preset, width: 12)
            XCTAssertEqual(appearance.preset, preset)
            XCTAssertEqual(appearance.width, 12)
            XCTAssertFalse(preset.title.isEmpty)
        }
    }

    func testWidthIsClamped() {
        XCTAssertEqual(TrailAppearance(preset: .ocean, width: 1).width, 4)
        XCTAssertEqual(TrailAppearance(preset: .ocean, width: 40).width, 16)
        XCTAssertEqual(TrailAppearance(preset: .ocean, width: .nan).width, TrailAppearance.defaultWidth)
        var appearance = TrailAppearance.default
        appearance.width = 99
        XCTAssertEqual(appearance.width, 16)
        XCTAssertEqual(appearance.withWidth(2).width, 4)
    }

    func testGlowScalesWithWidth() {
        let thin = TrailAppearance(preset: .mint, width: 4)
        let thick = TrailAppearance(preset: .mint, width: 16)
        XCTAssertEqual(thick.glowWidth / thin.glowWidth, 4, accuracy: 0.001)
        XCTAssertGreaterThan(thick.glowBlur, thin.glowBlur)
        XCTAssertEqual(TrailAppearance(preset: .ember, width: 15).glowBlur, 10, accuracy: 0.001, "today's blur at today's width")
    }

    func testCustomIsALighterToDeeperGradientEndingInThePickedColour() {
        let picked = TrailAppearance.RGB(red: 0.2, green: 0.4, blue: 0.8)
        let custom = TrailAppearance.custom(picked, width: 6)
        XCTAssertNil(custom.preset)
        XCTAssertEqual(custom.end, picked)
        XCTAssertEqual(custom.baseColor, picked)
        XCTAssertEqual(custom.width, 6)
        XCTAssertGreaterThan(custom.start.red, picked.red)
        XCTAssertGreaterThan(custom.start.green, picked.green)
        XCTAssertGreaterThan(custom.start.blue, picked.blue)
        // Same hue order: blue stays the strongest channel.
        XCTAssertGreaterThan(custom.start.blue, custom.start.red)
    }

    func testColourAtProgressRunsStartToEnd() {
        let appearance = TrailAppearance(preset: .violet)
        XCTAssertEqual(appearance.color(at: 0), appearance.start)
        XCTAssertEqual(appearance.color(at: 1), appearance.end)
        XCTAssertEqual(appearance.color(at: -3), appearance.start)
        let mid = appearance.color(at: 0.5)
        XCTAssertEqual(mid.red, (appearance.start.red + appearance.end.red) / 2, accuracy: 1e-9)
    }

    func testBandsUseTheAppearanceColours() {
        let snow = TrailAppearance(preset: .snow)
        let bands = snow.bands(count: 12, maxOpacity: 0.68)
        XCTAssertEqual(bands.count, 12)
        // The last band (the tip) is near-white for Snow, and nothing like Ember's amber.
        let tip = bands.last!.color
        XCTAssertGreaterThan(tip.blue, 0.9)
        XCTAssertNotEqual(bands, TrailAppearance.default.bands(count: 12, maxOpacity: 0.68))
    }

    func testCodingRoundTrips() throws {
        for appearance in TrailAppearance.Preset.allCases.map({ TrailAppearance(preset: $0, width: 5.5) })
            + [.custom(.init(red: 0.1, green: 0.9, blue: 0.3), width: 14)] {
            let data = try JSONEncoder().encode(appearance)
            XCTAssertEqual(try JSONDecoder().decode(TrailAppearance.self, from: data), appearance)
        }
    }

    func testDecodesPartialAndBadValuesWithDefaults() throws {
        func decode(_ json: String) throws -> TrailAppearance {
            try JSONDecoder().decode(TrailAppearance.self, from: Data(json.utf8))
        }
        XCTAssertEqual(try decode("{}"), .default)
        XCTAssertEqual(try decode(#"{"width": 12}"#), TrailAppearance(preset: .ember, width: 12))
        XCTAssertEqual(try decode(#"{"width": "thick", "start": 3}"#), .default)
        XCTAssertEqual(try decode(#"{"width": 100}"#).width, 16)
        let ocean = TrailAppearance.Preset.ocean
        let json = #"{"start": {"red": \#(ocean.start.red), "green": \#(ocean.start.green), "blue": \#(ocean.start.blue)}, "end": {"red": \#(ocean.end.red), "green": \#(ocean.end.green), "blue": \#(ocean.end.blue)}}"#
        XCTAssertEqual(try decode(json).preset, .ocean)
        // Out-of-range components are clamped; missing ones are 0.
        let odd = try decode(#"{"end": {"red": 2, "green": -1}}"#)
        XCTAssertEqual(odd.end, TrailAppearance.RGB(red: 1, green: 0, blue: 0))
    }

    func testRGBFromHex() {
        XCTAssertEqual(TrailAppearance.RGB(0xFF8000), TrailAppearance.RGB(red: 1, green: 128.0 / 255, blue: 0))
    }

    func testRendererDrawsIntoAContext() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 120, height: 60, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let points = (0...20).map { CGPoint(x: 10 + Double($0) * 5, y: 30 + sin(Double($0) / 3) * 10) }
        TrailRenderer.paint(points, in: context, appearance: .default, part: .glow)
        TrailRenderer.paint(points, in: context, appearance: .default, part: .line)
        let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        // Near the tip (x 110, y 30-ish) something opaque was drawn.
        var maxAlpha: UInt8 = 0
        for y in 15..<45 { for x in 100..<115 { maxAlpha = max(maxAlpha, data[y * context.bytesPerRow + x * 4 + 3]) } }
        XCTAssertGreaterThan(maxAlpha, 100)
    }
}
