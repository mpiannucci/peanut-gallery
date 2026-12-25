import SwiftUI
import UIKit

/// Aspect-fit photo with pinch, pan and double-tap zoom to 100%.
///
/// All the card's gestures live here in UIKit so they can be arbitrated exactly: swiping to
/// triage works only at fit scale, and panning only while zoomed in.
struct ZoomablePhotoView: UIViewRepresentable {
    var preview: CGImage?
    var fullResolution: CGImage?
    /// Full-size pixel width of the photo, which defines 100%.
    var pixelWidth: Int?
    /// Increment to toggle zoom from the keyboard.
    var zoomToggle: Int
    /// A photo that isn't the one in use goes back to fitting the screen.
    var isActive = true
    /// Photos sharing a link zoom and pan together.
    var link: ZoomLink?
    var onTap: () -> Void
    var onZoomChanged: (Bool) -> Void
    var onDrag: (CGSize) -> Void
    /// Translation and velocity when the finger lifts; `nil` if the drag was interrupted.
    var onDragEnded: ((translation: CGSize, velocity: CGSize)?) -> Void

    func makeUIView(context: Context) -> ZoomingPhotoScrollView {
        let view = ZoomingPhotoScrollView()
        view.lastZoomToggle = zoomToggle
        view.link = link
        link?.add(view)
        return view
    }

    func updateUIView(_ view: ZoomingPhotoScrollView, context: Context) {
        view.onTap = onTap
        view.onZoomChanged = onZoomChanged
        view.onDrag = onDrag
        view.onDragEnded = onDragEnded
        view.photoPixelWidth = pixelWidth
        view.setImage(fullResolution ?? preview)
        if !isActive, view.zoomScale > 1 { view.setZoomScale(1, animated: false) }
        if view.lastZoomToggle != zoomToggle {
            view.lastZoomToggle = zoomToggle
            view.toggleZoom(at: nil)
        }
    }
}

/// Keeps several photos at the same zoom, looking at the same part of the frame.
@MainActor
final class ZoomLink {
    struct Position: Equatable {
        /// Relative to the photo fitting its view.
        var scale: CGFloat = 1
        /// Middle of the view as a fraction of the photo's size.
        var center = CGPoint(x: 0.5, y: 0.5)
    }

    private let views = NSHashTable<ZoomingPhotoScrollView>.weakObjects()
    /// Where a photo that arrives while zoomed in should start.
    private(set) var position = Position()

    func add(_ view: ZoomingPhotoScrollView) { views.add(view) }

    func move(to position: Position, from source: ZoomingPhotoScrollView, animated: Bool = false) {
        self.position = position
        for view in views.allObjects where view !== source && view.window != nil {
            view.follow(position, animated: animated)
        }
    }
}

