#if canImport(RiveRuntime)
import Foundation
import RiveRuntime

/// Programmatic controller over `squirrel_bury.riv`, exposing Duolingo-style
/// typed triggers, mood/session inputs, gaze steering, and Rive Event callbacks
/// back to SwiftUI.
@MainActor
final class SquirrelRiveViewModel: RiveViewModel {
    private var onEvent: (@MainActor (SquirrelMascotContract.Event) -> Void)?
    /// Strong reference to the auto-bound Rive Data Binding ViewModel instance
    /// (`SquirrelMascotVM`) required by `RiveModel.enableAutoBind(_:)`.
    private var boundViewModel: RiveDataBindingViewModel.Instance?

    init(
        asset: (name: String, bundle: Bundle),
        onEvent: @escaping @MainActor (SquirrelMascotContract.Event) -> Void
    ) {
        self.onEvent = onEvent
        super.init(
            fileName: asset.name,
            extension: SquirrelMascotContract.fileExtension,
            in: asset.bundle,
            stateMachineName: SquirrelMascotContract.stateMachineName,
            fit: .contain,
            alignment: .center,
            autoPlay: true,
            artboardName: SquirrelMascotContract.artboardName,
            loadCdn: false
        )
        riveModel?.enableAutoBind { [weak self] instance in
            self?.boundViewModel = instance
        }
    }

    /// Pushes session metrics, dynamic mood, appearance, and accessibility flags
    /// into `SquirrelMascotVM` (Rive Data Binding) before kicking off the bury animation.
    func apply(outcome: SquirrelSessionOutcome, isDarkMode: Bool, reduceMotion: Bool) {
        writeNumber(SquirrelMascotContract.Input.accuracy, value: outcome.accuracyNumber)
        writeNumber(SquirrelMascotContract.Input.cardsReviewed, value: Double(outcome.reviewed))
        writeNumber(SquirrelMascotContract.Input.mood, value: Double(outcome.mood.rawValue))
        writeBool(SquirrelMascotContract.Input.isDarkMode, value: isDarkMode)
        writeBool(SquirrelMascotContract.Input.reduceMotion, value: reduceMotion)
    }

    func setMood(_ mood: SquirrelMood) {
        writeNumber(SquirrelMascotContract.Input.mood, value: Double(mood.rawValue))
    }

    func setGaze(x: Double, y: Double) {
        writeNumber(SquirrelMascotContract.Input.gazeX, value: min(1, max(-1, x)))
        writeNumber(SquirrelMascotContract.Input.gazeY, value: min(1, max(-1, y)))
    }

    func triggerBury() {
        fireTrigger(SquirrelMascotContract.Input.bury)
    }

    func triggerCheer() {
        fireTrigger(SquirrelMascotContract.Input.cheer)
    }

    func detach() {
        onEvent = nil
    }

    private func writeNumber(_ name: String, value: Double) {
        if let property = boundViewModel?.numberProperty(fromPath: name) {
            property.value = Float(value)
        } else {
            setInput(name, value: value)
        }
    }

    private func writeBool(_ name: String, value: Bool) {
        if let property = boundViewModel?.booleanProperty(fromPath: name) {
            property.value = value
        } else {
            setInput(name, value: value)
        }
    }

    private func fireTrigger(_ name: String) {
        if let property = boundViewModel?.triggerProperty(fromPath: name) {
            property.trigger()
        } else {
            triggerInput(name)
        }
    }

    @objc func onRiveEventReceived(onRiveEvent riveEvent: RiveEvent) {
        let name = riveEvent.name()
        guard let event = SquirrelMascotContract.Event(rawValue: name) else { return }
        Task { @MainActor [weak self] in
            self?.onEvent?(event)
        }
    }
}
#endif
