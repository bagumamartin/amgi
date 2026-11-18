import AmgiAppCore
import AmgiTheme
import AmgiUI
import SwiftUI

/// The explicit consent step before the first cloud turn to a provider
/// (App Store guideline 5.1.2(i)). It names the provider and says plainly
/// what is sent — the user's messages plus the attached cards, notes, decks
/// or book text used as context, and any photos or PDFs — and that the
/// on-device Apple Foundation Models need no consent.
struct AssistantCloudConsentSheet: View {
    let provider: AssistantProvider
    /// `true` = allow (and send what was held), `false` = not now.
    let onDecision: (Bool) -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: AmgiSpacing.lg) {
                ProviderMark(provider: provider, size: 56)
                Text("Send your messages to \(provider.title)?")
                    .amgiFont(.sectionHeading)
                    .foregroundStyle(palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                    point("Your messages are sent to \(provider.title), under your own account. Ijuka runs no server in between.", systemImage: "paperplane")
                    point("The cards, notes, decks or book text you attach go along as context, and so do any photos or PDFs you attach.", systemImage: "doc.text")
                    point("Apple Intelligence runs on this device, so it never needs this consent.", systemImage: "apple.intelligence")
                }
                Spacer(minLength: 0)
                Button {
                    onDecision(true)
                } label: {
                    Text("Allow \(provider.title)")
                        .amgiFont(size: 15, weight: .semibold)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .amgiProminentButtonStyle()
                .tint(palette.accent)
                Button("Not Now", role: .cancel) { onDecision(false) }
                    .amgiFont(.body)
                    .foregroundStyle(palette.textPrimary)
                    .frame(maxWidth: .infinity, minHeight: 40)
            }
            .padding(AmgiSpacing.xl)
            .navigationTitle("Cloud AI")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onDecision(false) }
                }
            }
        }
        .presentationDetents([.medium, .large])
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 380)
        #endif
    }

    private func point(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .amgiFont(.body)
            .foregroundStyle(palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
