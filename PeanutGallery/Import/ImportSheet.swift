import SwiftUI

struct ImportSheet: View {
    @Bindable var model: ImportModel
    let onOpen: (ImportSession) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Import")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
        }
        .interactiveDismissDisabled(model.isImporting)
        .onAppear { model.scan() }
        .onDisappear { model.close() }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        switch model.phase {
        case .finished(let summary):
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") {
                    dismiss()
                    if let session = summary.session { onOpen(session) }
                }
            }
        case .importing:
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { model.cancelImport() }
            }
        default:
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .scanning(let done, let total):
            VStack(spacing: 12) {
                ProgressView()
                Text(total == 0 ? "Looking for photos…" : "Reading \(done) of \(total) photos")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
        case .ready(let plan):
            ready(plan)
        case .importing(let progress):
            VStack(spacing: 12) {
                ProgressView(value: progress.fraction)
                HStack {
                    Text("\(progress.completed) of \(progress.total)")
                    Spacer()
                    Text("\(progress.bytesCopied.formattedBytes) of \(progress.totalBytes.formattedBytes)")
                }
                .monospacedDigit()
                Text("Keep the card connected. If you cancel, photos already copied are kept.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(32)
        case .finished(let summary):
            finished(summary)
        case .failed(let message):
            ContentUnavailableView(
                "Import Failed", systemImage: "exclamationmark.triangle", description: Text(message)
            )
        }
    }

    @ViewBuilder private func ready(_ plan: ImportPlan) -> some View {
        let selection = plan.selection(includingDuplicates: model.includesDuplicates)
        let bytes = selection.reduce(0) { $0 + $1.fileSizeBytes }
        let shortfall = model.reviewsOnCard ? nil : model.shortfall(for: bytes)
        if plan.new.isEmpty && plan.duplicates.isEmpty {
            ContentUnavailableView(
                "No Photos Found", systemImage: "photo.on.rectangle.angled",
                description: Text("Choose a folder with RAW, JPEG, HEIC or PNG photos, such as DCIM on your card.")
            )
        } else {
            Form {
                Section("Session name") {
                    TextField("Session name", text: $model.title)
                }
                Section {
                    Text(summaryText(plan, newBytes: plan.new.reduce(0) { $0 + $1.fileSizeBytes }))
                    if !plan.duplicates.isEmpty {
                        Toggle("Import duplicates too", isOn: $model.includesDuplicates)
                    }
                } footer: {
                    if let shortfall {
                        Text("Not enough space. Free up \(shortfall.formattedBytes) and try again.")
                            .foregroundStyle(.red)
                    }
                }
                if model.canReviewOnCard {
                    Section {
                        Toggle("Review on the card", isOn: $model.reviewsOnCard)
                    } footer: {
                        Text(model.reviewsOnCard
                            ? "Nothing is copied until you’ve picked your keepers. Leave the card connected while you review."
                            : "Every photo is copied first, so you can unplug the card and review later.")
                    }
                }
                Section {
                    Button { model.startImport(plan) } label: {
                        Text(model.reviewsOnCard
                            ? "Review \(selection.count) Photos"
                            : "Import \(selection.count) Photos (\(bytes.formattedBytes))")
                            .frame(maxWidth: .infinity)
                    }
                    .prominentAction()
                    .controlSize(.large)
                    .disabled(selection.isEmpty || shortfall != nil)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }
        }
    }

    private func summaryText(_ plan: ImportPlan, newBytes: Int64) -> String {
        if plan.new.isEmpty { return "All \(plan.duplicates.count) photos are already imported." }
        let found = "Found \(plan.new.count) new \(plan.new.count == 1 ? "shot" : "shots") (\(newBytes.formattedBytes))"
        return plan.duplicates.isEmpty ? found : "\(found) — skipping \(plan.duplicates.count) already imported"
    }

    private func finished(_ summary: ImportSummary) -> some View {
        let isClean = summary.failedNames.isEmpty && !summary.wasCancelled
        return List {
            Section {
                Label {
                    Text("\(summary.wasCancelled ? "Import cancelled. " : "")^[\(summary.importedCount) photo](inflect: true) \(summary.isOnCard ? "ready to review" : "imported")")
                } icon: {
                    Image(systemName: isClean ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(isClean ? .green : .orange)
                }
            } footer: {
                if summary.ranOutOfSpace {
                    Text("Your device ran out of space. Free some up, then import again to get the rest.")
                } else if !summary.failedNames.isEmpty {
                    Text("If the card was disconnected, reconnect it and import again. Photos you already have will be skipped.")
                }
            }
            if !summary.failedNames.isEmpty {
                Section("Couldn’t import \(summary.failedNames.count)") {
                    ForEach(Array(summary.failedNames.enumerated()), id: \.offset) { Text($1).font(.footnote) }
                }
            }
        }
    }
}
