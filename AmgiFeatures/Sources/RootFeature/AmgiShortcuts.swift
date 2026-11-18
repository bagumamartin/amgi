public import AppIntents
import Foundation

/// Makes the intents declared in RootFeature discoverable from the app; their
/// Siri phrases are in the app target (`IjukaShortcuts`).
public struct IjukaRootIntentsPackage: AppIntentsPackage {}
