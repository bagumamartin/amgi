public import SwiftUI
import AmgiTheme

/// Animated chipmunk-squirrel planting an acorn that blooms into a fresh
/// twin-leaf sprout, inspired by Duolingo's session-end celebrations.
///
/// Plays the full planting sequence on appear, notifies `onPlantingComplete`
/// right as the sprout pops so session stats can cascade in below, and then
/// settles into a lively breathing/blinking idle. Tapping the scene after it
/// settles makes her hop joyfully with a burst of sparkles.
public struct SquirrelPlantingScene: View {
    private let replayID: Int
    private let stillTime: Double?
    private let onPlantingComplete: (() -> Void)?

    @State private var startDate: Date = .now
    @State private var cheerDate: Date?
    @State private var heavyBeatCount: Int = 0
    @State private var lightBeatCount: Int = 0
    @State private var sproutBeatCount: Int = 0
    @State private var cheerBeatCount: Int = 0

    @Environment(\.palette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// - Parameters:
    ///   - replayID: Increment to restart the full planting sequence from t = 0.
    ///   - stillTime: Optional fixed timestamp (in seconds) for static previews or snapshots.
    ///   - onPlantingComplete: Called once per playback right as the sprout blooms
    ///     (or immediately when Reduce Motion is enabled).
    public init(
        replayID: Int = 0,
        stillTime: Double? = nil,
        onPlantingComplete: (() -> Void)? = nil
    ) {
        self.replayID = replayID
        self.stillTime = stillTime
        self.onPlantingComplete = onPlantingComplete
    }

    public var body: some View {
        let isPaused = reduceMotion || stillTime != nil
        TimelineView(.animation(paused: isPaused)) { context in
            let pose = currentPose(at: context.date)
            SquirrelPlantingCanvas(
                pose: pose,
                palette: palette,
                colorScheme: colorScheme
            )
        }
        .aspectRatio(
            SquirrelPlantingTimeline.logicalSize.width / SquirrelPlantingTimeline.logicalSize.height,
            contentMode: .fit
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard !reduceMotion, stillTime == nil else { return }
            let elapsed = Date.now.timeIntervalSince(startDate)
            if elapsed >= SquirrelPlantingTimeline.sproutEnd {
                cheerDate = .now
                cheerBeatCount += 1
            }
        }
        .task(id: replayID) {
            await runPlaybackBeats()
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: heavyBeatCount)
        .sensoryFeedback(.impact(weight: .light), trigger: lightBeatCount)
        .sensoryFeedback(.success, trigger: sproutBeatCount)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.75), trigger: cheerBeatCount)
        .accessibilityHidden(true)
    }

    private func currentPose(at date: Date) -> SquirrelPlantingPose {
        if let stillTime {
            return SquirrelPlantingTimeline.pose(at: stillTime, cheerAge: nil)
        }
        if reduceMotion {
            return SquirrelPlantingTimeline.settled
        }
        let elapsed = max(0, date.timeIntervalSince(startDate))
        let cheerAge = cheerDate.map { date.timeIntervalSince($0) }
        return SquirrelPlantingTimeline.pose(at: elapsed, cheerAge: cheerAge)
    }

    /// Drives tactile beats and the stats-reveal cue cleanly outside the
    /// `TimelineView` render pass. Cancelled automatically on dismiss or replay.
    private func runPlaybackBeats() async {
        startDate = .now
        cheerDate = nil

        if reduceMotion || stillTime != nil {
            onPlantingComplete?()
            return
        }

        let milestones: [(time: Double, action: () -> Void)] = [
            (SquirrelPlantingTimeline.plantImpactBeat, { heavyBeatCount += 1 }),
            (SquirrelPlantingTimeline.firstPatBeat, { lightBeatCount += 1 }),
            (SquirrelPlantingTimeline.secondPatBeat, { lightBeatCount += 1 }),
            (SquirrelPlantingTimeline.sproutPopBeat, { sproutBeatCount += 1 }),
            (SquirrelPlantingTimeline.revealTriggerTime, { onPlantingComplete?() }),
        ]

        var cursor: Double = 0
        for milestone in milestones {
            let delta = max(0, milestone.time - cursor)
            if delta > 0 {
                do {
                    try await Task.sleep(for: .seconds(delta))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled else { return }
            milestone.action()
            cursor = milestone.time
        }
    }
}

// MARK: - Previews

#if DEBUG
#Preview("Live planting") {
    @Previewable @State var replay = 0
    VStack(spacing: 16) {
        SquirrelPlantingScene(replayID: replay)
            .frame(height: 230)
        Button("Replay") { replay += 1 }
            .buttonStyle(AmgiSecondaryButtonStyle())
    }
    .padding()
    .environment(\.palette, .vividLight)
}

#Preview("Keyframes strip") {
    HStack(spacing: 8) {
        ForEach([0.22, 0.72, 1.05, 1.48, 2.02, 2.85], id: \.self) { t in
            VStack(spacing: 4) {
                SquirrelPlantingScene(stillTime: t)
                    .frame(width: 110, height: 90)
                Text(String(format: "%.2fs", t))
                    .amgiFont(.micro)
            }
        }
    }
    .padding()
    .environment(\.palette, .vividLight)
}

#Preview("Dark mode settled") {
    SquirrelPlantingScene(stillTime: 2.85)
        .frame(height: 230)
        .padding()
        .background(Palette.vividDark.background)
        .environment(\.palette, .vividDark)
        .environment(\.colorScheme, .dark)
}
#endif
