import SwiftUI
import AmgiUI
#if canImport(RiveRuntime)
import RiveRuntime
#endif

/// Review end-screen mascot host driven programmatically through `RiveRuntime`
/// when `squirrel_bury.riv` is bundled, with a graceful fallback to the
/// built-in placeholder until the `.riv` is exported from Rive.
struct SquirrelRiveHeroView: View {
    let outcome: SquirrelSessionOutcome
    let replayID: Int
    let onBuryComplete: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        #if canImport(RiveRuntime)
        if let asset = SquirrelMascotContract.locateBundledAsset() {
            LiveSquirrelRiveCanvas(
                asset: asset,
                outcome: outcome,
                replayID: replayID,
                isDarkMode: colorScheme == .dark,
                reduceMotion: reduceMotion,
                onBuryComplete: onBuryComplete
            )
        } else {
            SquirrelPlantingScene(
                replayID: replayID,
                onPlantingComplete: onBuryComplete
            )
        }
        #else
        SquirrelPlantingScene(
            replayID: replayID,
            onPlantingComplete: onBuryComplete
        )
        #endif
    }
}

#if canImport(RiveRuntime)
private struct LiveSquirrelRiveCanvas: View {
    let asset: (name: String, bundle: Bundle)
    let outcome: SquirrelSessionOutcome
    let replayID: Int
    let isDarkMode: Bool
    let reduceMotion: Bool
    let onBuryComplete: () -> Void

    @State private var viewModel: SquirrelRiveViewModel?
    /// The `.riv` would not load as the contract describes: draw the
    /// built-in scene instead of an empty hero.
    @State private var loadFailed = false
    @State private var didFireImpactForCurrentReplay = false
    @State private var didCompleteForCurrentReplay = false
    @State private var impactPulse = 0
    @State private var burySuccessPulse = 0
    @State private var cheerPulse = 0

    var body: some View {
        Group {
            if let viewModel {
                viewModel.view()
            } else if loadFailed {
                SquirrelPlantingScene(
                    replayID: replayID,
                    onPlantingComplete: onBuryComplete
                )
            } else {
                Color.clear
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard !reduceMotion else { return }
            viewModel?.triggerCheer()
            cheerPulse += 1
        }
        .task(id: replayID) {
            await startPlayback()
        }
        .onChange(of: isDarkMode) { _, dark in
            viewModel?.apply(outcome: outcome, isDarkMode: dark, reduceMotion: reduceMotion)
        }
        .onChange(of: reduceMotion) { _, reduced in
            viewModel?.apply(outcome: outcome, isDarkMode: isDarkMode, reduceMotion: reduced)
        }
        .onDisappear {
            viewModel?.detach()
        }
        .sensoryFeedback(.impact(weight: .heavy), trigger: impactPulse)
        .sensoryFeedback(.success, trigger: burySuccessPulse)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.75), trigger: cheerPulse)
        .accessibilityHidden(true)
    }

    private func startPlayback() async {
        didFireImpactForCurrentReplay = false
        didCompleteForCurrentReplay = false
        guard let model = ensureViewModel() else {
            // The fallback scene reports its own completion.
            loadFailed = true
            return
        }
        model.apply(outcome: outcome, isDarkMode: isDarkMode, reduceMotion: reduceMotion)

        if reduceMotion {
            finishBuryOnce(playSuccessHaptic: false)
            return
        }

        // Initial load enters `Bury_OneSwing` automatically from `Entry`;
        // subsequent replays re-enter via the `bury` Data Binding trigger.
        if replayID > 0 {
            model.triggerBury()
        }

        let impactDelay = SquirrelMascotContract.impactBeatDelaySeconds
        let revealDelay = max(impactDelay, SquirrelMascotContract.fallbackRevealDelaySeconds)

        do {
            try await Task.sleep(for: .seconds(impactDelay))
            guard !Task.isCancelled else { return }
            fireImpactOnce()

            try await Task.sleep(for: .seconds(revealDelay - impactDelay))
            guard !Task.isCancelled else { return }
            finishBuryOnce(playSuccessHaptic: true)
        } catch {
            return
        }
    }

    private func ensureViewModel() -> SquirrelRiveViewModel? {
        if let viewModel {
            return viewModel
        }
        guard let created = SquirrelRiveViewModel.make(asset: asset, onEvent: { event in
            handleRiveEvent(event)
        }) else { return nil }
        viewModel = created
        return created
    }

    private func handleRiveEvent(_ event: SquirrelMascotContract.Event) {
        switch event {
        case .acornImpact:
            fireImpactOnce()
        case .acornBuried:
            finishBuryOnce(playSuccessHaptic: true)
        case .expressionChanged:
            break
        }
    }

    private func fireImpactOnce() {
        guard !didFireImpactForCurrentReplay else { return }
        didFireImpactForCurrentReplay = true
        impactPulse += 1
    }

    private func finishBuryOnce(playSuccessHaptic: Bool) {
        guard !didCompleteForCurrentReplay else { return }
        didCompleteForCurrentReplay = true
        if playSuccessHaptic {
            burySuccessPulse += 1
        }
        onBuryComplete()
    }
}
#endif
