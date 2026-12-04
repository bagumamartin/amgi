import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import AmgiTheme
@testable import AmgiUI

#if canImport(AppKit)
import AppKit
#endif

@Suite("SquirrelPlantingTimeline")
struct SquirrelPlantingTimelineTests {
    @Test func phasesAdvanceInStoryOrder() {
        #expect(SquirrelPlantingTimeline.phase(at: 0.0) == .approach)
        #expect(SquirrelPlantingTimeline.phase(at: 0.65) == .windup)
        #expect(SquirrelPlantingTimeline.phase(at: 1.05) == .plant)
        #expect(SquirrelPlantingTimeline.phase(at: 1.50) == .pat)
        #expect(SquirrelPlantingTimeline.phase(at: 2.00) == .sprout)
        #expect(SquirrelPlantingTimeline.phase(at: 3.00) == .celebrate)
    }

    @Test func acornLiftsDuringWindupThenPlungesIntoSoil() {
        let landed = SquirrelPlantingTimeline.pose(at: SquirrelPlantingTimeline.approachEnd)
        let windupPeak = SquirrelPlantingTimeline.pose(at: 0.80)
        let planted = SquirrelPlantingTimeline.pose(at: 1.20)
        let patted = SquirrelPlantingTimeline.pose(at: 1.55)

        // Lifts upward (smaller y) during windup, then plunges downward into soil.
        #expect(windupPeak.acornCenter.y < landed.acornCenter.y - 20)
        #expect(planted.acornCenter.y > SquirrelPlantingTimeline.plantingSpot.y - 4)
        #expect(planted.acornClippedToSoil)
        #expect(patted.acornOpacity == 0)
    }

    @Test func soilCrumbsEmitOnImpactAndPats() {
        let beforeImpact = SquirrelPlantingTimeline.pose(at: 0.60)
        let onImpact = SquirrelPlantingTimeline.pose(at: 1.04)
        let onFirstPat = SquirrelPlantingTimeline.pose(at: 1.40)

        #expect(beforeImpact.soilCrumbs.isEmpty)
        #expect(!onImpact.soilCrumbs.isEmpty)
        #expect(!onFirstPat.soilCrumbs.isEmpty)
    }

    @Test func sproutEmergesWithSparklesAndTriggersStatsReveal() {
        let beforeSprout = SquirrelPlantingTimeline.pose(at: 1.50)
        let duringSprout = SquirrelPlantingTimeline.pose(at: 2.02)
        let settled = SquirrelPlantingTimeline.settled

        #expect(beforeSprout.sproutGrowth == 0)
        #expect(!beforeSprout.statsRevealReady)

        #expect(duringSprout.sproutGrowth > 0.7)
        #expect(!duringSprout.sparkles.isEmpty)
        #expect(duringSprout.statsRevealReady)

        #expect(settled.phase == .celebrate)
        #expect(settled.sproutGrowth >= 0.99)
        #expect(settled.statsRevealReady)
    }

    @Test func tapCheerTriggersHopAndExtraSparkles() {
        let calm = SquirrelPlantingTimeline.pose(at: 4.0, cheerAge: nil)
        let cheering = SquirrelPlantingTimeline.pose(at: 4.0, cheerAge: 0.28)

        #expect(cheering.bodyOrigin.y < calm.bodyOrigin.y - 8)
        #expect(cheering.expression == .joyful)
        #expect(cheering.sparkles.count > calm.sparkles.count)
    }

    @Test func everySampledFrameProducesFiniteGeometry() {
        for step in 0...80 {
            let t = Double(step) * 0.08
            let pose = SquirrelPlantingTimeline.pose(at: t, cheerAge: step > 50 ? 0.2 : nil)
            #expect(pose.bodyOrigin.x.isFinite && pose.bodyOrigin.y.isFinite)
            #expect(pose.acornCenter.x.isFinite && pose.acornCenter.y.isFinite)
            #expect(pose.backPaw.x.isFinite && pose.backPaw.y.isFinite)
            #expect(pose.frontPaw.x.isFinite && pose.frontPaw.y.isFinite)
            #expect(pose.sproutGrowth.isFinite)
            #expect(pose.bodyScaleX > 0.5 && pose.bodyScaleY > 0.5)
        }
    }