final class ZoomingPhotoScrollView: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    var onTap: () -> Void = {}
    var onZoomChanged: (Bool) -> Void = { _ in }
    var onDrag: (CGSize) -> Void = { _ in }
    var onDragEnded: ((translation: CGSize, velocity: CGSize)?) -> Void = { _ in }
    var photoPixelWidth: Int?
    var lastZoomToggle = 0
    weak var link: ZoomLink?

    private let imageView = UIImageView()
    private let swipe = UIPanGestureRecognizer()
    private var currentImage: CGImage?
    private var fittedBounds = CGSize.zero
    private var isZoomed = false
    /// Set while matching a linked photo, so the change isn't sent back.
    private var isFollowing = false

    init() {
        super.init(frame: .zero)
        delegate = self
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        backgroundColor = .clear
        imageView.contentMode = .scaleAspectFit
        addSubview(imageView)

        panGestureRecognizer.isEnabled = false
        swipe.addTarget(self, action: #selector(handleSwipe))
        swipe.maximumNumberOfTouches = 1
        swipe.delegate = self
        addGestureRecognizer(swipe)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.require(toFail: doubleTap)
        addGestureRecognizer(tap)

        isAccessibilityElement = true
        accessibilityTraits = .image
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func setImage(_ image: CGImage?) {
        guard image !== currentImage else { return }
        let aspect = { (image: CGImage) in Double(image.width) / Double(image.height) }
        let changesShape = image.flatMap { new in currentImage.map { abs(aspect(new) / aspect($0) - 1) > 0.01 } } ?? true
        currentImage = image
        imageView.image = image.map { UIImage(cgImage: $0) }
        // Swapping a preview for the full-resolution image must not disturb the zoom.
        if changesShape { fittedBounds = .zero }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != fittedBounds { fit() }
        centerContent()
    }

    private func fit() {
        guard let image = currentImage, bounds.width > 0, bounds.height > 0 else { return }
        fittedBounds = bounds.size
        zoomScale = 1
        let imageSize = CGSize(width: image.width, height: image.height)
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        imageView.frame = CGRect(origin: .zero, size: size)
        contentSize = size
        maximumZoomScale = oneToOneScale * 2
        updateZoomState()
        if let link, link.position.scale > 1.01 { follow(link.position, animated: false) }
    }

    /// Zoom at which one photo pixel covers one screen pixel, but never less than a useful 2x.
    private var oneToOneScale: CGFloat {
        guard let image = currentImage, imageView.bounds.width > 0 else { return 2 }
        let pixels = CGFloat(photoPixelWidth ?? image.width)
        return max(2, pixels / (imageView.bounds.width * traitCollection.displayScale))
    }

    private func centerContent() {
        let x = max(0, (bounds.width - contentSize.width) / 2)
        let y = max(0, (bounds.height - contentSize.height) / 2)
        let inset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        guard contentInset != inset else { return }
        contentInset = inset
        if zoomScale <= 1 { contentOffset = CGPoint(x: -x, y: -y) }
    }

    func toggleZoom(at point: CGPoint?) {
        guard currentImage != nil else { return }
        if zoomScale > 1.01 {
            setZoomScale(1, animated: true)
            link?.move(to: .init(), from: self, animated: true)
            return
        }
        let target = oneToOneScale
        let center = point ?? CGPoint(x: imageView.bounds.midX, y: imageView.bounds.midY)
        zoom(to: target, around: center, animated: true)
        link?.move(
            to: .init(scale: target, center: CGPoint(
                x: center.x / imageView.bounds.width, y: center.y / imageView.bounds.height
            )), from: self, animated: true
        )
    }

    private func zoom(to scale: CGFloat, around center: CGPoint, animated: Bool) {
        let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
        zoom(to: CGRect(
            x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height
        ), animated: animated)
    }

    func follow(_ position: ZoomLink.Position, animated: Bool) {
        guard currentImage != nil, imageView.bounds.width > 0 else { return }
        isFollowing = true
        defer { isFollowing = false }
        if position.scale <= 1.01 {
            setZoomScale(1, animated: animated)
            return
        }
        maximumZoomScale = max(maximumZoomScale, position.scale)
        let center = CGPoint(
            x: position.center.x * imageView.bounds.width, y: position.center.y * imageView.bounds.height
        )
        if animated {
            zoom(to: position.scale, around: center, animated: true)
            return
        }
        zoomScale = position.scale
        centerContent()
        // Stay inside the photo, or centered when it is smaller than the view.
        let clamp = { (offset: CGFloat, content: CGFloat, view: CGFloat, inset: CGFloat) in
            content <= view ? -inset : min(max(offset, 0), content - view)
        }
        contentOffset = CGPoint(
            x: clamp(center.x * zoomScale - bounds.width / 2, contentSize.width, bounds.width, contentInset.left),
            y: clamp(center.y * zoomScale - bounds.height / 2, contentSize.height, bounds.height, contentInset.top)
        )
    }

    /// Only a finger moves the other photos. Layout and animations settle each one by itself.
    private func tellLink() {
        guard let link, !isFollowing, isTracking || isDragging || isDecelerating || isZooming || isZoomBouncing,
              contentSize.width > 0, contentSize.height > 0 else { return }
        link.move(to: .init(scale: zoomScale, center: CGPoint(
            x: (contentOffset.x + bounds.width / 2) / contentSize.width,
            y: (contentOffset.y + bounds.height / 2) / contentSize.height
        )), from: self)
    }

    private func updateZoomState() {
        let zoomed = zoomScale > 1.01
        panGestureRecognizer.isEnabled = zoomed
        swipe.isEnabled = !zoomed
        guard zoomed != isZoomed else { return }
        isZoomed = zoomed
        // Zooming can start inside a SwiftUI update (keyboard, rotation), where state changes
        // are dropped, so report on the next turn of the run loop.
        Task { [weak self] in
            guard let self, isZoomed == zoomed else { return }
            onZoomChanged(zoomed)
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContent()
        updateZoomState()
        tellLink()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { tellLink() }

    @objc private func handleTap() { onTap() }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        toggleZoom(at: recognizer.location(in: imageView))
    }

    @objc private func handleSwipe(_ recognizer: UIPanGestureRecognizer) {
        // Measured in the window because the card itself moves under the finger.
        let translation = recognizer.translation(in: window)
        let velocity = recognizer.velocity(in: window)
        let offset = CGSize(width: translation.x, height: translation.y)
        switch recognizer.state {
        case .began, .changed: onDrag(offset)
        case .ended: onDragEnded((offset, CGSize(width: velocity.x, height: velocity.y)))
        case .cancelled, .failed: onDragEnded(nil)
        default: break
        }
    }
}
