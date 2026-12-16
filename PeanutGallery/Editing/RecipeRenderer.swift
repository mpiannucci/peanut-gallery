import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Applies recipes with Core Image. The editor, previews and export all render from the original
/// file through here, so what is edited is what gets exported.
enum RecipeRenderer {
    /// The undeveloped photo, reusable while its recipe changes.
    final class Negative {
        fileprivate enum Content {
            case raw(CIRAWFilter, temperature: Float, tint: Float)
            case image(CIImage)
        }

        fileprivate let content: Content

        /// `maxPixelSize` limits the longer side; `nil` loads every pixel.
        init?(source: ImageSource, maxPixelSize: Int?) {
            if source.isRaw {
                guard let filter = CIRAWFilter(imageURL: source.primaryURL) else { return nil }
                let longSide = max(filter.nativeSize.width, filter.nativeSize.height)
                if let maxPixelSize, longSide > 0 {
                    filter.scaleFactor = Float(min(1, CGFloat(maxPixelSize) / longSide))
                }
                content = .raw(filter, temperature: filter.neutralTemperature, tint: filter.neutralTint)
            } else if let maxPixelSize {
                guard let image = ImageDecoder.preview(for: source, maxPixelSize: maxPixelSize) else { return nil }
                content = .image(CIImage(cgImage: image))
            } else {
                guard let image = CIImage(contentsOf: source.primaryURL, options: [.applyOrientationProperty: true])
                else { return nil }
                content = .image(image)
            }
        }

        fileprivate func developed(_ recipe: EditRecipe) -> CIImage? {
            switch content {
            case .raw(let filter, let temperature, let tint):
                filter.exposure = Float(recipe.exposure)
                filter.neutralTemperature = Float(warmed(Double(temperature), by: recipe.temperature))
                filter.neutralTint = tint + Float(recipe.tint * tintRange)
                return filter.outputImage
            case .image(var image):
                if recipe.exposure != 0 {
                    let filter = CIFilter.exposureAdjust()
                    filter.inputImage = image
                    filter.ev = Float(recipe.exposure)
                    image = filter.outputImage ?? image
                }
                if recipe.temperature != 0 || recipe.tint != 0 {
                    let filter = CIFilter.temperatureAndTint()
                    filter.inputImage = image
                    filter.neutral = CIVector(x: warmed(6500, by: recipe.temperature), y: recipe.tint * tintRange)
                    filter.targetNeutral = CIVector(x: 6500, y: 0)
                    image = filter.outputImage ?? image
                }
                return image
            }
        }
    }

    private static let tintRange = 60.0

    /// Shifts in mireds, where equal steps look equally strong at any colour temperature.
    private static func warmed(_ kelvin: Double, by amount: Double) -> Double {
        let mireds = 1_000_000 / max(kelvin, 1000) - amount * 80
        return min(max(1_000_000 / max(mireds, 20), 2000), 25_000)
    }

    static func render(
        _ negative: Negative, recipe: EditRecipe, appliesGeometry: Bool = true, colorSpace: CGColorSpace?
    ) -> CGImage? {
        autoreleasepool {
            guard var image = negative.developed(recipe), !image.extent.isInfinite else { return nil }
            image = toned(image, recipe)
            if appliesGeometry { image = cropped(image, recipe) }
            return ImageDecoder.context.createCGImage(
                image, from: image.extent.integral, format: .RGBA8, colorSpace: colorSpace, deferred: false
            )
        }
    }

    static func render(
        _ source: ImageSource, recipe: EditRecipe, maxPixelSize: Int?, colorSpace: CGColorSpace?
    ) -> CGImage? {
        // A cropped preview needs a larger original to still fill the requested size.
        let crop = recipe.crop ?? .full
        let loadSize = maxPixelSize.map { Int(Double($0) / min(1, max(crop.width, crop.height, 0.1))) }
        guard let negative = Negative(source: source, maxPixelSize: loadSize) else { return nil }
        return render(negative, recipe: recipe, colorSpace: colorSpace)
    }

    private static func toned(_ input: CIImage, _ recipe: EditRecipe) -> CIImage {
        var image = input
        if recipe.highlights < 0 || recipe.shadows != 0 {
            let filter = CIFilter.highlightShadowAdjust()
            filter.inputImage = image
            filter.highlightAmount = Float(1 + min(0, recipe.highlights) * 0.8)
            filter.shadowAmount = Float(recipe.shadows * 0.8)
            image = filter.outputImage ?? image
        }
        if recipe.contrast != 0 || recipe.highlights > 0 {
            // An S-curve keeps black and white in place, unlike a linear contrast control.
            let filter = CIFilter.toneCurve()
            filter.inputImage = image
            let bend = recipe.contrast * 0.1
            let lift = max(0, recipe.highlights) * 0.1
            filter.point0 = CGPoint(x: 0, y: 0)
            filter.point1 = CGPoint(x: 0.25, y: 0.25 - bend)
            filter.point2 = CGPoint(x: 0.5, y: 0.5 + lift * 0.3)
            filter.point3 = CGPoint(x: 0.75, y: 0.75 + bend + lift)
            filter.point4 = CGPoint(x: 1, y: 1)
            image = filter.outputImage ?? image
        }
        if recipe.vibrance != 0 {
            let filter = CIFilter.vibrance()
            filter.inputImage = image
            filter.amount = Float(recipe.vibrance)
            image = filter.outputImage ?? image
        }
        return image.cropped(to: input.extent)
    }

    private static func cropped(_ image: CIImage, _ recipe: EditRecipe) -> CIImage {
        guard recipe.hasGeometry else { return image }
        let extent = image.extent
        // Core Image's y axis points up, so a clockwise turn is negative.
        let turn = CGAffineTransform(translationX: extent.midX, y: extent.midY)
            .rotated(by: -recipe.straighten * .pi / 180)
            .translatedBy(x: -extent.midX, y: -extent.midY)
        let crop = CropGeometry(size: extent.size, angle: recipe.straighten).fitted(recipe.crop ?? .full)
        // Round inward so no transparent sliver from a turned edge is included.
        let rect = CGRect(
            x: extent.minX + crop.x * extent.width,
            y: extent.minY + (1 - crop.y - crop.height) * extent.height,
            width: crop.width * extent.width,
            height: crop.height * extent.height
        )
        let inner = CGRect(
            x: rect.minX.rounded(.up), y: rect.minY.rounded(.up),
            width: max(1, rect.maxX.rounded(.down) - rect.minX.rounded(.up)),
            height: max(1, rect.maxY.rounded(.down) - rect.minY.rounded(.up))
        )
        return (recipe.straighten == 0 ? image : image.transformed(by: turn)).cropped(to: inner)
    }
}
