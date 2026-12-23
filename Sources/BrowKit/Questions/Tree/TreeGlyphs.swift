// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import AppKit
import CoreText
import Metal

/// The letters and small signs the canvas is written with: each one once, whatever the number of
/// nodes. A page of them is drawn for one zoom; a new zoom needs a new page, not new text.
///
/// Used by one queue at a time (`TreeRenderer.workshop`).
final class TreeGlyphs {
    enum Sign: Hashable {
        /// A glyph of a font as Core Text chose it: the system's for a letter it has, another for
        /// the ones it has not.
        case letter(font: String, size: CGFloat, glyph: CGGlyph)
        /// An SF Symbol, its size and weight.
        case symbol(String, size: CGFloat, weight: CGFloat)
    }

    /// The glyphs drawn at `scale` pixels to a point, each at four places within a pixel, so that
    /// letters keep their distances.
    struct Page {
        let texture: MTLTexture
        let table: MTLBuffer
        let count: Int
        let scale: CGFloat
    }

    /// One row of the table, as `TreeShaders` reads it.
    struct Entry {
        var uv = SIMD2<Float>.zero
        var size = SIMD2<Float>.zero
        /// From the pen to the picture's top left corner.
        var bearing = SIMD2<Float>.zero
        var isColored: Float = 0
        var pad: Float = 0
    }

    private var numbers: [Sign: Int] = [:]
    private var signs: [Sign] = []
    private var fonts: [String: CTFont] = [:]
    var count: Int { signs.count }

    func number(of glyph: CGGlyph, in font: CTFont) -> UInt32 {
        let size = CTFontGetSize(font)
        let name = CTFontCopyPostScriptName(font) as String
        let sign = Sign.letter(font: name, size: size, glyph: glyph)
        return number(of: sign) { fonts["\(name) \(size)"] = font }
    }

    func number(of symbol: String, size: CGFloat, weight: NSFont.Weight) -> UInt32 {
        number(of: .symbol(symbol, size: size, weight: weight.rawValue)) {}
    }

    private func number(of sign: Sign, _ isNew: () -> Void) -> UInt32 {
        if let known = numbers[sign] { return UInt32(known) }
        isNew()
        numbers[sign] = signs.count
        signs.append(sign)
        return UInt32(signs.count - 1)
    }

    /// The size a symbol is drawn at, for whoever centres it.
    static func image(_ name: String, size: CGFloat, weight: NSFont.Weight) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }

    func page(scale: CGFloat, device: MTLDevice) -> Page? {
        guard !signs.isEmpty else { return nil }
        /// What is drawn where: from the pen, in pixels, y down.
        struct Cell { var bounds: CGRect; var x = 0; var y = 0; var width: Int; var height: Int }
        var images: [Int: NSImage] = [:]
        var cells: [Cell] = []
        cells.reserveCapacity(signs.count * 4)
        for (index, sign) in signs.enumerated() {
            let box: CGRect
            switch sign {
            case .letter(let name, let size, var glyph):
                guard let font = fonts["\(name) \(size)"] else { box = .zero; break }
                let bounds = CTFontGetBoundingRectsForGlyphs(font, .default, &glyph, nil, 1)
                box = bounds.isEmpty ? .zero : CGRect(x: bounds.minX, y: -bounds.maxY, width: bounds.width, height: bounds.height)
            case .symbol(let name, let size, let weight):
                let image = Self.image(name, size: size, weight: .init(weight))
                images[index] = image
                box = CGRect(origin: .zero, size: image?.size ?? .zero)
            }
            for part in 0..<4 {
                guard !box.isEmpty else { cells.append(Cell(bounds: .zero, width: 0, height: 0)); continue }
                let shift = CGFloat(part) / 4
                // A pixel around it for the smoothing.
                let bounds = CGRect(x: (box.minX * scale + shift).rounded(.down) - 1, y: (box.minY * scale).rounded(.down) - 1,
                                    width: 0, height: 0)
                    .union(CGRect(x: (box.maxX * scale + shift).rounded(.up) + 1, y: (box.maxY * scale).rounded(.up) + 1, width: 0, height: 0))
                cells.append(Cell(bounds: bounds, width: Int(bounds.width), height: Int(bounds.height)))
            }
        }
        let width = 2048
        var x = 0, y = 0, row = 0
        for index in cells.indices where cells[index].width > 0 {
            if x + cells[index].width + 1 > width { x = 0; y += row + 1; row = 0 }
            cells[index].x = x
            cells[index].y = y
            x += cells[index].width + 1
            row = max(row, cells[index].height)
        }
        let height = max(1, y + row)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.setAllowsFontSubpixelPositioning(true)
        context.setShouldSubpixelPositionFonts(true)
        context.setAllowsFontSubpixelQuantization(false)
        context.setShouldSubpixelQuantizeFonts(false)
        context.setShouldSmoothFonts(false)
        var table = [Entry](repeating: Entry(), count: cells.count)
        for (index, sign) in signs.enumerated() {
            for part in 0..<4 {
                let cell = cells[index * 4 + part]
                guard cell.width > 0 else { continue }
                var isColored = false
                context.saveGState()
                // The pen, in the context's own y up.
                context.translateBy(x: CGFloat(cell.x) - cell.bounds.minX + CGFloat(part) / 4,
                                    y: CGFloat(height - cell.y) + cell.bounds.minY)
                context.scaleBy(x: scale, y: scale)
                switch sign {
                case .letter(let name, let size, var glyph):
                    let font = fonts["\(name) \(size)"]!
                    isColored = CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs)
                    var pen = CGPoint.zero
                    CTFontDrawGlyphs(font, &glyph, &pen, 1, context)
                case .symbol:
                    guard let image = images[index] else { break }
                    let place = NSGraphicsContext.current
                    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                    image.draw(in: CGRect(x: 0, y: -image.size.height, width: image.size.width, height: image.size.height))
                    NSGraphicsContext.current = place
                }
                context.restoreGState()
                table[index * 4 + part] = Entry(uv: SIMD2(Float(cell.x), Float(cell.y)), size: SIMD2(Float(cell.width), Float(cell.height)),
                                                bearing: SIMD2(Float(cell.bounds.minX), Float(cell.bounds.minY)), isColored: isColored ? 1 : 0)
            }
        }
        let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        description.usage = .shaderRead
        description.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: description), let bytes = context.data,
              let buffer = device.makeBuffer(bytes: &table, length: table.count * MemoryLayout<Entry>.stride) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: bytes, bytesPerRow: width * 4)
        return Page(texture: texture, table: buffer, count: signs.count, scale: scale)
    }
}
