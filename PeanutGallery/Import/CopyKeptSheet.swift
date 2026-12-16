import SwiftUI

/// Copies kept photos from the card, showing progress and the result.
struct CopyKeptSheet: View {
    let session: ImportSession
    @Environment(PhotoLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var progress = ImportProgress()
    @State private var summary: CardCopySummary?
    @State private var errorMessage: String?
    @State private var task: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Group {
                if let summary {
                    finished(summary)
                } else if let errorMessage {
                    ContentUnavailableView(
                        "Couldn’t Copy", systemImage: "exclamationmark.triangle", description: Text(errorMessage)
                    )
                } else {
                    VStack(spacing: 12) {
                        ProgressView(value: progress.fraction)
                        HStack {
                            Text("\(progress.completed) of \(progress.total)")
                            Spacer()
                            Text("\(progress.bytesCopied.formattedBytes) of \(progress.totalBytes.formattedBytes)")
                        }
                        .monospacedDigit()
                        Text("Keep the card connected.").font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(32)
                }
            }
            .navigationTitle("Copy Kept Photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if summary == nil && errorMessage == nil {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { task?.cancel() } }
                } else {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(summary == nil && errorMessage == nil)
        .onAppear(perform: start)
    }

    private func start() {
        guard task == nil else { return }
        let needed = session.metrics.keptOnCardBytes
        if let available = library.storage.availableBytes, needed > available {
            errorMessage = "Free up \((needed - available).formattedBytes) on this device and try again."
            return
        }
        task = Task {
            let activity = LongRunningActivity(name: "Copy kept photos")
            defer { activity.end() }
            do {
                summary = try await ImportService(context: library.context, storage: library.storage)
                    .copyKept(in: session, library: library) { progress = $0 }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func finished(_ summary: CardCopySummary) -> some View {
        let isClean = summary.failedNames.isEmpty && !summary.wasCancelled
        return List {
            Section {
                Label {
                    Text("\(summary.wasCancelled ? "Stopped. " : "")^[\(summary.copiedCount) photo](inflect: true) copied to this device")
                } icon: {
                    Image(systemName: isClean ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(isClean ? .green : .orange)
                }
            } footer: {
                if summary.ranOutOfSpace {
                    Text("Your device ran out of space. Free some up, then copy again to get the rest.")
                } else if !isClean {
                    Text("The rest are still on the card. You can copy again at any time.")
                }
            }
            if !summary.failedNames.isEmpty {
                Section("Couldn’t copy \(summary.failedNames.count)") {
                    ForEach(Array(summary.failedNames.enumerated()), id: \.offset) { Text($1).font(.footnote) }
                }
            }
        }
    }
}
