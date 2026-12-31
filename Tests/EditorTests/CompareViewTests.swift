import AppKit
import GTCore
import SwiftUI
import Testing
@testable import GTShell

@Suite(.serialized) @MainActor struct CompareViewTests {
    private typealias Shell = ShellViewTests

    /// Stripes, so that zooming, moving and the divider can be seen.
    private static func image(_ color: NSColor, _ width: Int = 256, _ height: Int = 256) throws -> CGImage {
        let c = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        c.setFillColor(color.cgColor); c.fill(CGRect(x: 0, y: 0, width: width, height: height))
        c.setFillColor(NSColor.black.cgColor)
        for x in stride(from: 0, to: width, by: 32) { c.fill(CGRect(x: x, y: 0, width: 6, height: height)) }
        return try #require(c.makeImage())
    }
    private static let found = Comparison(
        settings: [.init("Made with", "Make a material from a picture", "Derive a material again with another recipe"), .init("Recipe: Normal strength", "1.2", "0.8")],
        results: [.init("Size", "2048 × 2048", "1024 × 1024"), .init("Maps: cavity: Made from", "albedo", "–")] + (0..<14).map { .init("Seams: Edge \($0)", "0.01\($0)", "0.02\($0)") })

    private static func model(_ found: Comparison = found) throws -> ShellModel {
        let m = Shell.model([Shell.asset("a", Shell.long), Shell.asset("b", "Moss"), Shell.asset("t", "Brick", "texture", from: ["a"])])
        let red = try image(.systemRed), blue = try image(.systemBlue)
        m.compare.maps = { _, _ in [.init(id: "albedo", name: "Albedo"), .init(id: "normal", name: "Normal")] }
        m.compare.picture = { asset, _ in asset.id == "a" ? red : blue }
        m.compare.differences = { _, _ in found }
        return m
    }
    private static func view(_ m: ShellModel, _ mode: CompareView.Mode) throws -> some View {
        CompareView(model: m, first: try #require(m.asset("a")), second: try #require(m.asset("b")), mode: mode)
    }
    /// How much of the picture is mostly red, and how much mostly blue.
    private static func colors(_ bitmap: NSBitmapImageRep) -> (red: Int, blue: Int) {
        var red = 0, blue = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 8) { for x in stride(from: 0, to: bitmap.pixelsWide, by: 8) {
            guard let c = bitmap.colorAt(x: x, y: y) else { continue }
            if c.redComponent > 0.7, c.blueComponent < 0.45, c.greenComponent < 0.45 { red += 1 }
            if c.blueComponent > 0.7, c.redComponent < 0.35 { blue += 1 }
        } }
        return (red, blue)
    }

    @Test func bothPicturesAreShown() async throws {
        for mode in [CompareView.Mode.beside, .divider] { for look in [Look.small, Look(dark: true), Look(width: 980, height: 620, japanese: true)] {
            let shown = Self.colors(try await picture("compare-\(mode.rawValue)-\(look.dark ? "dark" : look.japanese ? "japanese" : "light")", Self.view(Self.model(), mode), look))
            #expect(shown.red > 60 && shown.blue > 60, "\(mode) \(look): \(shown)")
        } }
    }

    @Test func theTableSaysWhatDiffers() async throws {
        _ = try await picture("compare-equal", CompareTable(first: "Brick", second: "Moss", found: Comparison()), Look(width: 700, height: 200))
        let report = Comparison(closeness: [.init("Mean PSNR", "36.4 dB"), .init("Normal", "33.1 dB, mean error 0.01, greatest error 0.2, 1.4°")])
        _ = try await picture("compare-report", CompareTable(first: "Brick", second: "Moss", found: report), Look(width: 700, height: 200, dark: true))
        #expect(Comparison().isEqual && !report.isEqual && !Comparison(problem: "No").isEqual)
        // Neither a long name nor a long value makes the table wider than its room.
        let long = Comparison(settings: [.init(Shell.long, Shell.long + Shell.long, Shell.long)])
        #expect(size(of: CompareTable(first: Shell.long, second: Shell.long, found: long), width: 700).width <= 700)
    }

    @Test func theOverlayComesAndGoesWithThePair() async throws {
        let m = try Self.model()
        #expect(Self.colors(try await picture("compare-none", Color.clear.overlay { CompareOverlay(model: m) }, .small)).red == 0)
        m.compare.pair = .init("a", "b")
        #expect(Self.colors(try await picture("compare-overlay", Color.clear.overlay { CompareOverlay(model: m) }, .small)).red > 60)
        // One of the two was removed.
        m.assets.removeAll { $0.id == "b" }
        #expect(Self.colors(try await picture("compare-gone", Color.clear.overlay { CompareOverlay(model: m) }, .small)).red == 0)
    }

