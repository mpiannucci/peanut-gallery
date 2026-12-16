import Foundation

/// A non-destructive edit, stored as JSON on `Shot.editRecipeData`.
///
/// Tone and colour values run from -1 to 1 with 0 meaning unchanged, and white balance is relative
/// to the photo's own, so one recipe makes sense when pasted onto other photos.
struct EditRecipe: Codable, Equatable, Hashable, Sendable {
    /// Stops, from -3 to 3.
    var exposure = 0.0
    var highlights = 0.0
    var shadows = 0.0
    var contrast = 0.0
    /// Positive is warmer.
    var temperature = 0.0
    /// Positive is more magenta.
    var tint = 0.0
    var vibrance = 0.0
    /// Clockwise degrees.
    var straighten = 0.0
    /// Part of the straightened photo to keep; `nil` keeps as much as possible.
    var crop: CropRect?

    var isIdentity: Bool { self == EditRecipe() }
    var hasGeometry: Bool { straighten != 0 || crop != nil }

    /// This recipe's light and colour, with another recipe's straightening and crop.
    func keepingGeometry(of other: EditRecipe) -> EditRecipe {
        var result = self
        result.straighten = other.straighten
        result.crop = other.crop
        return result
    }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case exposure, highlights, shadows, contrast, temperature, tint, vibrance, straighten, crop
    }

    /// Missing fields fall back to unchanged, so recipes survive controls being added later.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func number(_ key: CodingKeys) throws -> Double { try values.decodeIfPresent(Double.self, forKey: key) ?? 0 }
        exposure = try number(.exposure)
        highlights = try number(.highlights)
        shadows = try number(.shadows)
        contrast = try number(.contrast)
        temperature = try number(.temperature)
        tint = try number(.tint)
        vibrance = try number(.vibrance)
        straighten = try number(.straighten)
        crop = try values.decodeIfPresent(CropRect.self, forKey: .crop)
    }
}

/// A rectangle in fractions of the photo's width and height, with the origin at the top left.
struct CropRect: Codable, Equatable, Hashable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    static let full = CropRect(x: 0, y: 0, width: 1, height: 1)

    var midX: Double { x + width / 2 }
    var midY: Double { y + height / 2 }
}

extension Shot {
    /// Setting an unchanged recipe clears the edit. Any change makes the last export out of date.
    var editRecipe: EditRecipe? {
        get { editRecipeData.flatMap { try? JSONDecoder().decode(EditRecipe.self, from: $0) } }
        set {
            let recipe = newValue?.isIdentity == true ? nil : newValue
            guard recipe != editRecipe else { return }
            editRecipeData = recipe.flatMap { try? JSONEncoder().encode($0) }
            exportedAt = nil
        }
    }
}
