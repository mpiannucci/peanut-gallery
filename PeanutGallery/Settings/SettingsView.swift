import SwiftUI

struct SettingsView: View {
    @Environment(PhotoLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @AppStorage(RetentionPolicy.daysKey) private var retentionDays = 0
    @AppStorage(BurstGrouper.enabledKey) private var groupsBursts = true
    @AppStorage(SharpnessAnalyzer.enabledKey) private var showsSharpness = true
    @AppStorage(ReviewTipsView.seenKey) private var hasSeenTips = false
    @State private var report: StorageReport?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Delete automatically", selection: Binding {
                        retentionDays
                    } set: {
                        RetentionPolicy.choose(days: $0)
                    }) {
                        ForEach(RetentionPolicy.choices, id: \.self) { days in
                            Text(days == 0 ? "Never" : "After \(days) days").tag(days)
                        }
                    }
                } header: {
                    Text("Discarded photos")
                } footer: {
                    Text(retentionDays == 0
                        ? "Discarded photos stay until you delete them."
                        : "Photos you’ve already discarded get the full \(retentionDays) days from when you chose this. Kept, maybe and unreviewed photos are never deleted automatically.")
                }
                Section("Reviewing") {
                    Toggle("Group bursts", isOn: $groupsBursts)
                    Toggle("Point out soft and sharpest photos", isOn: $showsSharpness)
                    Button("Show Review Tips Again") { hasSeenTips = false }
                        .disabled(!hasSeenTips)
                }
                Section {
                    row("Kept", report?.keptBytes)
                    row("Maybe", report?.maybeBytes)
                    row("Unreviewed", report?.unreviewedBytes)
                    row("Discarded", report?.discardedBytes)
                    row("Previews", report?.previewBytes)
                    row("Free on this device", report?.availableBytes)
                } header: {
                    Text("Storage")
                } footer: {
                    Text("iOS clears previews by itself when space runs low.")
                }
                Section {
                    if let report {
                        ShareLink(item: report.diagnostics) {
                            Label("Share Diagnostics", systemImage: "square.and.arrow.up")
                        }
                    }
                    LabeledContent("Version", value: StorageReport.appVersion)
                } header: {
                    Text("Feedback")
                } footer: {
                    Text("In TestFlight builds, take a screenshot and tap Share Beta Feedback to tell us what you think. Diagnostics hold only the totals above and your device model, never photos or file names.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task { report = await StorageReport.make(for: library) }
        }
    }

    private func row(_ title: LocalizedStringKey, _ bytes: Int64?) -> some View {
        LabeledContent(title) { Text(bytes?.formattedBytes ?? "—").monospacedDigit() }
    }
}
