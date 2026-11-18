import AmgiTheme
import AmgiUI
import AnkiKit
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Agent access settings — deliberately free of implementation
/// vocabulary where possible. This pane explains setup and answers: who may
/// connect, how much they may do, and how to point an assistant at Ijuka.
#if os(macOS)
struct MCPServerSettingsView: View {
    @State private var manager = MCPManager.shared
    @State private var copiedLabel: String?
    @Environment(\.palette) private var palette

    var body: some View {
        form
            .navigationTitle("Agents")
    }

    private var form: some View {
        Form {
            accessSection
            setupSection
        }
    }

    // MARK: Access & safety

    private var accessSection: some View {
        Section {
            Toggle("Let AI assistants work with Ijuka", isOn: enabledBinding)
            if manager.settings.enabled {
                Picker("They can…", selection: tierBinding) {
                    Text("Only look").tag(ToolTier.readOnly)
                    Text("Look and add notes").tag(ToolTier.safeWrite)
                    Text("Do everything, including delete").tag(ToolTier.full)
                }
                .pickerStyle(.radioGroup)
            }
        } header: {
            Text("Agent Access")
        } footer: {
            Text(accessFooter)
        }
    }

    private var accessFooter: String {
        guard manager.settings.enabled else {
            return "While off, assistants cannot connect at all."
        }
        switch manager.settings.tier {
        case .readOnly:
            return "Assistants can browse decks, search notes, render cards, and read stats — nothing is ever changed."
        case .safeWrite:
            return "Assistants can create and edit notes, manage tags, decks, media, and settings. Deletions stay locked."
        case .full:
            return "Assistants can also delete notes and decks. A backup is taken first."
        }
    }

    // MARK: Setup instructions

    /// The helper ships inside the app bundle at a stable path; each client
    /// gets a copyable one-liner. Ijuka is sandboxed, so it does not write
    /// other apps' config files — copy only.
    private var setupSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Helper")
                        .amgiFont(.captionBold)
                        .foregroundStyle(palette.textSecondary)
                    Spacer()
                    Button(copiedLabel == "helper" ? "Copied" : "Copy") {
                        copy(manager.helperPath, label: "helper")
                    }
                }
                Text(manager.helperPath)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: AmgiRadius.small)
                            .fill(palette.textSecondary.opacity(0.12))
                    )
            }
            ForEach(manager.connectionSnippets) { snippet in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(snippet.label)
                            .amgiFont(.captionBold)
                            .foregroundStyle(palette.textSecondary)
                        Spacer()
                        Button(copiedLabel == snippet.id ? "Copied" : "Copy") {
                            copy(snippet.text, label: snippet.id)
                        }
                    }
                    Text(snippet.text)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: AmgiRadius.small)
                                .fill(palette.textSecondary.opacity(0.12))
                        )
                }
            }
        } header: {
            Text("Connect an AI assistant")
        } footer: {
            Text("Point your MCP client at the bundled helper (STDIO). Ijuka serves the tools itself, whether the app is open or not — the helper starts it in the background when needed. The shared collection is always the profile you are using in Ijuka.")
        }
    }

    private func copy(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedLabel = label
        Task {
            try? await Task.sleep(for: .seconds(2))
            copiedLabel = nil
        }
    }

    // MARK: Bindings

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { manager.settings.enabled },
            set: { newValue in manager.update { $0.enabled = newValue } }
        )
    }
    private var tierBinding: Binding<ToolTier> {
        Binding(
            get: { manager.settings.tier },
            set: { newValue in manager.update { $0.tier = newValue } }
        )
    }
}
#else
struct MCPServerSettingsView: View {
    var body: some View {
        ContentUnavailableView(
            "Mac Only",
            systemImage: "desktopcomputer",
            description: Text("AI assistants connect through Ijuka for Mac.")
        )
    }
}
#endif

#if DEBUG
#Preview {
    NavigationStack {
        MCPServerSettingsView()
    }
}
#endif
