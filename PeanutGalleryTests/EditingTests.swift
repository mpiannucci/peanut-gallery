import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PeanutGallery

struct RecipeTests {
    @Test func toleratesMissingFields() throws {
        let recipe = try JSONDecoder().decode(EditRecipe.self, from: Data(#"{"exposure":1.5,"future":3}"#.utf8))
        #expect(recipe.exposure == 1.5 && recipe.crop == nil && recipe.contrast == 0)
    }

    @MainActor @Test func storesOnShotAndInvalidatesExport() {
        let shot = Shot(baseName: "A", primaryFileName: "A.JPG", mediaKind: .jpeg, fileSizeBytes: 1, fingerprint: "", sortOrder: 0)
        shot.exportedAt = .now
        var recipe = EditRecipe()
        recipe.shadows = 0.4
        recipe.crop = CropRect(x: 0.1, y: 0.2, width: 0.5, height: 0.5)
        shot.editRecipe = recipe
        #expect(shot.editRecipe == recipe)
        #expect(shot.exportedAt == nil)
        shot.editRecipe = EditRecipe()
        #expect(shot.editRecipeData == nil)
    }
}

struct CropGeometryTests {
    let size = CGSize(width: 600, height: 400)

    @Test(arguments: [0.0, 3, -7.5, 20, 45, -45])
    func straightenedCropsStayOnThePhoto(_ angle: Double) {
        let geometry = CropGeometry(size: size, angle: angle)
        for aspect in [1.5, 1, 0.8, 16.0 / 9] {
            let crop = geometry.largestCrop(aspect: aspect)
            #expect(geometry.isValid(crop))
            #expect(abs(crop.width * 600 / (crop.height * 400) - aspect) < 0.001)
            #expect(crop.width > 0.2)
            let moved = geometry.moved(crop, dx: 0.5, dy: -0.5)
            #expect(geometry.isValid(moved))
            for corner in CropGeometry.Corner.allCases {
                let bigger = geometry.resized(crop, corner: corner, dx: 0.4, dy: 0.4, aspect: aspect)
                #expect(geometry.isValid(bigger))
                #expect(abs(bigger.width * 600 / (bigger.height * 400) - aspect) < 0.001)
            }
        }
    }

    @Test func fullFrameSurvivesWithoutRotation() {
        #expect(CropGeometry(size: size, angle: 0).fitted(.full) == .full)
    }
}

@MainActor
struct RendererTests {
    let env: TestEnvironment
    init() throws { env = try TestEnvironment() }

    /// Grey photo with a red patch in the top-left corner.
    private func makeSource(tilt: Double = 0, horizon: Bool = false) throws -> ImageSource {
        let url = env.card.appending(path: "test.jpg")
        let context = CGContext(
            data: nil, width: 900, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
        if horizon {
            context.setFillColor(red: 0.6, green: 0.8, blue: 0.95, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
            context.translateBy(x: 450, y: 300)
            context.rotate(by: tilt * .pi / 180)
            context.setFillColor(red: 0.05, green: 0.2, blue: 0.35, alpha: 1)
            context.fill(CGRect(x: -900, y: -900, width: 1800, height: 900))
        } else {
            context.setFillColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)
            context.fill(CGRect(x: 0, y: 400, width: 200, height: 200))
        }
        #expect(ImageDecoder.writeJPEG(context.makeImage()!, to: url, quality: 1))
        return ImageSource(id: UUID(), primaryURL: url, pairedJpegURL: nil, thumbnailURL: url, isRaw: false)
    }

    private func color(_ image: CGImage, _ x: Double, _ y: Double) -> (r: Double, g: Double, b: Double) {
        pixel(image, x, y)
    }

    private func render(_ source: ImageSource, _ change: (inout EditRecipe) -> Void) async throws -> CGImage {
        var edited = EditRecipe()
        change(&edited)
        let recipe = edited
        return try #require(await ImageWork.run(.renders) {
            RecipeRenderer.render(
                source, recipe: recipe, maxPixelSize: nil, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        })
    }

    @Test func slidersMoveInTheExpectedDirection() async throws {
        let source = try makeSource()
        let base = color(try await render(source) { _ in }, 0.6, 0.6)
        #expect(abs(base.r - 0.5) < 0.02)
        let bright = color(try await render(source) { $0.exposure = 1 }, 0.6, 0.6)
        #expect(bright.g > base.g + 0.1)
        let warm = color(try await render(source) { $0.temperature = 0.7 }, 0.6, 0.6)
        #expect(warm.r - warm.b > 0.05)
        let cool = color(try await render(source) { $0.temperature = -0.7 }, 0.6, 0.6)
        #expect(cool.b - cool.r > 0.05)
        let magenta = color(try await render(source) { $0.tint = 0.7 }, 0.6, 0.6)
        #expect((magenta.r + magenta.b) / 2 - magenta.g > 0.03)
    }

    @Test func cropUsesTopLeftOrigin() async throws {
        let image = try await render(try makeSource()) { $0.crop = CropRect(x: 0, y: 0, width: 0.2, height: 0.3) }
        #expect(image.width == 180 && image.height == 180)
        #expect(color(image, 0.5, 0.5).r > 0.8)
    }

    @Test func straighteningLeavesNoEmptyCorners() async throws {
        let image = try await render(try makeSource()) { $0.straighten = 8 }
        #expect(image.width < 900 && image.width > 600)
        for (x, y) in [(0.0, 0.999), (0.999, 0.0), (0.999, 0.999)] { #expect(color(image, x, y).g > 0.4) }
    }

    @Test(arguments: [6.0, -6.0]) func horizonCorrectionLevelsThePhoto(_ tilt: Double) async throws {
        let source = try makeSource(tilt: tilt, horizon: true)
        let photo = try #require(ImageDecoder.preview(for: source, maxPixelSize: 900))
        let correction = try #require(await HorizonDetector.correction(for: photo))
        #expect(abs(correction - tilt) < 1.5)
        let level = try await render(source) { $0.straighten = correction }
        // Just above the middle is sky from edge to edge, and just below it is sea.
        for x in [0.03, 0.97] {
            #expect(color(level, x, 0.45).r > 0.4)
            #expect(color(level, x, 0.55).r < 0.2)
        }
    }

    @Test(.enabled(if: !RawSampleTests.samples.isEmpty), arguments: RawSampleTests.samples)
    func rawEditsMatchSliderDirections(_ url: URL) async throws {
        let source = ImageSource(id: UUID(), primaryURL: url, pairedJpegURL: nil, thumbnailURL: url, isRaw: true)
        func average(_ change: (inout EditRecipe) -> Void) async throws -> (r: Double, g: Double, b: Double) {
            var edited = EditRecipe()
            change(&edited)
            let recipe = edited
            let image = try #require(await ImageWork.run(.renders) {
                RecipeRenderer.render(
                    source, recipe: recipe, maxPixelSize: 300, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            })
            #expect(max(image.width, image.height) <= 310)
            var sum = (r: 0.0, g: 0.0, b: 0.0)
            for x in 0..<12 { for y in 0..<12 {
                let c = pixel(image, Double(x) / 12, Double(y) / 12)
                sum = (sum.r + c.r / 144, sum.g + c.g / 144, sum.b + c.b / 144)
            } }
            return sum
        }
        let base = try await average { _ in }
        #expect(try await average { $0.exposure = 1 }.g > base.g)
        let warm = try await average { $0.temperature = 0.6 }
        #expect(warm.r - warm.b > base.r - base.b)
        let magenta = try await average { $0.tint = 0.6 }
        #expect((magenta.r + magenta.b) / 2 - magenta.g > (base.r + base.b) / 2 - base.g)
    }
}

/// Colour at a fractional position from the top left.
func pixel(_ image: CGImage, _ x: Double, _ y: Double) -> (r: Double, g: Double, b: Double) {
    var bytes = [UInt8](repeating: 0, count: 4)
    let context = CGContext(
        data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let column = (x * Double(image.width)).rounded(.down), row = (y * Double(image.height)).rounded(.down)
    context.draw(image, in: CGRect(
        x: -column, y: row + 1 - Double(image.height), width: Double(image.width), height: Double(image.height)))
    return (Double(bytes[0]) / 255, Double(bytes[1]) / 255, Double(bytes[2]) / 255)
}

@MainActor
struct EditLibraryTests {
    @Test func pastingKeepsEachCropUnlessAsked() async throws {
        let env = try TestEnvironment()
        try env.addJPEG("A.JPG", capturedAt: "2026:12:16 09:30:00")
        try env.addJPEG("B.JPG", capturedAt: "2026:12:16 09:31:00")
        let shots = try await env.importCard().sortedShots
        var copied = EditRecipe()
        copied.exposure = 1
        copied.straighten = 5
        var own = EditRecipe()
        own.crop = CropRect(x: 0, y: 0, width: 0.5, height: 0.5)
        env.library.apply(own, to: shots[0])
        env.library.copyEdits(copied, from: shots[0])

        try env.library.pasteEdits(to: shots)
        #expect(shots[0].editRecipe?.crop == own.crop)
        #expect(shots[0].editRecipe?.straighten == 0)
        #expect(shots[1].editRecipe?.exposure == 1)

        try env.library.pasteEdits(to: shots, includingCrop: true)
        #expect(shots.allSatisfy { $0.editRecipe == copied })

        try env.library.removeEdits(from: shots)
        #expect(shots.allSatisfy { $0.editRecipeData == nil })
    }

    @Test func pastedCropKeepsItsShapeOnOtherPhotos() async throws {
        let env = try TestEnvironment()
        try env.addJPEG("A.JPG", capturedAt: "2026:12:16 09:30:00", width: 600, height: 400)
        try env.addJPEG("B.JPG", capturedAt: "2026:12:16 09:31:00", width: 400, height: 600)
        let shots = try await env.importCard().sortedShots
        var copied = EditRecipe()
        copied.straighten = 3
        let wide = CropGeometry(size: CGSize(width: 600, height: 400), angle: 3)
        copied.crop = wide.largestCrop(aspect: 0.8)
        env.library.copyEdits(copied, from: shots[0])
        try env.library.pasteEdits(to: shots, includingCrop: true)
        #expect(shots[0].editRecipe == copied)
        let crop = try #require(shots[1].editRecipe?.crop)
        #expect(abs(crop.width * 400 / (crop.height * 600) - 0.8) < 0.001)
        #expect(crop.width > 0.85)
        #expect(CropGeometry(size: CGSize(width: 400, height: 600), angle: 3).isValid(crop))
    }

    @Test func previewsAndExportsShowEdits() async throws {
        let env = try TestEnvironment()
        try env.addJPEG("A.JPG", width: 600, height: 400)
        let shot = try #require(try await env.importCard().sortedShots.first)
        let before = try #require(await env.library.images.preview(for: env.library.imageSource(for: shot)!, size: .grid))
        var recipe = EditRecipe()
        recipe.crop = CropRect(x: 0.25, y: 0, width: 0.5, height: 1)
        env.library.apply(recipe, to: shot)
        let source = env.library.imageSource(for: shot)!
        let after = try #require(await env.library.images.preview(for: source, size: .grid))
        #expect(before.width > before.height)
        #expect(after.width < after.height)

        let output = env.base.appending(path: "edited.jpg")
        #expect(await ImageWork.run(.renders) { PhotoExporter.renderJPEG(from: source, to: output) })
        let exported = try #require(ImageDecoder.preview(for: ImageSource(
            id: UUID(), primaryURL: output, pairedJpegURL: nil, thumbnailURL: output, isRaw: false
        ), maxPixelSize: 2000))
        #expect(exported.width == 300 && exported.height == 400)
        #expect(PhotoMetadata(contentsOf: output).capturedAt == shot.capturedAt)
    }
}