    @Test func ratingBreakdownSumsNonNegativeCounts() {
        let breakdown = SessionRatingBreakdown(again: -2, hard: 3, good: 12, easy: 4)
        #expect(breakdown.again == 0)
        #expect(breakdown.total == 19)
    }

    #if canImport(AppKit)
    @MainActor
    @Test func renderVisualInspectionSnapshotsWhenRequested() throws {
        guard let outputDir = ProcessInfo.processInfo.environment["AMGI_SQUIRREL_SNAPSHOT_DIR"],
              !outputDir.isEmpty else {
            return
        }
        let dirURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        func save<V: View>(_ view: V, name: String, width: CGFloat, height: CGFloat) throws {
            let renderer = ImageRenderer(content: view.frame(width: width, height: height))
            renderer.scale = 2
            let cgImage = try #require(renderer.cgImage)
            let rep = NSBitmapImageRep(cgImage: cgImage)
            let data = try #require(rep.representation(using: .png, properties: [:]))
            try data.write(to: dirURL.appendingPathComponent(name))
        }

        // 1. Keyframes strip (all 6 story beats side by side)
        let strip = HStack(spacing: 12) {
            ForEach(
                [
                    ("Approach", 0.22),
                    ("Wind-up", 0.78),
                    ("Plant!", 1.04),
                    ("Pat-pat", 1.46),
                    ("Sprout!", 2.02),
                    ("Celebrate", 3.60),
                ],
                id: \.0
            ) { label, time in
                VStack(spacing: 6) {
                    SquirrelPlantingCanvas(
                        pose: SquirrelPlantingTimeline.pose(at: time),
                        palette: .vividLight,
                        colorScheme: .light
                    )
                    .frame(width: 240, height: 194)
                    .background(Palette.vividLight.surface, in: RoundedRectangle(cornerRadius: 14))
                    Text(label)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.vividLight.textPrimary)
                }
            }
        }
        .padding(18)
        .background(Palette.vividLight.background)
        try save(strip, name: "keyframes-light.png", width: 1540, height: 260)

        // 2. Full screen settled preview (Vivid Light & Vivid Dark)
        let lightScreen = SessionDoneContent(
            title: "Korean Vocab",
            subtitle: "Nothing left in this deck.",
            reviewed: 24,
            accuracyPercent: 92,
            timeLabel: "3m 12s",
            graduatedToday: 18,
            bestStreak: 11,
            averageSecondsPerCard: 8.0,
            ratingBreakdown: SessionRatingBreakdown(again: 2, hard: 3, good: 14, easy: 5),
            stillTime: 3.1,
            embedsInScrollView: false,
            onDone: {}
        )
        .environment(\.palette, .vividLight)
        .environment(\.colorScheme, .light)
        try save(lightScreen, name: "screen-light.png", width: 410, height: 700)

        let darkScreen = SessionDoneContent(
            title: "Done for today",
            subtitle: "Nothing left across your decks.",
            reviewed: 42,
            accuracyPercent: 88,
            timeLabel: "5m 40s",
            graduatedToday: 31,
            bestStreak: 16,
            averageSecondsPerCard: 8.1,
            ratingBreakdown: SessionRatingBreakdown(again: 5, hard: 6, good: 23, easy: 8),
            stillTime: 3.1,
            embedsInScrollView: false,
            onDone: {}
        )
        .environment(\.palette, .vividDark)
        .environment(\.colorScheme, .dark)
        try save(darkScreen, name: "screen-dark.png", width: 410, height: 700)
    }
    #endif
}
