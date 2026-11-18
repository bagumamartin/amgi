import AmgiAppCore
import AmgiTheme
import AmgiUI
import AnkiKit
import SwiftUI

/// The review sheet for a core proposal: a write or destructive tool's plan
/// (the core's own preview text and structured output), shown before the
/// commit call. Nothing is written until the user approves; destructive
/// changes need an explicit confirmation and take a snapshot first (the
/// core does both on commit).
struct AssistantProposalReview: View {
    let proposal: ToolProposal
    let finish: (Bool) -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: AmgiSpacing.md) {
                        AssistantHead(.curious).frame(width: 44, height: 44)
                        Text(proposal.destructive
                             ? "This change can't be undone easily. Check it before it runs."
                             : "Check the change before it is saved. Nothing runs until you approve.")
                            .amgiFont(.caption)
                            .foregroundStyle(palette.textSecondary)
                    }
                }
                Section("Proposed change") {
                    Text(proposal.preview)
                        .amgiFont(.body)
                        .foregroundStyle(palette.textPrimary)
                        .textSelection(.enabled)
                }
                if let pretty = prettyJSON(proposal.structured), !pretty.isEmpty {
                    Section("Details") {
                        Text(pretty)
                            .amgiFont(.micro)
                            .foregroundStyle(palette.textSecondary)
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle(proposal.tool)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(proposal.destructive ? "Keep everything" : "Don't save") { finish(false) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(proposal.destructive ? "Confirm" : "Save", role: proposal.destructive ? .destructive : nil) {
                        finish(true)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func prettyJSON(_ value: ToolJSON) -> String? {
        guard case .object = value else { return nil }
        let data = try? JSONEncoder().encode(value)
        guard let data, let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        return pretty.flatMap { String(data: $0, encoding: .utf8) }
    }
}
