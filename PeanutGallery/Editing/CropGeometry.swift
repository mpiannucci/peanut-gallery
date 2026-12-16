import CoreGraphics

/// Crop maths. The photo turns about its centre while the crop stays level, so a crop is valid
/// only when all four corners still land on the turned photo.
struct CropGeometry {
    enum Corner: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight
        var isLeft: Bool { self == .topLeft || self == .bottomLeft }
        var isTop: Bool { self == .topLeft || self == .topRight }
    }

    let size: CGSize
    /// Clockwise degrees.
    let angle: Double

    static let minimumSide = 0.08

    func isValid(_ rect: CropRect) -> Bool {
        let tolerance = 1e-6 * max(size.width, size.height)
        let radians = -angle * .pi / 180
        for (x, y) in [(rect.x, rect.y), (rect.x + rect.width, rect.y),
                       (rect.x, rect.y + rect.height), (rect.x + rect.width, rect.y + rect.height)] {
            let dx = (x - 0.5) * size.width, dy = (y - 0.5) * size.height
            let photoX = dx * cos(radians) - dy * sin(radians)
            let photoY = dx * sin(radians) + dy * cos(radians)
            if abs(photoX) > size.width / 2 + tolerance || abs(photoY) > size.height / 2 + tolerance { return false }
        }
        return true
    }

    /// Shrinks an invalid crop toward its centre until it fits, keeping its shape.
    func fitted(_ rect: CropRect) -> CropRect {
        if isValid(rect) { return rect }
        var center = (x: rect.midX, y: rect.midY)
        if !isValid(CropRect(x: center.x, y: center.y, width: 0, height: 0)) { center = (0.5, 0.5) }
        let scale = largest { scale in
            isValid(CropRect(
                x: center.x - rect.width * scale / 2, y: center.y - rect.height * scale / 2,
                width: rect.width * scale, height: rect.height * scale
            ))
        }
        return CropRect(
            x: center.x - rect.width * scale / 2, y: center.y - rect.height * scale / 2,
            width: rect.width * scale, height: rect.height * scale
        )
    }

    /// The biggest centred crop of a given shape. `aspect` is width over height in pixels.
    func largestCrop(aspect: Double) -> CropRect {
        let relative = aspect * size.height / size.width
        let width = min(1, relative), height = min(1, 1 / relative)
        return fitted(CropRect(x: (1 - width) / 2, y: (1 - height) / 2, width: width, height: height))
    }

    /// Recreates a crop made on another photo: the same shape and relative size, as near as
    /// possible to the same place.
    func adapting(_ crop: CropRect, from other: CropGeometry) -> CropRect {
        let aspect = crop.width * other.size.width / (crop.height * other.size.height)
        let scale = min(1, crop.width / other.largestCrop(aspect: aspect).width)
        let largest = largestCrop(aspect: aspect)
        let width = largest.width * scale, height = largest.height * scale
        let centered = CropRect(x: 0.5 - width / 2, y: 0.5 - height / 2, width: width, height: height)
        return moved(centered, dx: crop.midX - 0.5, dy: crop.midY - 0.5)
    }

    /// Slides a crop as far as it can go toward the requested offset.
    func moved(_ rect: CropRect, dx: Double, dy: Double) -> CropRect {
        var result = rect
        // Each axis separately, so that a crop pressed against one edge still slides along it.
        for (stepX, stepY) in [(dx, 0.0), (0.0, dy)] {
            let start = result
            let travel = largest { amount in
                isValid(CropRect(
                    x: start.x + stepX * amount, y: start.y + stepY * amount, width: start.width, height: start.height
                ))
            }
            result.x = start.x + stepX * travel
            result.y = start.y + stepY * travel
        }
        return result
    }

    /// Drags one corner while the opposite one stays put. With `aspect`, the shape is kept.
    func resized(_ rect: CropRect, corner: Corner, dx: Double, dy: Double, aspect: Double?) -> CropRect {
        var width = max(Self.minimumSide, rect.width + (corner.isLeft ? -dx : dx))
        var height = max(Self.minimumSide, rect.height + (corner.isTop ? -dy : dy))
        if let aspect {
            let relative = aspect * size.height / size.width
            // Follow whichever direction the finger moved further.
            if abs(width - rect.width) >= abs(height - rect.height) * relative {
                height = width / relative
            } else {
                width = height * relative
            }
        }
        func candidate(_ amount: Double) -> CropRect {
            let w = rect.width + (width - rect.width) * amount
            let h = rect.height + (height - rect.height) * amount
            return CropRect(
                x: corner.isLeft ? rect.x + rect.width - w : rect.x,
                y: corner.isTop ? rect.y + rect.height - h : rect.y,
                width: w, height: h
            )
        }
        return candidate(largest { isValid(candidate($0)) })
    }

    /// Largest amount in 0...1 that passes, assuming that smaller amounts pass too.
    private func largest(where passes: (Double) -> Bool) -> Double {
        if passes(1) { return 1 }
        var low = 0.0, high = 1.0
        for _ in 0..<30 {
            let middle = (low + high) / 2
            if passes(middle) { low = middle } else { high = middle }
        }
        return low
    }
}