    @Test func theMenuListsWhatFits() {
        var assets = [Shell.asset("m1", "Zinc"), Shell.asset("m2", "Brick"), Shell.asset("m3", "Gone", "material", .missing),
                      Shell.asset("t1", "Zinc small", "texture", from: ["m1"]), Shell.asset("t2", "Ash", "texture"), Shell.asset("t3", "Zinc large", "texture", from: ["m1"])]
        assets.append(ShellAsset(id: "l", name: "Linked", kind: "material", tool: "material", link: .init(path: "/x", isAllowed: false)))
        let m = Shell.model(assets)
        func ids(_ id: String) -> [String] { m.asset(id).map { m.comparable(with: $0).map(\.id) } ?? [] }
        #expect(ids("m1") == ["m2"] && ids("t1") == ["t3", "t2"])
        m.compare.mixed = [.init(made: "ntex", source: "material")]
        // The source first, then what has the same source, then the others.
        #expect(ids("t1") == ["m1", "t3", "t2"] && ids("m1") == ["t3", "t1", "m2"] && ids("m2") == ["m1"])
        #expect(ids("m3").isEmpty && ids("l").isEmpty)
    }

    @Test func eachModelHasItsOwnPair() {
        let a = ShellModel(), b = ShellModel()
        a.compare.pair = .init("x", "y")
        #expect(a.compare.pair != nil && b.compare.pair == nil)
    }

    // MARK: Zoom

    private let whole = CGSize(width: 400, height: 400), room = CGSize(width: 600, height: 400)

    @Test func thePictureFitsAndStaysInTheMiddle() {
        #expect(CompareZoom.fit(CGSize(width: 1024, height: 1024), in: room) == whole)
        #expect(CompareZoom.fit(.zero, in: room) == .zero)
        var zoom = CompareZoom()
        // Nothing to move while all of it is seen.
        zoom.pan(by: CGSize(width: 90, height: -40), size: whole, in: room)
        #expect(zoom == CompareZoom() && zoom.offset(of: whole, in: room) == .zero)
    }

    @Test func zoomingKeepsWhatIsUnderThePointer() {
        var zoom = CompareZoom()
        let point = CGPoint(x: 80, y: -60)
        /// Which part of the picture is at a point.
        func under(_ z: CompareZoom) -> CGPoint {
            let o = z.offset(of: whole, in: room)
            return CGPoint(x: (point.x - o.width) / (whole.width * z.scale), y: (point.y - o.height) / (whole.height * z.scale))
        }
        let before = under(zoom)
        zoom.zoom(to: 4, at: point, size: whole, in: room)
        let after = under(zoom)
        #expect(zoom.scale == 4 && abs(before.x - after.x) < 1e-9 && abs(before.y - after.y) < 1e-9)
        zoom.zoom(to: 900, size: whole, in: room)
        #expect(zoom.scale == 16)
        zoom.zoom(to: .nan, size: whole, in: room)
        zoom.zoom(to: 0, size: whole, in: room)
        #expect(zoom.scale == 1 && zoom.offset(of: whole, in: room) == .zero)
    }

    @Test func movingStopsAtTheEdge() {
        var zoom = CompareZoom()
        zoom.zoom(to: 2, size: whole, in: room)
        zoom.pan(by: CGSize(width: 10_000, height: 10_000), size: whole, in: room)
        // The left and upper edges of a picture 800 wide and high, in a room 600 × 400.
        let offset = zoom.offset(of: whole, in: room)
        #expect(abs(offset.width - 100) < 1e-6 && abs(offset.height - 200) < 1e-6)
        // The same place in a picture of another size: both show the same part.
        #expect(zoom.offset(of: CGSize(width: 800, height: 800), in: CGSize(width: 1200, height: 800)) == CGSize(width: offset.width * 2, height: offset.height * 2))
    }

    @Test func theDividerStopsAtTheEnds() {
        #expect(CompareDivider.moved(0.98, by: 0.05) == 1 && CompareDivider.moved(0.02, by: -0.05) == 0)
        #expect(abs(CompareDivider.moved(0.5, by: 0.05) - 0.55) < 1e-12)
    }
}
