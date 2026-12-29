//
//  ScreenshotRoundedCornersTests.swift
//  RockshotTests
//

import ImageIO
import XCTest
@testable import Rockshot

@MainActor
final class ScreenshotRoundedCornersTests: XCTestCase {
  func testFrameKeepsNativePixelsAndHasSymmetricSoftShadowAtBothScales() throws {
    for scale in [1, 2] {
      let inset = 18 * scale
      let source = try XCTUnwrap(TestImageFactory.verticalEdge(
        width: 361 * scale, height: 239 * scale, edgeX: 97 * scale
      ))
      let image = try XCTUnwrap(ScreenshotRoundedCorners.render(source, scaleFactor: CGFloat(scale)))
      XCTAssertEqual(image.width, source.width + 2 * inset)
      XCTAssertEqual(image.height, source.height + 2 * inset)
      let pixels = TestImageFactory.rgbaRows(of: image, rowCount: image.height)
      func alpha(_ x: Int, _ y: Int) -> Int { Int(pixels[4 * (image.width * y + x) + 3]) }

      for x in [0, image.width - 1] {
        for y in [0, image.height - 1] {
          XCTAssertEqual(alpha(x, y), 0)
        }
      }
      XCTAssertLessThan(alpha(inset, inset), 40)
      XCTAssertEqual(alpha(inset + 6 * scale, inset + 6 * scale), 255)
      let midX = image.width / 2
      let midY = image.height / 2
      let edge = alpha(inset - 1, midY)
      XCTAssertEqual(edge, 37, accuracy: 4)
      XCTAssertEqual(alpha(image.width - inset, midY), edge, accuracy: 2)
      XCTAssertEqual(alpha(midX, inset - 1), edge, accuracy: 2)
      XCTAssertEqual(alpha(midX, image.height - inset), edge, accuracy: 2)
      XCTAssertLessThan(alpha(0, midY), alpha(inset / 2, midY))
      XCTAssertLessThan(alpha(inset / 2, midY), edge)
      XCTAssertEqual(alpha(inset, midY), 255)
      let boundary = 4 * (image.width * midY + inset + 97 * scale)
      XCTAssertEqual(Array(pixels[(boundary - 4)..<(boundary + 4)]), [0, 0, 0, 255, 255, 255, 255, 255])
    }
  }

  func testNarrowAndLongCapturesKeepSourceAlphaAndContinuousEdges() throws {
    for (width, height) in [(1, 1), (53, 36), (59, 1701), (1701, 59)] {
      let source = try XCTUnwrap(TestImageFactory.solidColor(width: width, height: height, alpha: 160))
      let image = try XCTUnwrap(ScreenshotRoundedCorners.render(source, scaleFactor: 2))
      let pixels = TestImageFactory.rgbaRows(of: image, rowCount: image.height)
      func alpha(_ x: Int, _ y: Int) -> UInt8 { pixels[4 * (image.width * y + x) + 3] }

      XCTAssertEqual(image.width, width + 72)
      XCTAssertEqual(image.height, height + 72)
      guard width > 1 else { continue }
      XCTAssertEqual(alpha(image.width / 2, image.height / 2), 160)
      for y in 36..<(image.height - 36) {
        XCTAssertGreaterThan(alpha(35, y), 0)
      }
      for x in 36..<(image.width - 36) {
        XCTAssertGreaterThan(alpha(x, 35), 0)
      }
    }
  }

  func testSavedPNGAndClipboardCacheUseTheSameFramedPixelsAndScale() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try XCTUnwrap(TestImageFactory.solidColor(width: 400, height: 300))
    for enabled in [true, false] {
      let result = await ScreenCaptureManager.shared.saveProcessedImage(
        source, to: directory, format: .png, scaleFactor: 2,
        roundedCorners: enabled, emitCompletion: false
      )
      guard case .success(let url) = result else { return XCTFail("Save failed: \(result)") }
      defer { CaptureInMemoryImageStore.shared.remove(for: url) }
      let cached = try XCTUnwrap(CaptureInMemoryImageStore.shared.entry(for: url))
      let data = try Data(contentsOf: url)
      XCTAssertEqual(cached.encodedData, data)
      XCTAssertEqual(cached.scaleFactor, 2)
      let png = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
      let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(png, 0, nil))
      let metadata = CGImageSourceCopyPropertiesAtIndex(png, 0, nil) as? [CFString: Any]
      XCTAssertEqual(try XCTUnwrap(metadata?[kCGImagePropertyDPIWidth] as? Double), 144, accuracy: 0.1)
      XCTAssertEqual(image.width, enabled ? 472 : 400)
      XCTAssertEqual(image.height, enabled ? 372 : 300)
      XCTAssertEqual(image.width, cached.cgImage.width)
      XCTAssertEqual(image.height, cached.cgImage.height)
      for output in [image, cached.cgImage] {
        XCTAssertEqual(TestImageFactory.rgbaRows(of: output, rowCount: 1)[3], enabled ? 0 : 255)
      }
    }
  }

  func testJPEGHasWhiteOuterCornersInBothFileAndClipboardFallback() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try XCTUnwrap(TestImageFactory.solidColor(width: 140, height: 96))
    let result = await ScreenCaptureManager.shared.saveProcessedImage(
      source, to: directory, format: .jpeg(quality: 1), scaleFactor: 2,
      roundedCorners: true, emitCompletion: false
    )
    guard case .success(let url) = result else { return XCTFail("Save failed: \(result)") }
    defer { CaptureInMemoryImageStore.shared.remove(for: url) }
    let cached = try XCTUnwrap(CaptureInMemoryImageStore.shared.entry(for: url))
    let jpeg = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(jpeg, 0, nil))
    for output in [image, cached.cgImage] {
      XCTAssertEqual(output.width, 212)
      let pixel = TestImageFactory.rgbaRows(of: output, rowCount: 1).prefix(4)
      XCTAssertTrue(pixel.allSatisfy { $0 > 250 })
    }
  }
}
