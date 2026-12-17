import SwiftUI

/// A Sunday-comic palette: blue sky, red roof, green hedge, yellow bird and black ink.
/// The culling deck itself stays black so that nothing tints how a photo is judged.
extension Color {
    static let ink = Color(red: 0.08, green: 0.10, blue: 0.11)
    /// Main actions and selection. Always paired with `ink`.
    static let sunshine = Color(red: 0.99, green: 0.88, blue: 0.20)
    static let keep = Color(red: 0.55, green: 0.76, blue: 0.27)
    static let discard = Color(red: 0.91, green: 0.29, blue: 0.22)
}

extension ShapeStyle where Self == Color {
    static var keep: Color { .keep }
    static var discard: Color { .discard }
}

extension TriageStatus {
    var title: LocalizedStringKey {
        switch self {
        case .unreviewed: "Unreviewed"
        case .maybe: "Maybe"
        case .kept: "Kept"
        case .discarded: "Discarded"
        }
    }

    var symbol: String {
        switch self {
        case .unreviewed: "circle.dashed"
        case .maybe: "questionmark.circle.fill"
        case .kept: "checkmark.circle.fill"
        case .discarded: "xmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .unreviewed: .secondary
        case .maybe: .sunshine
        case .kept: .keep
        case .discarded: .discard
        }
    }
}

extension Int64 {
    var formattedBytes: String { formatted(.byteCount(style: .file)) }
}

/// The screen's main action: ink on yellow.
struct ProminentAction: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .buttonStyle(.borderedProminent)
            .tint(.sunshine)
            .fontWeight(.semibold)
            .foregroundStyle(isEnabled ? AnyShapeStyle(Color.ink) : AnyShapeStyle(.secondary))
    }
}

extension View {
    func prominentAction() -> some View { modifier(ProminentAction()) }

    func skyBackground() -> some View {
        background {
            LinearGradient(colors: [Color(.skyTop), Color(.skyBottom)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
    }
}

struct FormatPill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(.black.opacity(0.6), in: .rect(cornerRadius: 4))
            .foregroundStyle(.white)
    }
}

/// Grid-sized thumbnail that fills its frame.
struct ThumbnailView: View {
    let source: ImageSource?
    @Environment(PhotoLibrary.self) private var library
    @State private var image: CGImage?

    var body: some View {
        let shown = image ?? source.flatMap { library.images.cached($0.id, size: .grid) }
        Color(.secondarySystemFill)
            .overlay {
                if let shown { Image(decorative: shown, scale: 1).resizable().scaledToFill() }
            }
            .clipped()
            .task(id: source) {
                guard let source else { return }
                let loaded = await library.images.preview(for: source, size: .grid)
                if !Task.isCancelled { image = loaded }
            }
    }
}

/// Presents any error that a user action produced.
struct ErrorAlert: ViewModifier {
    @Binding var message: String?

    func body(content: Content) -> some View {
        content.alert("Something Went Wrong", isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(message ?? "")
        }
    }
}

struct RenameAlert: ViewModifier {
    @Binding var session: ImportSession?
    @Environment(PhotoLibrary.self) private var library
    @State private var title = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: session?.id) { title = session?.title ?? "" }
            .alert("Rename Session", isPresented: Binding(
                get: { session != nil }, set: { if !$0 { session = nil } }
            ), presenting: session) { session in
                TextField("Name", text: $title)
                Button("Cancel", role: .cancel) {}
                Button("Rename") { try? library.rename(session, to: title) }
            }
    }
}
