//
//  ScreenshotRoundedCorners.swift
//  Rockshot
//
//  Transparent rounded frame shared by screenshot files and inline copies.
//

import CoreGraphics
import SwiftUI

nonisolated enum ScreenshotRoundedCorners {
  static let defaultEnabled = true

  /// Use points so the frame looks the same across standard and Retina displays.
  static let padding: CGFloat = 18
  static let radius: CGFloat = 16.5
  static let shadowOpacity: CGFloat = 0.3
  private static let shadowBlur: CGFloat = 20

  static func render(_ source: CGImage, scaleFactor: CGFloat) -> CGImage? {
    guard scaleFactor.isFinite, scaleFactor <= CGFloat(Int.max / 256) else { return nil }
    let scale = max(1, scaleFactor)
    let inset = Int((padding * scale).rounded())
    let rect = CGRect(x: inset, y: inset, width: source.width, height: source.height)
    let corner = min(radius * scale, min(rect.width, rect.height) / 2)
    let colorSpace = (source.colorSpace?.model == .rgb ? source.colorSpace : nil)
      ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(
      data: nil,
      width: source.width + 2 * inset,
      height: source.height + 2 * inset,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: colorSpace,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    context.interpolationQuality = .none
    drawShadow(in: context, inset: CGFloat(inset), radius: corner, blur: shadowBlur * scale)
    context.addPath(RoundedRectangle(cornerRadius: corner, style: .continuous).path(in: rect).cgPath)
    context.clip()
    context.setBlendMode(.copy)
    context.draw(source, in: rect)
    return context.makeImage()
  }

  // A long scroll capture only needs the same four corners and straight edges as a small one.
  // Stretch the middle pixel of each edge and skip the center instead of blurring a full-size layer.
  private static func drawShadow(in context: CGContext, inset: CGFloat, radius: CGFloat, blur: CGFloat) {
    let cap = Int(ceil(inset + radius + 1.5 * blur))
    let w = min(context.width, 2 * cap + 1)
    let h = min(context.height, 2 * cap + 1)
    guard let tile = CGContext(
      data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return }
    // Keep the opaque shape off the bitmap to avoid a dark hairline along the clip.
    let offset = CGFloat(w) + 2 * blur
    tile.setShadow(offset: CGSize(width: offset, height: 0), blur: blur, color: CGColor(gray: 0, alpha: shadowOpacity))
    let shape = CGRect(x: 0, y: 0, width: w, height: h).insetBy(dx: inset, dy: inset).offsetBy(dx: -offset, dy: 0)
    tile.addPath(RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: shape).cgPath)
    tile.fillPath()
    guard let shadow = tile.makeImage() else { return }
    // The image crop uses a top-left origin, while the drawing context is bottom-left.
    let x = min(cap, w / 2)
    let y = min(cap, h / 2)
    let xs = [0, x, w - x, w]
    let ys = [0, y, h - y, h]
    let dx = [0, x, context.width - x, context.width]
    let dy = [0, y, context.height - y, context.height]
    for row in 0..<3 {
      for col in 0..<3 where row != 1 || col != 1 {
        let src = CGRect(x: xs[col], y: ys[row], width: xs[col + 1] - xs[col], height: ys[row + 1] - ys[row])
        guard !src.isEmpty, let slice = shadow.cropping(to: src) else { continue }
        context.draw(slice, in: CGRect(
          x: dx[col], y: context.height - dy[row + 1],
          width: dx[col + 1] - dx[col], height: dy[row + 1] - dy[row]
        ))
      }
    }
  }
}
