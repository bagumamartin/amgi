import AmgiAppCore
import AmgiTheme
import AmgiUI
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The message box: attached contexts and files as chips, the text field,
/// and a bottom bar with the + menu, the model picker and Send.
struct AssistantComposer: View {
    @Bindable var engine: AssistantEngine
    var focused: FocusState<Bool>.Binding
    let send: () -> Void
    let showContextPicker: () -> Void
    let showConnections: () -> Void

    @Environment(\.palette) private var palette
    @State private var showsPhotoPicker = false
    @State private var showsFileImporter = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var attachError: String?

    private var canSend: Bool { !engine.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.md) {
            if !engine.contexts.isEmpty || !engine.attachments.isEmpty {
                chips
            }
            TextField(placeholder, text: $engine.draft, axis: .vertical)
                .amgiFont(.body)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .focused(focused)
                #if os(macOS)
                .submitLabel(.send)
                .onSubmit(send)
                #else
                .submitLabel(.return)
                #endif
                .padding(.horizontal, AmgiSpacing.xs)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .contentShape(Rectangle())
                .accessibilityIdentifier("assistant.composer")
            if let attachError {
                Text(attachError)
                    .amgiFont(.micro)
                    .foregroundStyle(palette.warning)
                    .padding(.horizontal, AmgiSpacing.xs)
            }
            HStack(spacing: 6) {
                plusMenu
                AssistantModelMenu(engine: engine, showConnections: showConnections)
                if engine.model.provider == .chatGPT {
                    ChatGPTPlanIndicator(compact: true)
                        .layoutPriority(-1)
                        .transition(.opacity)
                }
                Spacer(minLength: 0)
                #if os(iOS)
                // iPad's keyboard has its own hide key; only the iPhone
                // keyboard needs one here.
                if focused.wrappedValue, UIDevice.current.userInterfaceIdiom == .phone {
                    Button { focused.wrappedValue = false } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(palette.textSecondary)
                            .frame(width: 34, height: 34)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    .accessibilityLabel("Hide keyboard")
                    .accessibilityIdentifier("assistant.hideKeyboard")
                }
                #endif
                sendButton
            }
        }
        .padding(AmgiSpacing.md)
        // The whole box is the place to type, not just the line of text:
        // a tap anywhere that isn't a control focuses the field. Buttons,
        // menus and chip ✕s inside take their own taps first.
        .contentShape(RoundedRectangle(cornerRadius: AmgiRadius.card, style: .continuous))
        .onTapGesture { focused.wrappedValue = true }
        .animation(AmgiMotion.quick, value: focused.wrappedValue)
        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(palette.separator.opacity(0.75), lineWidth: 0.75)
        }
        .amgiChromeShadow(RoundedRectangle(cornerRadius: 20, style: .continuous), radius: 14, y: 4, opacity: 0.07)
        .padding(.horizontal, AmgiSpacing.md)
        .padding(.bottom, AmgiSpacing.md)
        .photosPicker(isPresented: $showsPhotoPicker, selection: $photoItems, maxSelectionCount: max(1, AssistantAttachment.limit - engine.attachments.count), matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task { await importPhotos(items) }
        }
        .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: importableTypes, allowsMultipleSelection: true) { result in
            importFiles(result)
        }
        .onChange(of: engine.model) { _, model in
            // Files this model can't take are left out; say so rather than
            // drop them silently.
            if engine.attachments.contains(where: { !engine.accepts($0.kind) }) {
                attachError = model.provider.isCloud
                    ? L10n.text("This model doesn't take some of these files. They'll be left out.")
                    : L10n.text("Photos and files need a cloud model. They'll be left out on this model.")
            } else {
                attachError = nil
            }
        }
    }

    private var importableTypes: [UTType] {
        (engine.accepts(.pdf) ? [.pdf] : []) + (engine.accepts(.image) ? [.image] : [])
    }

    private var attachmentsFooter: String? {
        switch (engine.accepts(.image), engine.accepts(.pdf)) {
        case (true, true): nil
        case (true, false): L10n.text("This model doesn't take PDFs")
        case (false, true): L10n.text("This model doesn't take photos")
        case (false, false): engine.model.provider.isCloud
            ? L10n.text("This model takes text only")
            : L10n.text("Photos and PDFs need a cloud model")
        }
    }

    private var placeholder: String {
        if let first = engine.contexts.first {
            switch first.type {
            case .review, .note: return L10n.text("Ask about this card")
            case .deck: return L10n.text("Ask about this deck")
            case .passage: return L10n.text("Ask about this passage")
            case .book, .chapter, .page: return L10n.text("Ask about this reading")
            default: return L10n.text("Ask anything")
            }
        }
        return engine.turns.isEmpty ? L10n.text("Ask anything") : L10n.text("Ask a follow-up")
    }

    // MARK: Chips

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AmgiSpacing.sm) {
                ForEach(engine.contexts) { context in
                    AssistantContextChip(context: context) {
                        withAnimation(AmgiMotion.quick) { engine.remove(context) }
                    }
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                }
                ForEach(engine.attachments) { attachment in
                    AssistantAttachmentChip(name: attachment.name, kind: attachment.kind, thumbnail: attachment.thumbnail, dimmed: !engine.accepts(attachment.kind)) {
                        withAnimation(AmgiMotion.quick) { engine.detach(attachment) }
                    }
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                }
            }
            .padding(.vertical, 1)
        }
        .scrollClipDisabled()
    }

    // MARK: Menus

    private var plusMenu: some View {
        Menu {
            Button("Add Context…", systemImage: "plus.viewfinder", action: showContextPicker)
            Section {
                Button("Photos", systemImage: "photo.on.rectangle") { showsPhotoPicker = true }
                    .disabled(!engine.accepts(.image) || engine.attachments.count >= AssistantAttachment.limit)
                Button(engine.accepts(.pdf) ? "Files" : "Image Files", systemImage: "doc") { showsFileImporter = true }
                    .disabled(!engine.acceptsAttachments || engine.attachments.count >= AssistantAttachment.limit)
            } footer: {
                if let note = attachmentsFooter { Text(note) }
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                .frame(width: 34, height: 34)
                .background(palette.background, in: Circle())
                .contentShape(Circle())
        }
        .menuIndicator(.hidden)
        #if os(macOS)
        .menuStyle(.button)
        #endif
        .buttonStyle(.plain)
        .accessibilityLabel("Add context or files")
        .accessibilityIdentifier("assistant.add")
    }

    private var sendButton: some View {
        Button {
            if engine.isBusy {
                engine.stop()
            } else {
                send()
                #if os(iOS)
                // Tapping Send puts the keyboard away so the reply has the
                // room. Return keeps focus, for typing on a hardware keyboard.
                focused.wrappedValue = false
                #endif
            }
        } label: {
            Image(systemName: engine.isBusy ? "stop.fill" : "arrow.up")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(canSend || engine.isBusy ? palette.background : palette.textTertiary)
                .frame(width: 34, height: 34)
                .background(canSend || engine.isBusy ? palette.textPrimary : palette.separator, in: Circle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .disabled(!canSend && !engine.isBusy)
        .keyboardShortcut(.return, modifiers: .command)
        .accessibilityLabel(engine.isBusy ? "Stop" : "Send")
    }

    // MARK: Import

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        attachError = nil
        for (index, item) in items.enumerated() {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { continue }
                let attachment = try AssistantAttachment.image(data, name: L10n.text("Photo \(engine.attachments.count + 1)"))
                try withAnimation(AmgiMotion.quick) { try engine.attach(attachment) }
            } catch {
                attachError = AssistantProviderStore.describe(error)
                if index > 0 { break }
            }
        }
    }

    private func importFiles(_ result: Result<[URL], any Error>) {
        attachError = nil
        do {
            for url in try result.get() {
                let attachment = try AssistantAttachment.file(at: url)
                try withAnimation(AmgiMotion.quick) { try engine.attach(attachment) }
            }
        } catch {
            attachError = AssistantProviderStore.describe(error)
        }
    }
}

