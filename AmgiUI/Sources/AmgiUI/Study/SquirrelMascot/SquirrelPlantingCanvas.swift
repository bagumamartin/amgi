import AmgiTheme
import SwiftUI

/// Pure `Canvas` vector illustrator for one frame of the chipmunk-squirrel
/// nut-planting animation. All geometry is authored in a `260 x 210` logical
/// space and scaled uniformly to fit the offered bounds.
struct SquirrelPlantingCanvas: View {
    let pose: SquirrelPlantingPose
    let palette: Palette
    let colorScheme: ColorScheme

    var body: some View {
        Canvas { context, size in
            let logical = SquirrelPlantingTimeline.logicalSize
            let scale = min(size.width / logical.width, size.height / logical.height)
            let offsetX = (size.width - logical.width * scale) * 0.5
            let offsetY = (size.height - logical.height * scale) * 0.5

            context.translateBy(x: offsetX, y: offsetY)
            context.scaleBy(x: scale, y: scale)

            let colors = MascotColors(palette: palette, colorScheme: colorScheme)
            drawAmbientHalo(in: &context, colors: colors)
            drawHillockBack(in: &context, colors: colors)
            drawContactShadow(in: &context, colors: colors)
            drawSquirrelBackLayers(in: &context, colors: colors)
            drawAcorn(in: &context, colors: colors)
            drawSoilForegroundLip(in: &context, colors: colors)
            drawSprout(in: &context, colors: colors)
            drawSquirrelFrontArm(in: &context, colors: colors)
            drawSoilCrumbs(in: &context, colors: colors)
            drawSparkles(in: &context, colors: colors)
        }
    }

    // MARK: - Ambient backdrop & woodland mound

