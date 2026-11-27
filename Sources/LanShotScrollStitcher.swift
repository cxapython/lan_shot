import CoreGraphics
import Foundation

/// Joins vertically scrolling frames in backing pixels. Uncertain matches never change the result.
actor ScrollStitcher {
    enum Update: Equatable {
        case started(Int), appended(Int), unchanged, backward, noOverlap, limit
    }

    private struct Signature {
        let width: Int
        let height: Int
        let values: [UInt8]
        let contrast: [Int]

        init?(_ image: CGImage) {
            let w = min(image.width, 72), h = image.height
            guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
                  let data = context.data else { return nil }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            width = w; height = h
            let pixels = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: w * h))
            values = pixels
            contrast = (0..<h).map { row in
                let line = pixels[(row * w)..<((row + 1) * w)]
                return Int(line.max() ?? 0) - Int(line.min() ?? 0)
            }
        }

        /// Offsets are in full-resolution rows. Average luma error is normalized by local contrast
        /// so matching blank areas or backgrounds alone cannot produce a seam.
        func error(against next: Signature, offset: Int, rowBudget: Int, columnStep: Int, requireDetail: Bool) -> Double? {
            let overlap = height - abs(offset)
            let step = max(1, overlap / rowBudget)
            let first = max(0, offset), second = max(0, -offset)
            let columns = (width + columnStep - 1) / columnStep
            var difference = 0, detail = 0, rows = 0
            for y in stride(from: step / 2, to: overlap, by: step) {
                let spread = max(contrast[y + first], next.contrast[y + second])
                if requireDetail && spread < 10 { continue }
                let a = (y + first) * width, b = (y + second) * width
                for x in stride(from: 0, to: width, by: columnStep) {
                    difference += abs(Int(values[a + x]) - Int(next.values[b + x]))
                }
                detail += max(20, spread)
                rows += 1
            }
            guard rows >= (requireDetail ? 4 : 1) else { return nil }
            return Double(difference) / Double(detail * columns)
        }
    }

    private var previous: Signature?
    private var bands = [CGImage]()
    private var height = 0
    private var width = 0
    private let pixelBudget: Int
    private let rowLimit: Int

    static let defaultPixelBudget = 32_000_000
    static let defaultRowLimit = 30_000

    static func maximumHeight(forWidth width: Int, pixelBudget: Int = defaultPixelBudget, rowLimit: Int = defaultRowLimit) -> Int {
        min(rowLimit, pixelBudget / width)
    }

    init(pixelBudget: Int = defaultPixelBudget, rowLimit: Int = defaultRowLimit) {
        self.pixelBudget = pixelBudget
        self.rowLimit = rowLimit
    }

    func add(_ image: CGImage) -> Update {
        guard image.width >= 32, image.height >= 48 else { return .noOverlap }
        let maximumHeight = Self.maximumHeight(forWidth: image.width, pixelBudget: pixelBudget, rowLimit: rowLimit)
        guard image.height <= maximumHeight else { return .limit }
        if let first = bands.first, first.width != image.width || first.height != image.height { return .noOverlap }
        guard let signature = Signature(image) else { return .noOverlap }
        guard let previous else {
            self.previous = signature
            width = image.width; height = image.height
            bands.append(image)
            return height == maximumHeight ? .limit : .started(height)
        }
        let still = previous.error(against: signature, offset: 0, rowBudget: 80, columnStep: 1, requireDetail: false) ?? 1
        // Keep the last accepted frame as an anchor, so successive tiny movements can accumulate.
        if still < 0.012 { return .unchanged }
        guard let shift = Self.displacement(from: previous, to: signature, unchangedError: still) else { return .noOverlap }
        guard shift > 0 else { return .backward }
        let rows = min(shift, maximumHeight - height)
        guard rows > 0 else { return .limit }
        let rect = CGRect(x: 0, y: image.height - shift, width: width, height: rows)
        // Keep only the new strip instead of retaining the entire original frame backing store.
        guard let crop = image.cropping(to: rect), let context = bitmap(width, rows, colorSpace: image.colorSpace) else { return .noOverlap }
        context.interpolationQuality = .none
        context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: rows))
        guard let band = context.makeImage() else { return .noOverlap }
        bands.append(band)
        height += rows
        self.previous = signature
        return height == maximumHeight ? .limit : .appended(height)
    }

    private static func displacement(from previous: Signature, to next: Signature, unchangedError: Double) -> Int? {
        let overlap = max(36, previous.height / 4)
        let maximum = previous.height - overlap
        guard maximum >= 1 else { return nil }
        var candidates = [(offset: Int, error: Double)]()
        for shift in -maximum...maximum where shift != 0 {
            if let error = previous.error(against: next, offset: shift, rowBudget: 24, columnStep: 3, requireDetail: true), error < 0.16 {
                candidates.append((shift, error))
            }
        }
        // Refine the best candidates at denser sampling, including close runner-up matches.
        candidates.sort { $0.error < $1.error }
        let refined = candidates.prefix(32).compactMap { candidate -> (offset: Int, error: Double)? in
            previous.error(against: next, offset: candidate.offset, rowBudget: 76, columnStep: 1, requireDetail: true)
                .map { (candidate.offset, $0) }
        }.sorted { $0.error < $1.error }
        guard let best = refined.first, best.error < 0.10, best.error + 0.012 < unchangedError else { return nil }
        if let alternative = refined.first(where: { abs($0.offset - best.offset) > 2 }),
           alternative.error < max(best.error * 1.35, best.error + 0.009) { return nil }
        return best.offset
    }

    func image() -> CGImage? {
        if bands.count == 1 { return bands.first }
        guard let first = bands.first, let context = bitmap(width, height, colorSpace: first.colorSpace) else { return nil }
        context.interpolationQuality = .none
        var y = height
        for band in bands {
            y -= band.height
            context.draw(band, in: CGRect(x: 0, y: y, width: width, height: band.height))
        }
        return context.makeImage()
    }
}