// MARK: - Chips

/// One attached context: a minimal icon tile, title, optional deck/path subtitle, and ×.
struct AssistantContextChip: View {
    let context: AssistantContext
    var remove: (() -> Void)?
    @Environment(\.palette) private var palette

    private var cleanSubtitle: String {
        context.caption.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: context.systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(palette.accent)
                .frame(width: 24, height: 24)
                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(palette.separator.opacity(0.5), lineWidth: 0.5)
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(context.title)
                    .amgiFont(.captionBold)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                if !cleanSubtitle.isEmpty {
                    Text(cleanSubtitle)
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textTertiary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: 190, alignment: .leading)
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(palette.textTertiary)
                        .frame(width: 20, height: 20)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(context.title)")
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, remove == nil ? AmgiSpacing.sm : 6)
        .padding(.vertical, 6)
        .background(palette.background.opacity(0.92), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(palette.separator.opacity(0.55), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
    }
}

struct AssistantAttachmentChip: View {
    let name: String
    let kind: AssistantAttachment.Kind
    let thumbnail: Data?
    var dimmed = false
    var remove: (() -> Void)?
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: AmgiSpacing.sm) {
            preview
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: AmgiRadius.small, style: .continuous))
            Text(name)
                .amgiFont(.captionBold)
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
                .frame(maxWidth: 140, alignment: .leading)
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(palette.textTertiary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(name)")
            }
        }
        .padding(.leading, AmgiSpacing.xs)
        .padding(.trailing, remove == nil ? AmgiSpacing.md : AmgiSpacing.xs)
        .padding(.vertical, AmgiSpacing.xs)
        .background(palette.background, in: RoundedRectangle(cornerRadius: AmgiRadius.inset, style: .continuous))
        .opacity(dimmed ? 0.5 : 1)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var preview: some View {
        if let thumbnail, let image = AssistantImage.make(thumbnail) {
            image.resizable().scaledToFill()
        } else {
            Image(systemName: kind == .pdf ? "doc.richtext" : "photo")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.accent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.accent.opacity(0.12))
        }
    }
}