    private func drawAmbientHalo(in context: inout GraphicsContext, colors: MascotColors) {
        let center = CGPoint(x: 136, y: 122)
        let haloRadius: CGFloat = 104
        let glow = pose.haloGlow
        let baseOpacity = colorScheme == .dark ? 0.24 : 0.20

        let haloRect = CGRect(
            x: center.x - haloRadius,
            y: center.y - haloRadius,
            width: haloRadius * 2,
            height: haloRadius * 2
        )
        context.fill(
            Path(ellipseIn: haloRect),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: palette.warning.opacity(baseOpacity * glow), location: 0.0),
                    .init(color: palette.positive.opacity(baseOpacity * 0.65 * glow), location: 0.52),
                    .init(color: palette.positive.opacity(0), location: 1.0),
                ]),
                center: center,
                startRadius: 6,
                endRadius: haloRadius
            )
        )
    }

    private func drawHillockBack(in context: inout GraphicsContext, colors: MascotColors) {
        let squash = pose.moundSquash * 5

        // Gentle grassy mound floating cleanly without a boxed ground edge.
        var hill = Path()
        hill.move(to: CGPoint(x: 24, y: 182))
        hill.addCurve(
            to: CGPoint(x: 132, y: 155 + squash * 0.4),
            control1: CGPoint(x: 54, y: 158),
            control2: CGPoint(x: 92, y: 154)
        )
        hill.addCurve(
            to: CGPoint(x: 236, y: 182),
            control1: CGPoint(x: 174, y: 155 + squash * 0.6),
            control2: CGPoint(x: 212, y: 162)
        )
        hill.addCurve(
            to: CGPoint(x: 130, y: 194),
            control1: CGPoint(x: 214, y: 195),
            control2: CGPoint(x: 174, y: 196)
        )
        hill.addCurve(
            to: CGPoint(x: 24, y: 182),
            control1: CGPoint(x: 84, y: 196),
            control2: CGPoint(x: 44, y: 193)
        )
        hill.closeSubpath()

        context.fill(
            hill,
            with: .linearGradient(
                Gradient(colors: [colors.grassLight, colors.grassMid, colors.grassShadow]),
                startPoint: CGPoint(x: 130, y: 154),
                endPoint: CGPoint(x: 130, y: 196)
            )
        )

        // Soft sunlit rim arc across the crest of the hill.
        var crestHighlight = Path()
        crestHighlight.move(to: CGPoint(x: 46, y: 172))
        crestHighlight.addCurve(
            to: CGPoint(x: 214, y: 172),
            control1: CGPoint(x: 96, y: 154),
            control2: CGPoint(x: 168, y: 154)
        )
        context.stroke(
            crestHighlight,
            with: .color(colors.grassHighlight.opacity(0.55)),
            style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
        )

        // Decorative grass tufts and tiny meadow dots on left & right flanks.
        drawGrassTuft(at: CGPoint(x: 52, y: 173), scale: 0.9, in: &context, color: colors.grassMid)
        drawGrassTuft(at: CGPoint(x: 204, y: 171), scale: 1.0, in: &context, color: colors.grassMid)
        drawGrassTuft(at: CGPoint(x: 218, y: 177), scale: 0.75, in: &context, color: colors.grassShadow)

        drawBlossom(at: CGPoint(x: 62, y: 176), petalColor: colors.blossomCream, centerColor: palette.warning, in: &context)
        drawBlossom(at: CGPoint(x: 198, y: 176), petalColor: colors.blossomPink, centerColor: palette.warning, in: &context)

        // Back half of the warm planting soil patch.
        let spot = SquirrelPlantingTimeline.plantingSpot
        let soilW: CGFloat = 46 + pose.moundSquash * 8
        let soilH: CGFloat = 15 - pose.moundSquash * 2.5
        let soilRect = CGRect(x: spot.x - soilW * 0.5, y: spot.y - soilH * 0.5, width: soilW, height: soilH)
        context.fill(
            Path(ellipseIn: soilRect),
            with: .radialGradient(
                Gradient(colors: [colors.soilDark, colors.soilMid]),
                center: CGPoint(x: spot.x, y: spot.y - 1),
                startRadius: 2,
                endRadius: soilW * 0.55
            )
        )
    }

    private func drawSoilForegroundLip(in context: inout GraphicsContext, colors: MascotColors) {
        let spot = SquirrelPlantingTimeline.plantingSpot
        let soilW: CGFloat = 48 + pose.moundSquash * 8
        let moundRise: CGFloat = pose.phase == .pat || pose.phase == .sprout || pose.phase == .celebrate
            ? 5.5 - pose.moundSquash * 2.5
            : 2.5

        // Cozy tucked dirt mound drawn over the sunken acorn so it truly sits in the ground.
        var mound = Path()
        mound.move(to: CGPoint(x: spot.x - soilW * 0.5, y: spot.y + 1))
        mound.addCurve(
            to: CGPoint(x: spot.x + soilW * 0.5, y: spot.y + 1),
            control1: CGPoint(x: spot.x - soilW * 0.24, y: spot.y - moundRise),
            control2: CGPoint(x: spot.x + soilW * 0.24, y: spot.y - moundRise)
        )
        mound.addCurve(
            to: CGPoint(x: spot.x - soilW * 0.5, y: spot.y + 1),
            control1: CGPoint(x: spot.x + soilW * 0.34, y: spot.y + 10),
            control2: CGPoint(x: spot.x - soilW * 0.34, y: spot.y + 10)
        )
        mound.closeSubpath()

        context.fill(
            mound,
            with: .linearGradient(
                Gradient(colors: [colors.soilWarm, colors.soilMid, colors.soilDark]),
                startPoint: CGPoint(x: spot.x, y: spot.y - moundRise),
                endPoint: CGPoint(x: spot.x, y: spot.y + 10)
            )
        )

        // Subtle tactile soil pebbles along the rim.
        let pebbles: [(CGFloat, CGFloat, CGFloat)] = [(-11, 3.5, 2.0), (8, 4.5, 1.7), (-2, 5.5, 1.5), (14, 2.5, 1.4)]
        for (dx, dy, r) in pebbles {
            let rect = CGRect(x: spot.x + dx - r, y: spot.y + dy - r, width: r * 2, height: r * 1.5)
            context.fill(Path(ellipseIn: rect), with: .color(colors.soilDark.opacity(0.45)))
        }
    }

    private func drawGrassTuft(at base: CGPoint, scale: CGFloat, in context: inout GraphicsContext, color: Color) {
        var tuft = Path()
        tuft.move(to: base)
        tuft.addQuadCurve(
            to: CGPoint(x: base.x - 5 * scale, y: base.y - 8 * scale),
            control: CGPoint(x: base.x - 1 * scale, y: base.y - 5 * scale)
        )
        tuft.move(to: base)
        tuft.addQuadCurve(
            to: CGPoint(x: base.x + 1 * scale, y: base.y - 10 * scale),
            control: CGPoint(x: base.x + 1 * scale, y: base.y - 5 * scale)
        )
        tuft.move(to: base)
        tuft.addQuadCurve(
            to: CGPoint(x: base.x + 6 * scale, y: base.y - 7 * scale),
            control: CGPoint(x: base.x + 3 * scale, y: base.y - 4 * scale)
        )
        context.stroke(tuft, with: .color(color), style: StrokeStyle(lineWidth: 1.8 * scale, lineCap: .round))
    }

    private func drawBlossom(at center: CGPoint, petalColor: Color, centerColor: Color, in context: inout GraphicsContext) {
        for i in 0..<4 {
            let angle = Double(i) * .pi * 0.5 + 0.4
            let px = center.x + cos(angle) * 2.3
            let py = center.y + sin(angle) * 2.0
            context.fill(
                Path(ellipseIn: CGRect(x: px - 1.6, y: py - 1.6, width: 3.2, height: 3.2)),
                with: .color(petalColor.opacity(0.9))
            )
        }
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - 1.3, y: center.y - 1.3, width: 2.6, height: 2.6)),
            with: .color(centerColor)
        )
    }

    private func drawContactShadow(in context: inout GraphicsContext, colors: MascotColors) {
        let heightAboveGround = max(0, SquirrelPlantingTimeline.standOrigin.y - pose.bodyOrigin.y)
        let factor = max(0.55, 1 - heightAboveGround / 55)
        let w: CGFloat = 52 * factor
        let h: CGFloat = 11 * factor
        let rect = CGRect(
            x: pose.bodyOrigin.x - w * 0.5,
            y: SquirrelPlantingTimeline.standOrigin.y - h * 0.45,
            width: w,
            height: h
        )
        context.fill(
            Path(ellipseIn: rect),
            with: .color(colors.groundShadow.opacity(Double(0.24 * factor)))
        )
    }

    // MARK: - Squirrel Mascot (Chipmunk-pretty, expressive & plush)

    private func drawSquirrelBackLayers(in context: inout GraphicsContext, colors: MascotColors) {
        var sq = context
        sq.translateBy(x: pose.bodyOrigin.x, y: pose.bodyOrigin.y)
        sq.scaleBy(x: pose.bodyScaleX, y: pose.bodyScaleY)
        sq.rotate(by: Angle(radians: pose.bodyLean))

        // 1. Big lush S-curved fluffy tail sweeping up behind her.
        drawFluffyTail(in: &sq, colors: colors)

        // 2. Far hind foot (grounded slightly ahead).
        let farFoot = Path(roundedRect: CGRect(x: 4, y: -9, width: 20, height: 9), cornerRadius: 4.5)
        sq.fill(farFoot, with: .color(colors.furShadow))

        // 3. Back arm reaching toward `pose.backPaw` (drawn behind acorn).
        drawArm(
            fromLocalShoulder: CGPoint(x: 11, y: -33),
            toScenePaw: pose.backPaw,
            in: &context,
            isBack: true,
            colors: colors
        )

        // 4. Plump cute chipmunk torso + creamy belly + signature dorsal stripes.
        drawBody(in: &sq, colors: colors)

        // 5. Near hind foot with cute plush contour.
        var nearFoot = Path()
        nearFoot.move(to: CGPoint(x: -10, y: -2))
        nearFoot.addCurve(
            to: CGPoint(x: 15, y: -2),
            control1: CGPoint(x: -9, y: -11),
            control2: CGPoint(x: 12, y: -11)
        )
        nearFoot.addCurve(
            to: CGPoint(x: -10, y: -2),
            control1: CGPoint(x: 17, y: 1),
            control2: CGPoint(x: -11, y: 1)
        )
        nearFoot.closeSubpath()
        sq.fill(
            nearFoot,
            with: .linearGradient(
                Gradient(colors: [colors.furLight, colors.furMid]),
                startPoint: CGPoint(x: 2, y: -11),
                endPoint: CGPoint(x: 2, y: 1)
            )
        )

        // 6. Pretty rounded chipmunk head with chubby cheeks, stripes, big glossy eyes & perky ears.
        drawHead(in: &sq, colors: colors)
    }

    private func drawSquirrelFrontArm(in context: inout GraphicsContext, colors: MascotColors) {
        drawArm(
            fromLocalShoulder: CGPoint(x: 4, y: -28),
            toScenePaw: pose.frontPaw,
            in: &context,
            isBack: false,
            colors: colors
        )
    }

    private func drawFluffyTail(in context: inout GraphicsContext, colors: MascotColors) {
        var tailCtx = context
        tailCtx.translateBy(x: -13, y: -18)
        tailCtx.rotate(by: Angle(radians: pose.tailSwing))

        // Lush double-curved S-plume silhouette with soft scalloped plush curl.
        var tail = Path()
        tail.move(to: CGPoint(x: 2, y: 4))
        tail.addCurve(
            to: CGPoint(x: -38, y: -22),
            control1: CGPoint(x: -18, y: 8),
            control2: CGPoint(x: -40, y: -2)
        )
        tail.addCurve(
            to: CGPoint(x: -24, y: -74),
            control1: CGPoint(x: -38, y: -44),
            control2: CGPoint(x: -44, y: -64)
        )
        // Soft fluffy curled crown at top of tail.
        tail.addCurve(
            to: CGPoint(x: 4, y: -62),
            control1: CGPoint(x: -10, y: -82),
            control2: CGPoint(x: 10, y: -76)
        )
        tail.addCurve(
            to: CGPoint(x: -10, y: -44),
            control1: CGPoint(x: 0, y: -50),
            control2: CGPoint(x: -4, y: -48)
        )
        tail.addCurve(
            to: CGPoint(x: -11, y: -12),
            control1: CGPoint(x: -16, y: -36),
            control2: CGPoint(x: -16, y: -22)
        )
        tail.addCurve(
            to: CGPoint(x: 2, y: 4),
            control1: CGPoint(x: -8, y: -3),
            control2: CGPoint(x: -2, y: 2)
        )
        tail.closeSubpath()

        tailCtx.fill(
            tail,
            with: .linearGradient(
                Gradient(colors: [colors.furHighlight, colors.furMid, colors.furShadow]),
                startPoint: CGPoint(x: -14, y: -78),
                endPoint: CGPoint(x: -24, y: 6)
            )
        )

        // Signature warm creamy inner stripe sweeping inside the fluffy tail.
        var innerStripe = Path()
        innerStripe.move(to: CGPoint(x: -6, y: -4))
        innerStripe.addCurve(
            to: CGPoint(x: -27, y: -32),
            control1: CGPoint(x: -22, y: -4),
            control2: CGPoint(x: -30, y: -16)
        )
        innerStripe.addCurve(
            to: CGPoint(x: -10, y: -65),
            control1: CGPoint(x: -26, y: -48),
            control2: CGPoint(x: -24, y: -62)
        )
        innerStripe.addCurve(
            to: CGPoint(x: -15, y: -48),
            control1: CGPoint(x: -6, y: -64),
            control2: CGPoint(x: -10, y: -55)
        )
        innerStripe.addCurve(
            to: CGPoint(x: -6, y: -4),
            control1: CGPoint(x: -20, y: -34),
            control2: CGPoint(x: -15, y: -12)
        )
        innerStripe.closeSubpath()

        tailCtx.fill(innerStripe, with: .color(colors.creamSoft.opacity(0.82)))

        // Cozy chestnut-cocoa tip accent on the tail's outer curl.
        var tipAccent = Path()
        tipAccent.move(to: CGPoint(x: -16, y: -76))
        tipAccent.addCurve(
            to: CGPoint(x: 4, y: -62),
            control1: CGPoint(x: -4, y: -81),
            control2: CGPoint(x: 10, y: -74)
        )
        tipAccent.addCurve(
            to: CGPoint(x: -16, y: -76),
            control1: CGPoint(x: -4, y: -63),
            control2: CGPoint(x: -11, y: -68)
        )
        tipAccent.closeSubpath()
        tailCtx.fill(tipAccent, with: .color(colors.stripeDark.opacity(0.35)))
    }

    private func drawBody(in context: inout GraphicsContext, colors: MascotColors) {
        // Plump, soft pear-shaped torso.
        var body = Path()
        body.move(to: CGPoint(x: 0, y: -48))
        body.addCurve(
            to: CGPoint(x: 20, y: -18),
            control1: CGPoint(x: 15, y: -46),
            control2: CGPoint(x: 22, y: -32)
        )
        body.addCurve(
            to: CGPoint(x: 0, y: -2),
            control1: CGPoint(x: 19, y: -6),
            control2: CGPoint(x: 11, y: -2)
        )
        body.addCurve(
            to: CGPoint(x: -19, y: -18),
            control1: CGPoint(x: -12, y: -2),
            control2: CGPoint(x: -20, y: -7)
        )
        body.addCurve(
            to: CGPoint(x: 0, y: -48),
            control1: CGPoint(x: -18, y: -32),
            control2: CGPoint(x: -12, y: -48)
        )
        body.closeSubpath()

        context.fill(
            body,
            with: .radialGradient(
                Gradient(colors: [colors.furHighlight, colors.furMid, colors.furShadow]),
                center: CGPoint(x: 4, y: -34),
                startRadius: 4,
                endRadius: 34
            )
        )

        // Soft creamy vanilla belly patch clipped smoothly to the torso.
        var bellyCtx = context
        bellyCtx.clip(to: body)

        let belly = Path(ellipseIn: CGRect(x: -1, y: -40, width: 22, height: 34))
        bellyCtx.fill(
            belly,
            with: .radialGradient(
                Gradient(colors: [colors.creamBright, colors.creamSoft]),
                center: CGPoint(x: 11, y: -25),
                startRadius: 2,
                endRadius: 20
            )
        )

        // Signature chipmunk dorsal stripes curving gracefully along the back!
        var darkBackStripe = Path()
        darkBackStripe.move(to: CGPoint(x: -13, y: -42))
        darkBackStripe.addCurve(
            to: CGPoint(x: -14, y: -12),
            control1: CGPoint(x: -19, y: -32),
            control2: CGPoint(x: -19, y: -20)
        )
        bellyCtx.stroke(
            darkBackStripe,
            with: .color(colors.stripeDark.opacity(0.68)),
            style: StrokeStyle(lineWidth: 6.2, lineCap: .round)
        )

        var creamBackStripe = Path()
        creamBackStripe.move(to: CGPoint(x: -12.5, y: -40))
        creamBackStripe.addCurve(
            to: CGPoint(x: -13.5, y: -14),
            control1: CGPoint(x: -17.8, y: -31),
            control2: CGPoint(x: -17.8, y: -21)
        )
        bellyCtx.stroke(
            creamBackStripe,
            with: .color(colors.creamSoft.opacity(0.92)),
            style: StrokeStyle(lineWidth: 2.3, lineCap: .round)
        )
    }

    private func drawHead(in context: inout GraphicsContext, colors: MascotColors) {
        var headCtx = context
        headCtx.translateBy(x: 4, y: -48)
        headCtx.rotate(by: Angle(radians: pose.headTilt))

        // 1. Far ear (perky rounded chipmunk ear on the upper-right crown).
        drawEar(
            at: CGPoint(x: 14, y: -27),
            tilt: 0.28 + pose.earTwitch * 0.7,
            scale: 0.88,
            in: &headCtx,
            colors: colors
        )

        // 2. Pretty rounded chipmunk head with cute soft chubby cheeks.
        let cheekPuff = CGFloat(pose.smileOpenness) * 1.4
        var head = Path()
        head.move(to: CGPoint(x: 0, y: -33))
        // Right forehead -> sweet soft muzzle curve -> plump cheek -> chin.
        head.addCurve(
            to: CGPoint(x: 24, y: -15),
            control1: CGPoint(x: 14, y: -33),
            control2: CGPoint(x: 23, y: -25)
        )
        head.addCurve(
            to: CGPoint(x: 27 + cheekPuff, y: -4),
            control1: CGPoint(x: 27 + cheekPuff, y: -11),
            control2: CGPoint(x: 29 + cheekPuff, y: -7)
        )
        head.addCurve(
            to: CGPoint(x: 3, y: 7),
            control1: CGPoint(x: 25 + cheekPuff, y: 4),
            control2: CGPoint(x: 15, y: 7)
        )
        // Left chubby cheek -> rounded crown.
        head.addCurve(
            to: CGPoint(x: -24 - cheekPuff * 0.6, y: -6),
            control1: CGPoint(x: -12, y: 7),
            control2: CGPoint(x: -24 - cheekPuff * 0.6, y: 3)
        )
        head.addCurve(
            to: CGPoint(x: 0, y: -33),
            control1: CGPoint(x: -24, y: -21),
            control2: CGPoint(x: -14, y: -33)
        )
        head.closeSubpath()

        headCtx.fill(
            head,
            with: .radialGradient(
                Gradient(colors: [colors.furHighlight, colors.furLight, colors.furMid]),
                center: CGPoint(x: -3, y: -22),
                startRadius: 4,
                endRadius: 34
            )
        )

        // 3. Pretty chipmunk cream cheek/muzzle markings & subtle temple stripe (clipped to head).
        var faceCtx = headCtx
        faceCtx.clip(to: head)

        // Soft cream lower-face & plump cheek glow.
        var creamCheeks = Path()
        creamCheeks.addEllipse(in: CGRect(x: -19, y: -11, width: 26, height: 20))
        creamCheeks.addEllipse(in: CGRect(x: 4, y: -12, width: 25, height: 20))
        faceCtx.fill(creamCheeks, with: .color(colors.creamBright.opacity(0.92)))

        // Delicate chipmunk eye-stripe curving gracefully toward the ear.
        var browStripe = Path()
        browStripe.move(to: CGPoint(x: -22, y: -17))
        browStripe.addQuadCurve(
            to: CGPoint(x: -4, y: -23),
            control: CGPoint(x: -14, y: -22)
        )
        faceCtx.stroke(
            browStripe,
            with: .color(colors.stripeDark.opacity(0.32)),
            style: StrokeStyle(lineWidth: 2.6, lineCap: .round)
        )

        var cheekStripe = Path()
        cheekStripe.move(to: CGPoint(x: -22, y: -11))
        cheekStripe.addQuadCurve(
            to: CGPoint(x: -6, y: -14),
            control: CGPoint(x: -14, y: -13)
        )
        faceCtx.stroke(
            cheekStripe,
            with: .color(colors.creamSoft.opacity(0.85)),
            style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
        )

        // Rosy blush ovals on both cheeks.
        let blushAlpha = 0.25 + pose.blushIntensity * 0.42
        let nearBlush = Path(ellipseIn: CGRect(x: -10, y: -7.5, width: 10.5, height: 6.2))
        let farBlush = Path(ellipseIn: CGRect(x: 16.5, y: -8.0, width: 8.5, height: 5.5))
        faceCtx.fill(nearBlush, with: .color(colors.blush.opacity(blushAlpha)))
        faceCtx.fill(farBlush, with: .color(colors.blush.opacity(blushAlpha * 0.85)))

        // 4. Big glossy expressive eyes!
        drawEye(
            at: CGPoint(x: 1.5, y: -14.5),
            width: 8.6,
            height: 10.2,
            isNearEye: true,
            in: &headCtx,
            colors: colors
        )
        drawEye(
            at: CGPoint(x: 17.5, y: -15.0),
            width: 7.2,
            height: 9.2,
            isNearEye: false,
            in: &headCtx,
            colors: colors
        )

        // 5. Cute velvety button nose + tiny catchlight.
        var nose = Path()
        nose.addRoundedRect(in: CGRect(x: 10.2, y: -10.8, width: 6.2, height: 4.5), cornerSize: CGSize(width: 2.4, height: 2.2))
        headCtx.fill(nose, with: .color(colors.nose))
        headCtx.fill(
            Path(ellipseIn: CGRect(x: 11.4, y: -10.2, width: 2.0, height: 1.2)),
            with: .color(.white.opacity(0.65))
        )

        // 6. Sweet chipmunk smile!
        drawMouth(at: CGPoint(x: 12.2, y: -4.2), in: &headCtx, colors: colors)

        // 7. Near ear (frontmost, perched left-top with soft peach inner lobe).
        drawEar(
            at: CGPoint(x: -13, y: -27),
            tilt: -0.26 - pose.earTwitch,
            scale: 1.0,
            in: &headCtx,
            colors: colors
        )
    }

    private func drawEar(
        at origin: CGPoint,
        tilt: Double,
        scale: CGFloat,
        in context: inout GraphicsContext,
        colors: MascotColors
    ) {
        var earCtx = context
        earCtx.translateBy(x: origin.x, y: origin.y)
        earCtx.rotate(by: Angle(radians: tilt))
        earCtx.scaleBy(x: scale, y: scale)

        // Cute rounded chipmunk ear (fuller & prettier than Scrat's tiny notched ears).
        var outer = Path()
        outer.addEllipse(in: CGRect(x: -7.5, y: -12, width: 15, height: 18))
        earCtx.fill(
            outer,
            with: .linearGradient(
                Gradient(colors: [colors.furHighlight, colors.furMid]),
                startPoint: CGPoint(x: 0, y: -12),
                endPoint: CGPoint(x: 0, y: 6)
            )
        )

        var inner = Path()
        inner.addEllipse(in: CGRect(x: -4.3, y: -8.2, width: 8.6, height: 11.5))
        earCtx.fill(inner, with: .color(colors.earInner))
    }

    private func drawEye(
        at center: CGPoint,
        width: CGFloat,
        height: CGFloat,
        isNearEye: Bool,
        in context: inout GraphicsContext,
        colors: MascotColors
    ) {
        switch pose.expression {
        case .joyful:
            // Sweet curved happy upward crescents (`^ ^`)!
            var arc = Path()
            let halfW = width * 0.56
            arc.move(to: CGPoint(x: center.x - halfW, y: center.y + 1.5))
            arc.addQuadCurve(
                to: CGPoint(x: center.x + halfW, y: center.y + 1.5),
                control: CGPoint(x: center.x, y: center.y - height * 0.62)
            )
            context.stroke(
                arc,
                with: .color(colors.eyeDark),
                style: StrokeStyle(lineWidth: isNearEye ? 2.8 : 2.5, lineCap: .round)
            )

        case .determined:
            // Cute focused effort squint while plunging the acorn into the earth!
            var squint = Path()
            let halfW = width * 0.52
            if isNearEye {
                squint.move(to: CGPoint(x: center.x - halfW, y: center.y - 2.6))
                squint.addQuadCurve(
                    to: CGPoint(x: center.x + halfW, y: center.y + 0.2),
                    control: CGPoint(x: center.x + 1.5, y: center.y - 1.5)
                )
                squint.addQuadCurve(
                    to: CGPoint(x: center.x - halfW * 0.85, y: center.y + 3.0),
                    control: CGPoint(x: center.x + 1.0, y: center.y + 1.6)
                )
            } else {
                squint.move(to: CGPoint(x: center.x + halfW, y: center.y - 2.4))
                squint.addQuadCurve(
                    to: CGPoint(x: center.x - halfW, y: center.y + 0.2),
                    control: CGPoint(x: center.x - 1.5, y: center.y - 1.4)
                )
                squint.addQuadCurve(
                    to: CGPoint(x: center.x + halfW * 0.85, y: center.y + 2.8),
                    control: CGPoint(x: center.x - 1.0, y: center.y + 1.5)
                )
            }
            context.stroke(
                squint,
                with: .color(colors.eyeDark),
                style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
            )

        case .bright:
            let openness = pose.eyeOpenness
            if openness < 0.22 {
                // Soft closed blink curve.
                var blink = Path()
                blink.move(to: CGPoint(x: center.x - width * 0.5, y: center.y + 0.5))
                blink.addQuadCurve(
                    to: CGPoint(x: center.x + width * 0.5, y: center.y + 0.5),
                    control: CGPoint(x: center.x, y: center.y + 3.0)
                )
                context.stroke(
                    blink,
                    with: .color(colors.eyeDark),
                    style: StrokeStyle(lineWidth: 2.3, lineCap: .round)
                )
                return
            }

            let h = height * openness
            let gazeShiftX = pose.gazeX * 1.1
            let gazeShiftY = pose.gazeY * 1.1
            let eyeRect = CGRect(
                x: center.x - width * 0.5 + gazeShiftX * 0.35,
                y: center.y - h * 0.5 + gazeShiftY * 0.35,
                width: width,
                height: h
            )
            let eyePath = Path(ellipseIn: eyeRect)
            context.fill(eyePath, with: .color(colors.eyeDark))

            // Warm honey-amber lower iris crescent for lively depth.
            var irisCtx = context
            irisCtx.clip(to: eyePath)
            let irisRect = CGRect(
                x: eyeRect.minX + 1.0 + gazeShiftX * 0.4,
                y: eyeRect.midY + h * 0.05 + gazeShiftY * 0.3,
                width: width - 2.0,
                height: h * 0.52
            )
            irisCtx.fill(Path(ellipseIn: irisRect), with: .color(colors.eyeAmber.opacity(0.75)))

            // Crisp twin catchlights (large upper-left sparkle + tiny lower-right glint).
            let bigSparkle = CGRect(
                x: eyeRect.minX + width * 0.20 + gazeShiftX * 0.3,
                y: eyeRect.minY + h * 0.16 + gazeShiftY * 0.25,
                width: width * 0.36,
                height: min(h * 0.34, width * 0.36)
            )
            context.fill(Path(ellipseIn: bigSparkle), with: .color(.white))

            let smallSparkle = CGRect(
                x: eyeRect.maxX - width * 0.30,
                y: eyeRect.maxY - h * 0.32,
                width: width * 0.16,
                height: min(h * 0.16, width * 0.16)
            )
            context.fill(Path(ellipseIn: smallSparkle), with: .color(.white.opacity(0.88)))

            // Delicate pretty eyelash flick on the outer upper corner of the near eye.
            if isNearEye {
                var lash = Path()
                lash.move(to: CGPoint(x: eyeRect.minX + 0.6, y: eyeRect.minY + h * 0.26))
                lash.addQuadCurve(
                    to: CGPoint(x: eyeRect.minX - 2.2, y: eyeRect.minY + h * 0.10),
                    control: CGPoint(x: eyeRect.minX - 0.8, y: eyeRect.minY + h * 0.14)
                )
                context.stroke(lash, with: .color(colors.eyeDark), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            }
        }
    }

    private func drawMouth(at origin: CGPoint, in context: inout GraphicsContext, colors: MascotColors) {
        if pose.smileOpenness > 0.52 {
            // Joyful open chipmunk grin with cute rosy inner mouth!
            let openH = 3.6 + (pose.smileOpenness - 0.5) * 6.5
            var openMouth = Path()
            openMouth.move(to: CGPoint(x: origin.x - 4.2, y: origin.y - 0.5))
            openMouth.addQuadCurve(
                to: CGPoint(x: origin.x + 4.4, y: origin.y - 0.8),
                control: CGPoint(x: origin.x + 0.2, y: origin.y + 0.6)
            )
            openMouth.addCurve(
                to: CGPoint(x: origin.x - 4.2, y: origin.y - 0.5),
                control1: CGPoint(x: origin.x + 3.6, y: origin.y + openH),
                control2: CGPoint(x: origin.x - 3.2, y: origin.y + openH)
            )
            openMouth.closeSubpath()
            context.fill(openMouth, with: .color(colors.mouthDark))

            var tongueCtx = context
            tongueCtx.clip(to: openMouth)
            let tongueRect = CGRect(x: origin.x - 3.0, y: origin.y + openH * 0.36, width: 6.2, height: openH * 0.72)
            tongueCtx.fill(Path(ellipseIn: tongueRect), with: .color(colors.mouthPink))

            context.stroke(
                openMouth,
                with: .color(colors.nose.opacity(0.85)),
                style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round)
            )
        } else {
            // Sweet closed `w`-style chipmunk smile.
            var smile = Path()
            smile.move(to: CGPoint(x: origin.x - 4.2, y: origin.y - 0.4))
            smile.addQuadCurve(
                to: CGPoint(x: origin.x + 0.2, y: origin.y + 1.2),
                control: CGPoint(x: origin.x - 2.0, y: origin.y + 2.6)
            )
            smile.addQuadCurve(
                to: CGPoint(x: origin.x + 4.2, y: origin.y - 0.8),
                control: CGPoint(x: origin.x + 2.4, y: origin.y + 2.2)
            )
            context.stroke(
                smile,
                with: .color(colors.nose),
                style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round)
            )
        }
    }

    private func drawArm(
        fromLocalShoulder localShoulder: CGPoint,
        toScenePaw paw: CGPoint,
        in context: inout GraphicsContext,
        isBack: Bool,
        colors: MascotColors
    ) {
        // Transform shoulder from squirrel-local space into scene space so the arm
        // always stays organically connected to the torso while reaching the acorn or mound.
        let sx = localShoulder.x * pose.bodyScaleX
        let sy = localShoulder.y * pose.bodyScaleY
        let cosA = cos(pose.bodyLean)
        let sinA = sin(pose.bodyLean)
        let shoulder = CGPoint(
            x: pose.bodyOrigin.x + sx * cosA - sy * sinA,
            y: pose.bodyOrigin.y + sx * sinA + sy * cosA
        )
        let elbow = CGPoint(
            x: (shoulder.x + paw.x) * 0.5 - 2,
            y: (shoulder.y + paw.y) * 0.5 + 6
        )

        var arm = Path()
        arm.move(to: shoulder)
        arm.addQuadCurve(to: paw, control: elbow)

        let armColor = isBack ? colors.furShadow : colors.furMid
        context.stroke(
            arm,
            with: .color(armColor),
            style: StrokeStyle(lineWidth: 8.5, lineCap: .round)
        )

        // Cute rounded paw mitten at the tip.
        let pawRect = CGRect(x: paw.x - 5.2, y: paw.y - 4.4, width: 10.4, height: 8.8)
        context.fill(
            Path(ellipseIn: pawRect),
            with: .color(isBack ? colors.furMid : colors.furHighlight)
        )
    }

    // MARK: - The Glossy Acorn

    private func drawAcorn(in context: inout GraphicsContext, colors: MascotColors) {
        guard pose.acornOpacity > 0.01 else { return }

        var acornCtx = context
        acornCtx.opacity = pose.acornOpacity

        // Once the acorn enters the dirt patch, clip below the planting rim so
        // it cleanly sinks underground.
        if pose.acornClippedToSoil {
            let clipRect = CGRect(x: 0, y: 0, width: 260, height: SquirrelPlantingTimeline.plantingSpot.y + 4)
            acornCtx.clip(to: Path(clipRect))
        }

        acornCtx.translateBy(x: pose.acornCenter.x, y: pose.acornCenter.y)
        acornCtx.rotate(by: Angle(radians: pose.acornRotation))
        acornCtx.scaleBy(x: pose.acornScale, y: pose.acornScale)

        // Pointed glossy acorn nut body.
        var nut = Path()
        nut.move(to: CGPoint(x: 0, y: 15))
        nut.addCurve(
            to: CGPoint(x: 11.5, y: -3),
            control1: CGPoint(x: 7.5, y: 12),
            control2: CGPoint(x: 12, y: 4)
        )
        nut.addCurve(
            to: CGPoint(x: 0, y: -7),
            control1: CGPoint(x: 10, y: -6),
            control2: CGPoint(x: 5, y: -7)
        )
        nut.addCurve(
            to: CGPoint(x: -11.5, y: -3),
            control1: CGPoint(x: -5, y: -7),
            control2: CGPoint(x: -10, y: -6)
        )
        nut.addCurve(
            to: CGPoint(x: 0, y: 15),
            control1: CGPoint(x: -12, y: 4),
            control2: CGPoint(x: -7.5, y: 12)
        )
        nut.closeSubpath()

        acornCtx.fill(
            nut,
            with: .radialGradient(
                Gradient(colors: [colors.acornHighlight, colors.acornMid, colors.acornDark]),
                center: CGPoint(x: -3.5, y: 0),
                startRadius: 1,
                endRadius: 17
            )
        )

        // Crisp glossy sheen streak along the nut flank.
        var sheen = Path()
        sheen.move(to: CGPoint(x: -6.2, y: -1.5))
        sheen.addQuadCurve(
            to: CGPoint(x: -3.4, y: 8.0),
            control: CGPoint(x: -7.2, y: 4.0)
        )
        acornCtx.stroke(
            sheen,
            with: .color(.white.opacity(0.62)),
            style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
        )

        // Domed oak cap + curved stem.
        var stem = Path()
        stem.move(to: CGPoint(x: 0, y: -13))
        stem.addQuadCurve(to: CGPoint(x: 3.5, y: -18.5), control: CGPoint(x: 0.5, y: -17))
        acornCtx.stroke(stem, with: .color(colors.acornCapDark), style: StrokeStyle(lineWidth: 2.8, lineCap: .round))

        var cap = Path()
        cap.move(to: CGPoint(x: -13.5, y: -3.2))
        cap.addCurve(
            to: CGPoint(x: 13.5, y: -3.2),
            control1: CGPoint(x: -13, y: -14.8),
            control2: CGPoint(x: 13, y: -14.8)
        )
        cap.addQuadCurve(
            to: CGPoint(x: -13.5, y: -3.2),
            control: CGPoint(x: 0, y: 0.8)
        )
        cap.closeSubpath()

        acornCtx.fill(
            cap,
            with: .linearGradient(
                Gradient(colors: [colors.acornCapLight, colors.acornCapDark]),
                startPoint: CGPoint(x: -4, y: -14),
                endPoint: CGPoint(x: 6, y: 0)
            )
        )

        // Delicate cross-hatch detail on the oak cap.
        var capCtx = acornCtx
        capCtx.clip(to: cap)
        var hatch = Path()
        for offset in stride(from: -12.0, through: 12.0, by: 5.5) {
            hatch.move(to: CGPoint(x: offset - 4, y: -14))
            hatch.addLine(to: CGPoint(x: offset + 5, y: 1))
            hatch.move(to: CGPoint(x: offset + 4, y: -14))
            hatch.addLine(to: CGPoint(x: offset - 5, y: 1))
        }
        capCtx.stroke(hatch, with: .color(colors.acornCapDark.opacity(0.55)), style: StrokeStyle(lineWidth: 1.0))
    }

    // MARK: - Twin-Leaf Sprout

    private func drawSprout(in context: inout GraphicsContext, colors: MascotColors) {
        let g = pose.sproutGrowth
        guard g > 0.01 else { return }

        let base = CGPoint(x: SquirrelPlantingTimeline.plantingSpot.x, y: SquirrelPlantingTimeline.plantingSpot.y - 1)
        var sproutCtx = context
        sproutCtx.translateBy(x: base.x, y: base.y)
        sproutCtx.rotate(by: Angle(radians: pose.sproutSway))
        sproutCtx.scaleBy(x: g, y: g)

        // Slender curved bright emerald stem.
        var stem = Path()
        stem.move(to: .zero)
        stem.addCurve(
            to: CGPoint(x: 1, y: -32),
            control1: CGPoint(x: -3, y: -12),
            control2: CGPoint(x: 3, y: -22)
        )
        sproutCtx.stroke(
            stem,
            with: .color(colors.sproutStem),
            style: StrokeStyle(lineWidth: 3.4, lineCap: .round)
        )

        // Left & right glossy teardrop leaves unfurling upward from the stem tip.
        let leafSpread = min(1.0, max(0.0, Double(g - 0.15) / 0.85))
        drawLeaf(
            at: CGPoint(x: 0.5, y: -30),
            angle: -0.42 - (1 - leafSpread) * 0.45,
            scale: CGFloat(0.48 + 0.58 * leafSpread),
            flip: false,
            in: &sproutCtx,
            colors: colors
        )
        drawLeaf(
            at: CGPoint(x: 1.2, y: -31),
            angle: 0.34 + (1 - leafSpread) * 0.45,
            scale: CGFloat(0.44 + 0.54 * leafSpread),
            flip: true,
            in: &sproutCtx,
            colors: colors
        )
    }

    private func drawLeaf(
        at origin: CGPoint,
        angle: Double,
        scale: CGFloat,
        flip: Bool,
        in context: inout GraphicsContext,
        colors: MascotColors
    ) {
        var leafCtx = context
        leafCtx.translateBy(x: origin.x, y: origin.y)
        leafCtx.rotate(by: Angle(radians: angle))
        leafCtx.scaleBy(x: flip ? -scale : scale, y: scale)

        var leaf = Path()
        leaf.move(to: .zero)
        leaf.addCurve(
            to: CGPoint(x: -17, y: -15),
            control1: CGPoint(x: -2, y: -13),
            control2: CGPoint(x: -10, y: -18)
        )
        leaf.addCurve(
            to: .zero,
            control1: CGPoint(x: -16, y: -4),
            control2: CGPoint(x: -9, y: 1)
        )
        leaf.closeSubpath()

        leafCtx.fill(
            leaf,
            with: .linearGradient(
                Gradient(colors: [colors.sproutLight, colors.sproutMid]),
                startPoint: CGPoint(x: -16, y: -16),
                endPoint: CGPoint(x: 0, y: 0)
            )
        )

        // Crisp bright center midrib.
        var midrib = Path()
        midrib.move(to: CGPoint(x: -1.5, y: -1.5))
        midrib.addQuadCurve(to: CGPoint(x: -13.5, y: -12.5), control: CGPoint(x: -8, y: -8))
        leafCtx.stroke(
            midrib,
            with: .color(colors.sproutHighlight.opacity(0.7)),
            style: StrokeStyle(lineWidth: 1.3, lineCap: .round)
        )
    }

    // MARK: - Particles

    private func drawSoilCrumbs(in context: inout GraphicsContext, colors: MascotColors) {
        for crumb in pose.soilCrumbs {
            let r = crumb.radius
            let rect = CGRect(x: crumb.position.x - r, y: crumb.position.y - r, width: r * 2, height: r * 1.7)
            let fill = crumb.isDark ? colors.soilDark : colors.soilWarm
            context.fill(Path(ellipseIn: rect), with: .color(fill.opacity(crumb.opacity)))
        }
    }

    private func drawSparkles(in context: inout GraphicsContext, colors: MascotColors) {
        let slotColors = [palette.warning, palette.positive, palette.accent, palette.cardStateNew]
        for sparkle in pose.sparkles {
            let color = slotColors[sparkle.colorSlot % slotColors.count].opacity(sparkle.opacity)
            var spCtx = context
            spCtx.translateBy(x: sparkle.position.x, y: sparkle.position.y)
            spCtx.rotate(by: Angle(radians: sparkle.rotation))

            if sparkle.isStar {
                let s = sparkle.size
                let inner = s * 0.28
                var star = Path()
                star.move(to: CGPoint(x: 0, y: -s))
                star.addQuadCurve(to: CGPoint(x: s, y: 0), control: CGPoint(x: inner, y: -inner))
                star.addQuadCurve(to: CGPoint(x: 0, y: s), control: CGPoint(x: inner, y: inner))
                star.addQuadCurve(to: CGPoint(x: -s, y: 0), control: CGPoint(x: -inner, y: inner))
                star.addQuadCurve(to: CGPoint(x: 0, y: -s), control: CGPoint(x: -inner, y: -inner))
                star.closeSubpath()
                spCtx.fill(star, with: .color(color))
            } else {
                let r = sparkle.size * 0.6
                let pill = Path(roundedRect: CGRect(x: -r, y: -r * 0.55, width: r * 2, height: r * 1.1), cornerRadius: r * 0.5)
                spCtx.fill(pill, with: .color(color))
            }
        }
    }
}

