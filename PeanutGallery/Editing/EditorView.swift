import SwiftUI

struct EditorView: View {
    private struct Adjustment: Identifiable {
        let title: String
        let symbol: String
        let keyPath: WritableKeyPath<EditRecipe, Double>
        var isExposure = false
        var id: String { title }
    }

    private static let adjustments = [
        Adjustment(title: "Exposure", symbol: "plusminus.circle", keyPath: \.exposure, isExposure: true),
        Adjustment(title: "Highlights", symbol: "sun.max", keyPath: \.highlights),
        Adjustment(title: "Shadows", symbol: "moon", keyPath: \.shadows),
        Adjustment(title: "Contrast", symbol: "circle.lefthalf.filled", keyPath: \.contrast),
        Adjustment(title: "Warmth", symbol: "thermometer.medium", keyPath: \.temperature),
        Adjustment(title: "Tint", symbol: "drop", keyPath: \.tint),
        Adjustment(title: "Vibrance", symbol: "paintpalette", keyPath: \.vibrance),
    ]

    let shot: Shot
    @Environment(PhotoLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var model: EditorModel
    @State private var selected = adjustments[0].id
    @State private var isConfirmingDiscard = false
    @State private var isLeveling = false

    init(shot: Shot, source: ImageSource) {
        self.shot = shot
        _model = State(initialValue: EditorModel(source: source, recipe: shot.editRecipe, pixelSize: shot.pixelSize))
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            canvas.frame(maxWidth: .infinity, maxHeight: .infinity)
            controls
                .frame(maxWidth: 620)
                .padding(.bottom, 8)
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .onAppear { model.render() }
        .confirmationDialog("Discard your changes?", isPresented: $isConfirmingDiscard, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive) { dismiss() }
        }
    }

    private var topBar: some View {
        HStack {
            Button("Cancel") { if model.hasChanges { isConfirmingDiscard = true } else { dismiss() } }
            Spacer()
            Menu {
                Button("Copy Edits", systemImage: "doc.on.doc") { library.copyEdits(model.recipe, from: shot) }
                    .disabled(model.recipe.isIdentity)
                Button("Paste Edits", systemImage: "doc.on.clipboard") {
                    if let recipe = library.copiedRecipe { model.paste(recipe) }
                }
                .disabled(library.copiedRecipe == nil)
                Button("Reset to Original", systemImage: "arrow.counterclockwise", role: .destructive) { model.reset() }
                    .disabled(model.recipe.isIdentity)
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Edit Actions")
            Button("Save") {
                library.apply(model.recipe, to: shot)
                try? library.context.save()
                dismiss()
            }
            .fontWeight(.semibold)
            .foregroundStyle(model.hasChanges ? Color.sunshine : .white.opacity(0.4))
            .disabled(!model.hasChanges)
        }
        .padding(.horizontal)
        .frame(height: 48)
    }

    @ViewBuilder private var canvas: some View {
        if let image = model.image {
            if model.mode == .crop {
                CropCanvas(model: model, image: image)
            } else {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .overlay(alignment: .top) {
                        if model.showsOriginal {
                            Text("Original").font(.caption.weight(.semibold))
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(.black.opacity(0.6), in: .capsule)
                                .padding(8)
                        }
                    }
                    .onLongPressGesture(minimumDuration: 0.15) {} onPressingChanged: { model.showsOriginal = $0 }
                    .accessibilityElement()
                    .accessibilityLabel("Photo")
                    .accessibilityHint("Touch and hold to see the original")
            }
        } else if model.didFail {
            Label("Can’t open this photo", systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
        } else {
            ZStack {
                if let placeholder = library.images.cached(shot.id, size: .deck) ?? library.images.cached(shot.id, size: .grid) {
                    Image(decorative: placeholder, scale: 1).resizable().scaledToFit()
                }
                ProgressView()
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 14) {
            switch model.mode {
            case .adjust: adjustControls
            case .crop: cropControls
            }
            Picker("Tool", selection: Bindable(model).mode) {
                Text("Adjust").tag(EditorModel.Mode.adjust)
                Text("Crop").tag(EditorModel.Mode.crop)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 260)
        }
        .padding(.top, 12)
    }

    @ViewBuilder private var adjustControls: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(Self.adjustments) { adjustment in
                    chip(adjustment)
                }
            }
            .padding(.horizontal)
        }
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(.center, for: .alignment)
        if let adjustment = Self.adjustments.first(where: { $0.id == selected }) {
            RulerDial(
                value: Binding { model[adjustment.keyPath] } set: { model[adjustment.keyPath] = $0 },
                range: adjustment.isExposure ? -3...3 : -1...1,
                step: adjustment.isExposure ? 0.05 : 0.02,
                label: adjustment.title,
                format: adjustment.isExposure
                    ? { Self.signed($0, digits: 2) + " EV" }
                    : { Self.signed($0 * 100, digits: 0) }
            )
            .id(adjustment.id)
        }
    }

    private func chip(_ adjustment: Adjustment) -> some View {
        let isSelected = adjustment.id == selected
        let isChanged = model.recipe[keyPath: adjustment.keyPath] != 0
        return Button { selected = adjustment.id } label: {
            VStack(spacing: 4) {
                Image(systemName: adjustment.symbol).font(.title3).frame(height: 24)
                Text(adjustment.title).font(.caption2)
                Circle().fill(isChanged ? Color.sunshine : .clear).frame(width: 5, height: 5)
            }
            .frame(width: 72)
            .padding(.vertical, 6)
            .foregroundStyle(isSelected ? .white : .white.opacity(0.6))
            .background(isSelected ? .white.opacity(0.16) : .clear, in: .rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(adjustment.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var cropControls: some View {
        HStack(spacing: 6) {
            ForEach(AspectPreset.allCases) { preset in
                Button { model.select(preset) } label: {
                    HStack(spacing: 4) {
                        Text(preset.title)
                        if model.aspect == preset, preset != .free, preset != .square {
                            Image(systemName: "rotate.right").font(.caption2)
                        }
                    }
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 9).padding(.vertical, 7)
                    .background(model.aspect == preset ? .white.opacity(0.2) : .clear, in: .capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(model.aspect == preset ? .isSelected : [])
            }
        }
        RulerDial(
            value: Binding { model.recipe.straighten } set: { model.straighten(to: $0) },
            range: -45...45, step: 0.1, label: "Straighten",
            format: { Self.signed($0, digits: 1) + "°" }
        )
        Button {
            isLeveling = true
            Task {
                await model.autoLevel()
                isLeveling = false
            }
        } label: {
            Label(model.message ?? "Auto Level", systemImage: "level")
                .font(.subheadline.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .tint(.white)
        .disabled(isLeveling)
    }

    private static func signed(_ value: Double, digits: Int) -> String {
        let text = value.formatted(.number.precision(.fractionLength(digits)).sign(strategy: .always(includingZero: false)))
        return text
    }
}
