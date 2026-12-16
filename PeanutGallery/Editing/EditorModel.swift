import CoreGraphics
import Foundation

/// Keeps the opened photo ready to develop again, so that dragging a slider stays smooth.
/// `negative` is only touched in the single-file `renders` lane, which makes sharing this safe.
private final class EditorCanvas: @unchecked Sendable {
    private let source: ImageSource
    private var negative: RecipeRenderer.Negative?

    init(source: ImageSource) { self.source = source }

    func render(_ recipe: EditRecipe, appliesGeometry: Bool) async -> CGImage? {
        await ImageWork.run(.renders, isUrgent: true) { [self] in
            if negative == nil { negative = RecipeRenderer.Negative(source: source, maxPixelSize: 1800) }
            guard let negative else { return nil }
            return RecipeRenderer.render(
                negative, recipe: recipe, appliesGeometry: appliesGeometry,
                colorSpace: CGColorSpace(name: CGColorSpace.displayP3)
            )
        }
    }
}

enum AspectPreset: CaseIterable, Identifiable {
    case free, original, fourFive, sixteenNine, square
    var id: Self { self }

    var title: String {
        switch self {
        case .free: "Free"
        case .original: "Original"
        case .fourFive: "4:5"
        case .sixteenNine: "16:9"
        case .square: "1:1"
        }
    }

    /// Width over height; `nil` when unconstrained.
    func ratio(photo: CGSize) -> Double? {
        switch self {
        case .free: nil
        case .original: photo.width / photo.height
        case .fourFive: 4.0 / 5
        case .sixteenNine: 16.0 / 9
        case .square: 1
        }
    }
}

@MainActor
@Observable
final class EditorModel {
    enum Mode { case adjust, crop }

    private(set) var recipe: EditRecipe
    var mode = Mode.adjust { didSet { render() } }
    var showsOriginal = false { didSet { render() } }
    private(set) var aspect = AspectPreset.free
    private(set) var isAspectFlipped = false
    private(set) var image: CGImage?
    private(set) var didFail = false
    private(set) var message: String?

    /// Upright photo size, known once the first uncropped render finishes.
    private(set) var photoSize: CGSize?

    @ObservationIgnored private let original: EditRecipe
    @ObservationIgnored private let canvas: EditorCanvas
    @ObservationIgnored private var isRendering = false
    @ObservationIgnored private var needsRender = false
    /// The crop as last chosen by hand. Straightening shrinks a copy of it, so turning the dial
    /// back restores the full crop instead of ratcheting it ever smaller.
    @ObservationIgnored private var chosenCrop: CropRect

    init(source: ImageSource, recipe: EditRecipe?, pixelSize: CGSize?) {
        self.recipe = recipe ?? EditRecipe()
        original = recipe ?? EditRecipe()
        chosenCrop = recipe?.crop ?? .full
        photoSize = pixelSize
        canvas = EditorCanvas(source: source)
    }

    var hasChanges: Bool { recipe != original }

    /// The valid crop for the current angle.
    var crop: CropRect { geometry.fitted(recipe.crop ?? .full) }

    private var geometry: CropGeometry {
        CropGeometry(size: photoSize ?? CGSize(width: 3, height: 2), angle: recipe.straighten)
    }

    private var aspectRatio: Double? {
        guard let ratio = aspect.ratio(photo: photoSize ?? CGSize(width: 3, height: 2)) else { return nil }
        return isAspectFlipped ? 1 / ratio : ratio
    }

    subscript(adjustment: WritableKeyPath<EditRecipe, Double>) -> Double {
        get { recipe[keyPath: adjustment] }
        set {
            guard recipe[keyPath: adjustment] != newValue else { return }
            recipe[keyPath: adjustment] = newValue
            render()
        }
    }

    func straighten(to degrees: Double) {
        message = nil
        recipe.straighten = degrees
        store(geometry.fitted(chosenCrop))
    }

    func moveCrop(from start: CropRect, dx: Double, dy: Double) {
        choose(geometry.moved(start, dx: dx, dy: dy))
    }

    func resizeCrop(from start: CropRect, corner: CropGeometry.Corner, dx: Double, dy: Double) {
        choose(geometry.resized(start, corner: corner, dx: dx, dy: dy, aspect: aspectRatio))
    }

    /// Picking the current shape again turns it between landscape and portrait.
    func select(_ preset: AspectPreset) {
        if preset == aspect, preset != .free, preset != .square {
            isAspectFlipped.toggle()
        } else {
            aspect = preset
            isAspectFlipped = false
        }
        if let aspectRatio { choose(geometry.largestCrop(aspect: aspectRatio)) }
    }

    func autoLevel() async {
        let plain = await canvas.render(EditRecipe(), appliesGeometry: false)
        guard let plain else { return }
        let correction = await HorizonDetector.correction(for: plain)
        if let correction {
            straighten(to: (correction * 10).rounded() / 10)
        } else {
            message = "No clear horizon found"
        }
    }

    func reset() {
        recipe = EditRecipe()
        chosenCrop = .full
        aspect = .free
        isAspectFlipped = false
        message = nil
        render()
    }

    func paste(_ copied: EditRecipe) {
        recipe = copied.keepingGeometry(of: recipe)
        render()
    }

    private func choose(_ crop: CropRect) {
        chosenCrop = crop
        store(crop)
    }

    private func store(_ crop: CropRect) {
        recipe.crop = crop == .full ? nil : crop
        if mode == .adjust { render() }
    }

    /// Renders the newest state, skipping any that a faster drag has already replaced.
    func render() {
        needsRender = true
        guard !isRendering else { return }
        isRendering = true
        Task {
            while needsRender {
                needsRender = false
                // While cropping, the view itself turns and masks the whole photo.
                let isCropping = mode == .crop
                let current = showsOriginal ? EditRecipe() : recipe
                let result = await canvas.render(current, appliesGeometry: !isCropping)
                if let result {
                    image = result
                    if isCropping || !current.hasGeometry {
                        photoSize = CGSize(width: result.width, height: result.height)
                    }
                }
                didFail = result == nil && image == nil
            }
            isRendering = false
        }
    }
}