// MARK: - Illustration Palette

/// Warm natural illustration colors for the chipmunk-squirrel, glossy acorn,
/// woodland mound, and emerald sprout — tuned for crisp contrast in both light
/// and dark appearances while keeping sparkles harmonized with the app theme.
private struct MascotColors {
    let furHighlight: Color
    let furLight: Color
    let furMid: Color
    let furShadow: Color
    let stripeDark: Color
    let creamBright: Color
    let creamSoft: Color
    let earInner: Color
    let blush: Color
    let eyeDark: Color
    let eyeAmber: Color
    let nose: Color
    let mouthDark: Color
    let mouthPink: Color

    let acornHighlight: Color
    let acornMid: Color
    let acornDark: Color
    let acornCapLight: Color
    let acornCapDark: Color

    let grassHighlight: Color
    let grassLight: Color
    let grassMid: Color
    let grassShadow: Color
    let soilWarm: Color
    let soilMid: Color
    let soilDark: Color
    let blossomCream: Color
    let blossomPink: Color
    let groundShadow: Color

    let sproutHighlight: Color
    let sproutLight: Color
    let sproutMid: Color
    let sproutStem: Color

    init(palette: Palette, colorScheme: ColorScheme) {
        let dark = colorScheme == .dark
        // Warm caramel-cinnamon chipmunk coat (slightly brighter on dark backgrounds).
        furHighlight = Color(red: dark ? 0.96 : 0.93, green: dark ? 0.67 : 0.61, blue: dark ? 0.40 : 0.34)
        furLight     = Color(red: dark ? 0.90 : 0.86, green: dark ? 0.56 : 0.51, blue: dark ? 0.30 : 0.25)
        furMid       = Color(red: dark ? 0.81 : 0.77, green: dark ? 0.44 : 0.40, blue: dark ? 0.21 : 0.18)
        furShadow    = Color(red: dark ? 0.62 : 0.58, green: dark ? 0.30 : 0.27, blue: dark ? 0.14 : 0.12)
        stripeDark   = Color(red: 0.40, green: 0.19, blue: 0.09)
        creamBright  = Color(red: 1.00, green: 0.95, blue: 0.86)
        creamSoft    = Color(red: 0.98, green: 0.89, blue: 0.74)
        earInner     = Color(red: 0.97, green: 0.72, blue: 0.68)
        blush        = Color(red: 0.96, green: 0.53, blue: 0.56)
        eyeDark      = Color(red: 0.17, green: 0.08, blue: 0.04)
        eyeAmber     = Color(red: 0.62, green: 0.33, blue: 0.14)
        nose         = Color(red: 0.27, green: 0.12, blue: 0.07)
        mouthDark    = Color(red: 0.46, green: 0.16, blue: 0.15)
        mouthPink    = Color(red: 0.94, green: 0.52, blue: 0.55)

        // Glossy golden-mahogany acorn.
        acornHighlight = Color(red: 0.96, green: 0.75, blue: 0.39)
        acornMid       = Color(red: 0.78, green: 0.45, blue: 0.17)
        acornDark      = Color(red: 0.52, green: 0.26, blue: 0.09)
        acornCapLight  = Color(red: 0.48, green: 0.28, blue: 0.15)
        acornCapDark   = Color(red: 0.31, green: 0.16, blue: 0.08)

        // Cozy meadow mound blended subtly with theme's `positive` hue.
        let positive = palette.positive
        grassHighlight = positive.mix(with: .white, by: dark ? 0.30 : 0.45)
        grassLight     = positive.mix(with: Color(red: 0.45, green: 0.82, blue: 0.44), by: 0.42)
        grassMid       = positive.mix(with: Color(red: 0.24, green: 0.63, blue: 0.33), by: 0.52)
        grassShadow    = positive.mix(with: Color(red: 0.14, green: 0.44, blue: 0.24), by: dark ? 0.62 : 0.48)
        soilWarm       = Color(red: 0.61, green: 0.39, blue: 0.24)
        soilMid        = Color(red: 0.47, green: 0.29, blue: 0.17)
        soilDark       = Color(red: 0.31, green: 0.18, blue: 0.10)
        blossomCream   = Color(red: 1.00, green: 0.97, blue: 0.88)
        blossomPink    = Color(red: 0.99, green: 0.76, blue: 0.82)
        groundShadow   = Color(red: 0.10, green: 0.22, blue: 0.12)

        // Fresh twin-leaf emerald sprout.
        sproutHighlight = Color(red: 0.86, green: 0.98, blue: 0.78)
        sproutLight     = positive.mix(with: Color(red: 0.42, green: 0.89, blue: 0.46), by: 0.5)
        sproutMid       = positive.mix(with: Color(red: 0.18, green: 0.66, blue: 0.32), by: 0.45)
        sproutStem      = positive.mix(with: Color(red: 0.20, green: 0.62, blue: 0.30), by: 0.5)
    }
}
