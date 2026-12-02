import Compression
import CoreGraphics
import Foundation
import NotesCore
import SwiftUI

enum NoteDrawingFloodFill {
    // A fixed working resolution gives the same boundary on different devices.
    private static let longestSide = 1024

    static func mark(at point: CGPoint, size: CGSize, image: CGImage?, marks: [NoteDrawing.Mark],
                     color: UInt32) -> NoteDrawing.Mark? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              CGRect(origin: .zero, size: size).contains(point) else { return nil }
        let longest = max(size.width, size.height)
        let width = max(1, Int((size.width / longest * CGFloat(longestSide)).rounded()))
        let height = max(1, Int((size.height / longest * CGFloat(longestSide)).rounded()))
        let raster = CGSize(width: width, height: height)
        let bounds = CGRect(origin: .zero, size: raster)
        let x = min(width - 1, Int(point.x / size.width * CGFloat(width)))
        let y = min(height - 1, Int(point.y / size.height * CGFloat(height)))
        let seed = y * width + x
        guard let colors = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
              let edges = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let pixels = colors.data?.assumingMemoryBound(to: UInt8.self),
              let state = edges.data?.assumingMemoryBound(to: UInt8.self) else { return nil }

        colors.clear(bounds)
        state.update(repeating: 0, count: width * height)
        if let image { colors.draw(image, in: bounds) }
        let hasErasures = marks.contains { $0.erasure != nil }
        if hasErasures { colors.beginTransparencyLayer(auxiliaryInfo: nil) }
        // Quartz draws CGImages in its native orientation. Stored stroke geometry uses a top-left origin.
        let flip = CGAffineTransform(translationX: 0, y: raster.height).scaledBy(x: 1, y: -1)
        edges.translateBy(x: 0, y: raster.height)
        edges.scaleBy(x: 1, y: -1)
        edges.setShouldAntialias(false)
        edges.setFillColor(gray: 1, alpha: 1)
        for mark in marks {
            if mark.erasure != nil {
                let footprint = mark.eraserFootprint(in: raster).cgPath
                colors.saveGState()
                colors.concatenate(flip)
                colors.setBlendMode(.clear)
                colors.addPath(footprint)
                colors.fillPath()
                colors.restoreGState()
                edges.saveGState()
                edges.setFillColor(gray: 0, alpha: 1)
                edges.addPath(footprint)
                edges.fillPath()
                edges.restoreGState()
                continue
            }
            if let region = mark.fillRegion {
                region.paint(in: colors, bounds: bounds, rgb: mark.color)
                continue
            }
            let lineWidth = mark.lineWidth(in: raster)
            let path = mark.path(in: raster, lineWidth: lineWidth)
            if let fill = mark.fillColor {
                colors.saveGState()
                colors.concatenate(flip)
                colors.setFillColor(cgColor(fill))
                colors.addPath(path.cgPath)
                colors.fillPath()
                colors.restoreGState()
                // A legacy filled shape covers any earlier outlines below its interior.
                edges.saveGState()
                edges.setFillColor(gray: 0, alpha: 1)
                edges.addPath(path.cgPath)
                edges.fillPath()
                edges.restoreGState()
            }
            edges.addPath(path.strokedPath(mark.strokeStyle(lineWidth)).cgPath)
            edges.fillPath()
        }
        if hasErasures { colors.endTransparencyLayer() }

        guard state[seed] == 0 else { return nil }
        let origin = seed * 4
        let red = Int(pixels[origin]), green = Int(pixels[origin + 1])
        let blue = Int(pixels[origin + 2]), alpha = Int(pixels[origin + 3])
        let sameColor = alpha == 255 && UInt32(red << 16 | green << 8 | blue) == color
        // The tolerance is measured from the tapped pixel, so a gradual photo gradient cannot
        // walk arbitrarily far through a chain of locally similar pixels.
        let tolerance = image == nil ? 0 : 18
        for index in 0..<(width * height) where state[index] == 0 {
            let offset = 4 * index
            if abs(Int(pixels[offset]) - red) > tolerance || abs(Int(pixels[offset + 1]) - green) > tolerance
                || abs(Int(pixels[offset + 2]) - blue) > tolerance || abs(Int(pixels[offset + 3]) - alpha) > tolerance {
                state[index] = 255
            }
        }

