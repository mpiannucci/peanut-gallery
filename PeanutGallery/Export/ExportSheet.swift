import SwiftUI

struct ExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var model: ExportModel

    init(shots: [Shot], library: PhotoLibrary) {
        _model = State(initialValue: ExportModel(shots: shots, library: library))
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(model.shots.count == 1 ? "Export Photo" : "Export \(model.shots.count) Photos")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if model.isWorking {
                            Button("Cancel") { model.cancel() }
                        } else {
                            Button("Close") { dismiss() }
                        }
                    }
                }
        }
        .interactiveDismissDisabled(model.isWorking)
        .presentationDetents([.medium, .large])
        .sheet(isPresented: isSharing) {
            if case .sharing(let urls) = model.phase {
                ShareSheet(urls: urls) { model.shareEnded(completed: $0) }
            }
        }
    }

    private var isSharing: Binding<Bool> {
        Binding {
            if case .sharing = model.phase { true } else { false }
        } set: { isPresented in
            if !isPresented { model.shareEnded(completed: false) }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .options, .sharing:
            options
        case .working(let completed, let total):
            VStack(spacing: 12) {
                ProgressView(value: Double(completed), total: Double(max(total, 1)))
                Text("\(completed) of \(total)").monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(32)
        case .finished(let exported, let failures, let cancelled):
            finished(exported: exported, failures: failures, cancelled: cancelled)
        case .accessDenied:
            ContentUnavailableView {
                Label("Photos Access Needed", systemImage: "lock")
            } description: {
                Text("Allow Peanut Gallery to add photos in Settings, then export again.")
            } actions: {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
        }
    }

    private var options: some View {
        Form {
            if model.containsRaw || model.containsEdits {
                Section {
                    Picker("Format", selection: $model.format) {
                        Text(model.containsEdits ? "JPEG with Edits (Full Resolution)" : "JPEG (Full Resolution)").tag(ExportFormat.jpeg)
                        Text("Original File").tag(ExportFormat.original)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    if model.containsPairs, model.format == .jpeg {
                        Toggle("Use camera JPEG when available", isOn: $model.preferCameraJpeg)
                    }
                } header: {
                    Text(model.containsEdits ? "RAW and edited photos" : "RAW photos")
                } footer: {
                    Text(model.containsEdits
                        ? "Original files don’t include your edits. Other photos are always exported unchanged."
                        : "Photos that aren’t RAW are always exported unchanged.")
                }
            }
            Section {
                Button { model.saveToCameraRoll() } label: {
                    Label("Save to Camera Roll", systemImage: "photo.badge.plus")
                }
                Button { model.share() } label: {
                    Label("Share…", systemImage: "square.and.arrow.up")
                }
            }
        }
    }

    private func finished(exported: Int, failures: [String], cancelled: Bool) -> some View {
        List {
            Section {
                Label {
                    Text(cancelled ? "Export cancelled. ^[\(exported) photo](inflect: true) exported."
                         : "^[\(exported) photo](inflect: true) exported")
                } icon: {
                    Image(systemName: failures.isEmpty && !cancelled ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(failures.isEmpty && !cancelled ? .green : .orange)
                }
            }
            if !failures.isEmpty {
                Section("Not exported") {
                    ForEach(failures, id: \.self) { Text($0).font(.footnote) }
                }
            }
        }
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let urls: [URL]
    let onEnd: (Bool) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in onEnd(completed) }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
