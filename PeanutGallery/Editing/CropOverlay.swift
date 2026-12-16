import SwiftUI

/// The whole photo, turned in place, with a level crop frame over it.
struct CropCanvas: View {
    let model: EditorModel
    let image: CGImage
    @State private var dragStart: CropRect?

    var body: some View {
        GeometryReader { proxy in
            let size = fit(CGSize(width: image.width, height: image.height), in: proxy.size)
            let crop = model.crop
            let frame = CGRect(
                x: crop.x * size.width, y: crop.y * size.height,
                width: crop.width * size.width, height: crop.height * size.height
            )
            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1).resizable()
                    .rotationEffect(.degrees(model.recipe.straighten))
                    .frame(width: size.width, height: size.height)
                    .clipped()
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: size))
                    path.addRect(frame)
                }
                .fill(.black.opacity(0.6), style: FillStyle(eoFill: true))
                thirds(in: frame)
                Color.clear
                    .contentShape(.rect)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                    .gesture(drag(in: size) { model.moveCrop(from: $0, dx: $1, dy: $2) })
                ForEach(CropGeometry.Corner.allCases, id: \.self) { corner in
                    Circle().fill(Color.sunshine).frame(width: 16, height: 16)
                        .frame(width: 44, height: 44).contentShape(.rect)
                        .position(x: corner.isLeft ? frame.minX : frame.maxX, y: corner.isTop ? frame.minY : frame.maxY)
                        .gesture(drag(in: size) { model.resizeCrop(from: $0, corner: corner, dx: $1, dy: $2) })
                }
            }
            .coordinateSpace(.named("crop"))
            .frame(width: size.width, height: size.height)
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .padding(22)
        .accessibilityElement()
        .accessibilityLabel("Crop")
    }

    private func thirds(in frame: CGRect) -> some View {
        Path { path in
            path.addRect(frame)
            for third in [1.0 / 3, 2.0 / 3] {
                path.move(to: CGPoint(x: frame.minX + frame.width * third, y: frame.minY))
                path.addLine(to: CGPoint(x: frame.minX + frame.width * third, y: frame.maxY))
                path.move(to: CGPoint(x: frame.minX, y: frame.minY + frame.height * third))
                path.addLine(to: CGPoint(x: frame.maxX, y: frame.minY + frame.height * third))
            }
        }
        .stroke(.white.opacity(0.7), lineWidth: 1)
        .allowsHitTesting(false)
    }

    private func drag(in size: CGSize, apply: @escaping (CropRect, Double, Double) -> Void) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("crop"))
            .onChanged { drag in
                let start = dragStart ?? model.crop
                dragStart = start
                apply(start, drag.translation.width / size.width, drag.translation.height / size.height)
            }
            .onEnded { _ in dragStart = nil }
    }

    private func fit(_ photo: CGSize, in space: CGSize) -> CGSize {
        let scale = min(space.width / photo.width, space.height / photo.height)
        return CGSize(width: max(1, photo.width * scale), height: max(1, photo.height * scale))
    }
}