enum AssistantImage {
    static func make(_ data: Data) -> Image? {
        #if os(macOS)
        NSImage(data: data).map { Image(nsImage: $0) }
        #else
        UIImage(data: data).map { Image(uiImage: $0) }
        #endif
    }
}

// MARK: - Model menu

/// The model a message goes to, grouped by provider, with a way to connect
/// one. A capsule in the composer's bottom bar.
struct AssistantModelMenu: View {
    let engine: AssistantEngine
    let showConnections: () -> Void
    @Environment(\.palette) private var palette

    private var store: AssistantProviderStore { engine.providers }

    var body: some View {
        Menu {
            Section("On This Device") {
                choice(.onDevice, detail: FoundationModelService.availability == .ready ? nil : FoundationModelService.availability.detail)
            }
            ForEach(store.connectedCloudProviders) { provider in
                Section(provider.title) {
                    let models = store.models[provider] ?? []
                    if models.isEmpty {
                        Button(store.loading.contains(provider) ? "Loading models…" : "Load Models", systemImage: "arrow.clockwise") {
                            Task { await store.refreshModels(provider) }
                        }
                    }
                    ForEach(models.prefix(14)) { model in choice(model, detail: nil) }
                }
            }
            if engine.model.provider == .chatGPT {
                Section("Using ChatGPT plan") {
                    Link(destination: ChatGPTBrand.manageUsageURL) { Label("Manage Usage", systemImage: "gauge.with.dots.needle.33percent") }
                }
            }
            Section {
                Button(store.hasCloudProvider ? "Manage Connections…" : "Connect an AI Provider…", systemImage: "link", action: showConnections)
            }
        } label: {
            HStack(spacing: AmgiSpacing.xs) {
                ProviderGlyph(provider: engine.model.provider, size: 13)
                Text(engine.model.name)
                    .amgiFont(.captionBold)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(palette.textTertiary)
            }
            .foregroundStyle(palette.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(palette.background, in: Capsule())
            .contentShape(Capsule())
        }
        .menuIndicator(.hidden)
        #if os(macOS)
        .menuStyle(.button)
        #endif
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Model: \(engine.model.name)")
        .accessibilityIdentifier("assistant.model")
    }

    @ViewBuilder private func choice(_ model: AssistantModel, detail: String?) -> some View {
        Button {
            store.select(model)
        } label: {
            if engine.model == model {
                Label(model.name, systemImage: "checkmark")
            } else if let detail {
                Text("\(model.name) — \(detail)")
            } else {
                Text(model.name)
            }
        }
        .disabled(engine.isBusy)
    }
}
