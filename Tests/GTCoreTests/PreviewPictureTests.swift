import Foundation
import ImageIO
import Testing
@testable import GTCore

@Suite struct PreviewPictureTests {
    private typealias P = SIMD3<Float>
    private func pixel(_ png: Data, _ x: Int, _ y: Int) throws -> [UInt8] {
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let data = try #require(image.dataProvider?.data) as Data, i = y * image.bytesPerRow + x * image.bitsPerPixel / 8
        return Array(data[i..<i + 3])
    }

    @Test func theNearestIsOnTopWhateverComesFirst() throws {
        func picture(_ order: [(z: Float, color: P)]) throws -> Data {
            var canvas = PreviewPicture.Canvas(side: 16, background: .zero)
            for t in order { try canvas.triangle(P(0, 0, t.z), P(32, 0, t.z), P(0, 32, t.z), color: t.color) }
            return try canvas.png()
        }
        let red = (z: Float(0.2), color: P(1, 0, 0)), blue = (z: Float(0.6), color: P(0, 0, 1))
        #expect(try pixel(picture([red, blue]), 3, 3) == [255, 0, 0] && picture([red, blue]) == picture([blue, red]))
        // Too near, too far, and nothing at all are the background.
        #expect(try picture([(-0.1, P(1, 1, 1)), (1, P(1, 1, 1))]) == picture([]))
    }

    @Test func shadeRunsFromCornerToCorner() throws {
        var canvas = PreviewPicture.Canvas(side: 64, background: .zero)
        try canvas.triangle(P(0, 0, 0.5), P(128, 0, 0.5), P(0, 128, 0.5), color: P(1, 1, 1), shade: P(1, 0, 1))
        let png = try canvas.png()
        let left = try pixel(png, 1, 1)[0], right = try pixel(png, 60, 1)[0]
        #expect(left > 240 && right < left - 40)
    }

    /// Corners beyond what an Int can count, or that are no numbers, would end the whole program if they became pixels as they are.
    @Test func farCornersAndNoNumbersAreSafe() throws {
        var canvas = PreviewPicture.Canvas(side: 8, background: .zero)
        let empty = try canvas.png()
        for bad in [Float.nan, .infinity, -.infinity] {
            try canvas.triangle(P(bad, 0, 0.5), P(8, 0, 0.5), P(0, 8, 0.5), color: P(1, 1, 1))
            try canvas.triangle(P(0, 0, 0.5), P(8, bad, 0.5), P(0, 8, 0.5), color: P(1, 1, 1))
        }
        try canvas.triangle(P(1e30, 0, 0.5), P(1e30, 5, 0.5), P(2e30, 8, 0.5), color: P(1, 1, 1))
        try canvas.triangle(P(-90, 0, 0.5), P(-80, 5, 0.5), P(-70, 8, 0.5), color: P(1, 1, 1))
        #expect(try canvas.png() == empty)
        // One that reaches far out on all sides still covers the picture.
        try canvas.triangle(P(-1e10, -1e10, 0.5), P(1e10, -1e10, 0.5), P(0, 1e10, 0.5), color: P(1, 1, 1))
        #expect(try pixel(canvas.png(), 4, 4) == [255, 255, 255])
    }

    @Test func aStopEndsTheDrawing() async {
        let drawing = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try PreviewPicture.studio(corners: 3 * 4096, side: 8) { _ in (P(0, 0, 0), P(0, 0, 1), P(1, 1, 1)) }
        }
        await #expect(throws: CancellationError.self) { try await drawing.value }
    }

    @Test func largePicturesAreMadeSmaller() throws {
        let gray = Data(repeating: 128, count: 32 * 32 * 4), png = try PreviewPicture.png(rgba: gray, side: 32, maxPixel: 8)
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 8 && image.height == 8)
        #expect(throws: PreviewPicture.Failure.self) { try PreviewPicture.png(rgba: Data(), side: 32) }
    }
}
