import AppKit

/// Builds a small NSImage menu-item image from a stored item.
enum ClipImage {
    static func makeImage(for item: ClipItem) -> NSImage? {
        guard let src = item.image else { return nil }
        // Build a fixed-size thumbnail rep and draw into it.
        guard let tiff = src.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        rep.size = src.size
        let bmp = NSBitmapImageRep(bitmapDataPlanes: nil,
                                   pixelsWide: 24, pixelsHigh: 24,
                                   bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)
        guard let bmp = bmp else { return nil }
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: bmp) {
            NSGraphicsContext.current = ctx
            src.draw(in: NSRect(x: 0, y: 0, width: 24, height: 24),
                     from: NSRect(origin: .zero, size: src.size),
                     operation: .copy, fraction: 1.0)
        }
        NSGraphicsContext.restoreGraphicsState()
        let thumb = NSImage(size: NSSize(width: 24, height: 24))
        thumb.addRepresentation(bmp)
        return thumb
    }

    /// Convert an NSImage to a JPEG blob for on-disk persistence.
    static func jpegData(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        rep.size = image.size
        let bmp = NSBitmapImageRep(bitmapDataPlanes: nil,
                                   pixelsWide: Int(image.size.width),
                                   pixelsHigh: Int(image.size.height),
                                   bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)
        guard let bmp = bmp else { return nil }
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: bmp) {
            NSGraphicsContext.current = ctx
            image.draw(in: NSRect(origin: .zero, size: image.size))
        }
        NSGraphicsContext.restoreGraphicsState()
        return bmp.representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }

    static func imageFromJPEG(_ data: Data?) -> NSImage? {
        guard let data = data else { return nil }
        return NSImage(data: data)
    }
}