        let stride = (width + 7) / 8
        var bits = [UInt8](repeating: 0, count: stride * height)
        var stack = [seed]
        var changesColor = !sameColor
        // Each span queues at most one seed per touching span above and below.
        while let pixel = stack.popLast() {
            guard state[pixel] == 0 else { continue }
            let row = pixel / width
            let rowStart = row * width
            var left = pixel - rowStart
            while left > 0, state[rowStart + left - 1] == 0 { left -= 1 }
            var column = left
            var above = false, below = false
            while column < width, state[rowStart + column] == 0 {
                let index = rowStart + column
                state[index] = 1
                bits[row * stride + column / 8] |= 0x80 >> (column % 8)
                if !changesColor {
                    let offset = 4 * index
                    changesColor = Int(pixels[offset]) != red || Int(pixels[offset + 1]) != green
                        || Int(pixels[offset + 2]) != blue || Int(pixels[offset + 3]) != alpha
                }
                let nextAbove = row > 0 && state[index - width] == 0
                let nextBelow = row + 1 < height && state[index + width] == 0
                if nextAbove && !above { stack.append(index - width) }
                if nextBelow && !below { stack.append(index + width) }
                above = nextAbove
                below = nextBelow
                column += 1
            }
        }
        guard changesColor else { return nil }
        var packed = [UInt8](repeating: 0, count: bits.count + 4096)
        let count = compression_encode_buffer(&packed, packed.count, bits, bits.count, nil, COMPRESSION_LZFSE)
        guard count > 0 else { return nil }
        var result = NoteDrawing.Mark(tool: .pen, color: color, width: 0, points: [])
        result.fillRegion = NoteDrawing.FillRegion(width: width, height: height, compressedBits: Data(packed.prefix(count)))
        return result
    }

    fileprivate static func cgColor(_ rgb: UInt32) -> CGColor {
        CGColor(srgbRed: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

private final class DrawingFillBitmap {
    let bits: Data
    let image: CGImage

    init?(_ region: NoteDrawing.FillRegion) {
        guard (1...4096).contains(region.width), (1...4096).contains(region.height),
              !region.compressedBits.isEmpty else { return nil }
        let stride = (region.width + 7) / 8
        let size = stride * region.height
        var bytes = [UInt8](repeating: 0, count: size + 1)
        let count = region.compressedBits.withUnsafeBytes { source in
            compression_decode_buffer(&bytes, size + 1, source.bindMemory(to: UInt8.self).baseAddress!,
                                      source.count, nil, COMPRESSION_LZFSE)
        }
        guard count == size else { return nil }
        bits = Data(bytes.prefix(size))
        guard let provider = CGDataProvider(data: bits as CFData),
              let mask = CGImage(maskWidth: region.width, height: region.height, bitsPerComponent: 1, bitsPerPixel: 1,
                                 bytesPerRow: stride, provider: provider, decode: [1, 0], shouldInterpolate: false)
        else { return nil }
        image = mask
    }
}

extension NoteDrawing.FillRegion {
    nonisolated(unsafe) private static let bitmapCache: NSCache<NSData, DrawingFillBitmap> = {
        let cache = NSCache<NSData, DrawingFillBitmap>()
        cache.totalCostLimit = 8 * 1024 * 1024
        cache.countLimit = 128
        return cache
    }()

    private var bitmap: DrawingFillBitmap? {
        let key = compressedBits as NSData
        if let cached = Self.bitmapCache.object(forKey: key), cached.image.width == width,
           cached.image.height == height { return cached }
        guard let decoded = DrawingFillBitmap(self) else { return nil }
        Self.bitmapCache.setObject(decoded, forKey: key, cost: decoded.bits.count)
        return decoded
    }

    /// The context is in native Quartz image coordinates.
    func paint(in context: CGContext, bounds: CGRect, rgb: UInt32) {
        guard let bitmap else { return }
        context.saveGState()
        context.interpolationQuality = .none
        context.clip(to: bounds, mask: bitmap.image)
        context.setFillColor(NoteDrawingFloodFill.cgColor(rgb))
        context.fill(bounds)
        context.restoreGState()
    }

    func intersects(_ path: CGPath, size: CGSize) -> Bool {
        let extent = path.boundingBoxOfPath.intersection(CGRect(origin: .zero, size: size))
        guard !extent.isNull, !extent.isEmpty, let bitmap else { return false }
        let cellWidth = size.width / CGFloat(width), cellHeight = size.height / CGFloat(height)
        let left = max(0, min(width - 1, Int(extent.minX / cellWidth)))
        let right = min(width - 1, Int(extent.maxX / cellWidth))
        let top = max(0, min(height - 1, Int(extent.minY / cellHeight)))
        let bottom = min(height - 1, Int(extent.maxY / cellHeight))
        let stride = (width + 7) / 8
        return bitmap.bits.withUnsafeBytes { data in
            let bits = data.bindMemory(to: UInt8.self)
            for y in top...bottom {
                for x in left...right where bits[y * stride + x / 8] & (0x80 >> (x % 8)) != 0 {
                    let cell = CGRect(x: CGFloat(x) * cellWidth, y: CGFloat(y) * cellHeight,
                                      width: cellWidth, height: cellHeight)
                    if path.contains(CGPoint(x: cell.midX, y: cell.midY))
                        || path.intersects(CGPath(rect: cell, transform: nil)) { return true }
                }
            }
            return false
        }
    }
}
