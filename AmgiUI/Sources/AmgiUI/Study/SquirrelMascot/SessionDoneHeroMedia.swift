public import Foundation
public import SwiftUI
import AmgiTheme

#if os(iOS) || os(macOS)
import AVFoundation
#endif
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Media source rendered in the hero slot at the top of ``SessionDoneContent``.
///
/// Designed so the review end screen can swap cleanly from the vector
/// placeholder to a pre-rendered transparent HEVC-with-Alpha clip (from
/// Blender or an image-to-video pipeline), a static illustration, or any
/// future runtime renderer without changing the surrounding stats layout.
public enum SessionDoneHeroMedia {
    /// Hardware-decoded transparent video (e.g. HEVC-with-Alpha `.mov`).
    /// Plays `plantURL` once, notifies the stats reveal at `revealDelay` (or
    /// when playback ends if earlier), and optionally loops `idleURL` once done.
    /// Under Reduce Motion, renders `fallbackImage` if provided.
    case video(
        plantURL: URL,
        idleURL: URL? = nil,
        fallbackImage: Image? = nil,
        revealDelay: Double = 2.0
    )
    /// Static hero artwork (always reveals stats immediately).
    case still(Image)
    /// Programmatic hero renderer injected by an iOS/macOS feature module
    /// (such as `RiveRuntime` in `ReviewFeature`). Keeping the runtime out of
    /// `AmgiUI` preserves watchOS compatibility for `AmgiWatchApp`.
    ///
    /// Receives `(replayID, onComplete)` so the hero restarts on Replay taps
    /// and notifies `SessionDoneContent` when its bury event lands.
    case custom(@MainActor (_ replayID: Int, _ onComplete: @escaping @MainActor () -> Void) -> AnyView)
    /// Built-in SwiftUI vector placeholder used until a realistic asset is bundled.
    case vectorPlaceholder
}

/// Hosts ``SessionDoneHeroMedia`` inside ``SessionDoneContent`` and fires
/// `onPlantingComplete` at the right moment for the stats cascade.
struct SessionDoneHeroSlot: View {
    let media: SessionDoneHeroMedia
    let replayID: Int
    let stillTime: Double?
    let onPlantingComplete: @MainActor () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch media {
        case .vectorPlaceholder:
            SquirrelPlantingScene(
                replayID: replayID,
                stillTime: stillTime,
                onPlantingComplete: onPlantingComplete
            )
            .frame(maxWidth: 300)
            .frame(height: 212)

        case .still(let image):
            image
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 300, maxHeight: 220)
                .task(id: replayID) {
                    onPlantingComplete()
                }
                .accessibilityHidden(true)

        case .custom(let builder):
            builder(replayID, onPlantingComplete)
                .frame(maxWidth: 300)
                .frame(height: 220)

        case .video(let plantURL, let idleURL, let fallbackImage, let revealDelay):
            #if os(iOS) || os(macOS)
            if reduceMotion || stillTime != nil {
                videoFallbackView(fallbackImage)
                    .task(id: replayID) {
                        onPlantingComplete()
                    }
            } else {
                TransparentAlphaVideoView(
                    plantURL: plantURL,
                    idleURL: idleURL,
                    replayID: replayID,
                    revealDelay: revealDelay,
                    onPlantingComplete: onPlantingComplete
                )
                .frame(maxWidth: 300)
                .frame(height: 220)
                .accessibilityHidden(true)
            }
            #else
            videoFallbackView(fallbackImage)
                .task(id: replayID) {
                    onPlantingComplete()
                }
            #endif
        }
    }

    @ViewBuilder
    private func videoFallbackView(_ fallbackImage: Image?) -> some View {
        if let fallbackImage {
            fallbackImage
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 300, maxHeight: 220)
                .accessibilityHidden(true)
        } else {
            SquirrelPlantingScene(
                replayID: replayID,
                stillTime: SquirrelPlantingTimeline.sproutEnd + 0.5,
                onPlantingComplete: nil
            )
            .frame(maxWidth: 300)
            .frame(height: 212)
        }
    }
}

#if os(iOS) || os(macOS)
/// Muted, non-opaque `AVPlayerLayer` host for HEVC-with-Alpha (`.mov`) clips.
/// Plays `plantURL` once and seamlessly transitions to looping `idleURL` if provided.
private struct TransparentAlphaVideoView: View {
    let plantURL: URL
    let idleURL: URL?
    let replayID: Int
    let revealDelay: Double
    let onPlantingComplete: () -> Void

    @State private var controller = AlphaVideoController()

    var body: some View {
        AlphaPlayerLayerRepresentable(player: controller.player)
            .task(id: replayID) {
                controller.play(plantURL: plantURL, idleURL: idleURL)
                if revealDelay > 0 {
                    try? await Task.sleep(for: .seconds(revealDelay))
                }
                guard !Task.isCancelled else { return }
                onPlantingComplete()
            }
            .onDisappear {
                controller.stop()
            }
    }
}

@MainActor
private final class AlphaVideoController {
    let player: AVQueuePlayer = {
        let p = AVQueuePlayer()
        p.isMuted = true
        p.preventsDisplaySleepDuringVideoPlayback = false
        return p
    }()

    private var looper: AVPlayerLooper?
    private var endObserver: (any NSObjectProtocol)?

    func play(plantURL: URL, idleURL: URL?) {
        stop()

        let plantItem = AVPlayerItem(url: plantURL)
        player.replaceCurrentItem(with: plantItem)
        player.actionAtItemEnd = .pause

        if let idleURL {
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: plantItem,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.startIdleLoop(url: idleURL)
                }
            }
        }
        player.play()
    }

    private func startIdleLoop(url: URL) {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        let template = AVPlayerItem(url: url)
        player.removeAllItems()
        looper = AVPlayerLooper(player: player, templateItem: template)
        player.play()
    }

    func stop() {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        looper?.disableLooping()
        looper = nil
        player.pause()
        player.removeAllItems()
    }
}

#if os(iOS)
private struct AlphaPlayerLayerRepresentable: UIViewRepresentable {
    let player: AVQueuePlayer

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.backgroundColor = UIColor.clear.cgColor
        view.playerLayer.isOpaque = false
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }

    final class PlayerContainerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}
#elseif os(macOS)
private struct AlphaPlayerLayerRepresentable: NSViewRepresentable {
    let player: AVQueuePlayer

    func makeNSView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.wantsLayer = true
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.backgroundColor = NSColor.clear.cgColor
        view.playerLayer.isOpaque = false
        return view
    }

    func updateNSView(_ nsView: PlayerContainerView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
    }

    final class PlayerContainerView: NSView {
        let playerLayer = AVPlayerLayer()

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer = playerLayer
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layout() {
            super.layout()
            playerLayer.frame = bounds
        }
    }
}
#endif
#endif
