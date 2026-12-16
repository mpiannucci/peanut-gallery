import CoreGraphics
import Vision

enum HorizonDetector {
    /// Clockwise degrees that would level the photo, or `nil` when no believable horizon is found.
    static func correction(for image: CGImage) async -> Double? {
        await ImageWork.run(.analysis, isUrgent: true) { detect(in: image) }
    }

    private static func detect(in image: CGImage) -> Double? {
        let request = VNDetectHorizonRequest()
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil,
              let horizon = request.results?.first
        else { return nil }
        // Vision reports the turn in Core Image's counterclockwise direction; recipes are clockwise.
        let degrees = -Double(horizon.angle) * 180 / .pi
        return abs(degrees) <= 20 ? degrees : nil
    }
}
