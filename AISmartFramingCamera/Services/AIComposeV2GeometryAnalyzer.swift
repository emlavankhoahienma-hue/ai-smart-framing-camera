//
//  AIComposeV2GeometryAnalyzer.swift
//  AISmartFramingCamera
//
//  Fast CPU/vDSP + Apple Vision + DepthAnythingV2 scene geometry analyzer for AI Compose 2 (Beta).
//  Extracts real structural signals (horizon band, dominant line orientations, converging vanishing
//  points, radial rays, frame-in-frame depth portals, S-curve flow, mirror symmetry, open breathing
//  space, and border clutter) in ~5–12ms with zero extra CoreML model weight.
//

import Foundation
import CoreGraphics
import CoreImage
import Accelerate
import Vision

public enum AIComposeV2GeometryAnalyzer {
    private static let gridSide: Int = 144

    /// Analyzes image geometry from an upright `CGImage` plus optional 64x64 `DepthAnythingV2` disparity map.
    public static func analyze(
        cgImage: CGImage,
        subjectRect: CGRect?,
        depthGrid: [Double]? = nil,
        depthSide: Int = 64
    ) -> AIComposeV2SceneSignature {
        guard let luma = downsampleLuma(cgImage: cgImage, side: gridSide) else {
            return .neutral
        }
        let side = gridSide
        let n = side * side

        // 1. Sobel gradients (gx, gy) & edge magnitude
        var gx = [Double](repeating: 0, count: n)
        var gy = [Double](repeating: 0, count: n)
        var mag = [Double](repeating: 0, count: n)

        var horizEnergy: Double = 0
        var vertEnergy: Double = 0
        var diagBackslashEnergy: Double = 0 // `\`
        var diagSlashEnergy: Double = 0     // `/`
        var totalEdgeEnergy: Double = 0

        var rowHorizEnergy = [Double](repeating: 0, count: side)

        for y in 1..<(side - 1) {
            let rowUp = (y - 1) * side
            let rowMid = y * side
            let rowDown = (y + 1) * side
            var rowH: Double = 0
            for x in 1..<(side - 1) {
                let tl = luma[rowUp + x - 1]
                let tc = luma[rowUp + x]
                let tr = luma[rowUp + x + 1]
                let ml = luma[rowMid + x - 1]
                let mr = luma[rowMid + x + 1]
                let bl = luma[rowDown + x - 1]
                let bc = luma[rowDown + x]
                let br = luma[rowDown + x + 1]

                let dx = (-tl + tr - 2.0 * ml + 2.0 * mr - bl + br) * 0.25
                let dy = (-tl - 2.0 * tc - tr + bl + 2.0 * bc + br) * 0.25
                let m = hypot(dx, dy)
                let idx = rowMid + x
                gx[idx] = dx
                gy[idx] = dy
                mag[idx] = m

                guard m > 0.045 else { continue }
                totalEdgeEnergy += m

                // Edge tangent direction is perpendicular to gradient (dx, dy): tangent = (-dy, dx)
                let tx = -dy
                let ty = dx
                var angle = atan2(ty, tx) // [-pi, pi]
                if angle < 0 { angle += .pi } // [0, pi)

                // Bin into 4 directional families (in top-left coordinates:
                // 0 / pi = horizontal, pi/2 = vertical, pi/4 = `\`, 3pi/4 = `/`)
                let deg = angle * 180.0 / .pi
                if deg < 18.0 || deg > 162.0 {
                    horizEnergy += m
                    rowH += m
                } else if deg > 72.0 && deg < 108.0 {
                    vertEnergy += m
                } else if deg >= 18.0 && deg <= 72.0 {
                    diagBackslashEnergy += m
                } else {
                    diagSlashEnergy += m
                }
            }
            rowHorizEnergy[y] = rowH
        }

        let safeTotal = max(1e-6, totalEdgeEnergy)
        let normHoriz = horizEnergy / safeTotal
        let normVert = vertEnergy / safeTotal
        let normBackslash = diagBackslashEnergy / safeTotal
        let normSlash = diagSlashEnergy / safeTotal

        // 2. Dominant horizon line Y: detects BOTH sharp geometric horizons (sea/sky)
        // and natural soft sky-to-ground brightness transitions (hills/sunset/clouds).
        let dominantHorizonY: Double? = {
            let startRow = Int(Double(side) * 0.16)
            let endRow = Int(Double(side) * 0.84)

            // 2a. Sharp horizontal edge band peak
            var bestEdgeRow = -1
            var bestEdgeVal: Double = 0
            var sumBand: Double = 0
            for r in startRow..<endRow {
                let smooth = (rowHorizEnergy[r - 1] + 2.0 * rowHorizEnergy[r] + rowHorizEnergy[r + 1]) * 0.25
                sumBand += smooth
                if smooth > bestEdgeVal {
                    bestEdgeVal = smooth
                    bestEdgeRow = r
                }
            }
            let meanBand = sumBand / Double(max(1, endRow - startRow))
            if normHoriz >= 0.24 && bestEdgeRow >= 0 && bestEdgeVal > meanBand * 1.60 && bestEdgeVal > Double(side) * 0.024 {
                return Double(bestEdgeRow) / Double(side)
            }

            // 2b. Natural sky-over-ground vertical luminance step (handles clouds/mountains/trees)
            var rowMeanLuma = [Double](repeating: 0, count: side)
            for y in 0..<side {
                let row = y * side
                var s: Double = 0
                for x in (side / 10)..<(side * 9 / 10) { s += luma[row + x] }
                rowMeanLuma[y] = s / Double(max(1, side * 8 / 10))
            }
            var bestStepRow = -1
            var bestStepScore: Double = 0
            let win = max(6, side / 12)
            for r in max(win, startRow)..<min(side - win, endRow) {
                var above: Double = 0
                var below: Double = 0
                for k in 1...win {
                    above += rowMeanLuma[r - k]
                    below += rowMeanLuma[r + k]
                }
                let diff = (above - below) / Double(win)
                // Sky brighter than foreground/terrain + moderate horizontal structure
                if diff > 0.16 {
                    let score = diff + (rowHorizEnergy[r] / Double(side)) * 0.8
                    if score > bestStepScore {
                        bestStepScore = score
                        bestStepRow = r
                    }
                }
            }
            if bestStepRow >= 0 && normHoriz >= 0.20 {
                return Double(bestStepRow) / Double(side)
            }
            return nil
        }()

        // 3. Left-right mirror symmetry (blends luma & edge symmetry)
        let symmetryScore = computeMirrorSymmetry(luma: luma, mag: mag, side: side)

        // 4. Open breathing space on 4 sides (inverse edge density) + border clutter
        let openLeft = computeOpenSpace(mag: mag, side: side, xRange: 0..<(side / 3), yRange: (side / 8)..<(side * 7 / 8))
        let openRight = computeOpenSpace(mag: mag, side: side, xRange: (side * 2 / 3)..<side, yRange: (side / 8)..<(side * 7 / 8))
        let openTop = computeOpenSpace(mag: mag, side: side, xRange: (side / 8)..<(side * 7 / 8), yRange: 0..<(side / 3))
        let openBottom = computeOpenSpace(mag: mag, side: side, xRange: (side / 8)..<(side * 7 / 8), yRange: (side * 2 / 3)..<side)
        let borderClutter = computeBorderClutter(mag: mag, side: side)

        // 5. Converging lines / Vanishing Point / Radial hub via tangent line voting on strong non-axis edges
        let (vpPoint, convergingStrength, radialStrength) = estimateVanishingAndRadial(
            gx: gx,
            gy: gy,
            mag: mag,
            side: side
        )

        // 6. S-Curve / Compound Curve flow via vertical scan of strong edge centroid curvature
        let sCurveScore = estimateSCurveScore(mag: mag, side: side)

        // 7. Depth separation & Frame-in-Frame portal detection (using DepthAnythingV2 if available + luma rim cue)
        let (depthSep, frameScore) = computeDepthAndFrameInFrame(
            luma: luma,
            lumaSide: side,
            subjectRect: subjectRect,
            depthGrid: depthGrid,
            depthSide: depthSide
        )

        // 8. Native Apple Vision Horizon Angle (fast, ~2ms)
        let horizonAngleDeg = detectHorizonDegrees(cgImage: cgImage)

        return AIComposeV2SceneSignature(
            horizonAngleDegrees: horizonAngleDeg,
            dominantHorizonY: dominantHorizonY,
            horizontalLineEnergy: normHoriz,
            verticalLineEnergy: normVert,
            diagonalBackslashEnergy: normBackslash,
            diagonalSlashEnergy: normSlash,
            convergingPoint: vpPoint,
            convergingStrength: convergingStrength,
            radialStrength: radialStrength,
            frameInFrameScore: frameScore,
            sCurveScore: sCurveScore,
            symmetryScore: symmetryScore,
            depthSeparation: depthSep,
            openSpaceLeft: openLeft,
            openSpaceRight: openRight,
            openSpaceTop: openTop,
            openSpaceBottom: openBottom,
            borderClutterScore: borderClutter
        )
    }

    // MARK: - Internal Geometry Extractors

    private static func downsampleLuma(cgImage: CGImage, side: Int) -> [Double]? {
        var bytes = [UInt8](repeating: 0, count: side * side)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &bytes,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        var floatBuf = [Float](repeating: 0, count: side * side)
        var scaledBuf = [Float](repeating: 0, count: side * side)
        vDSP_vfltu8(bytes, 1, &floatBuf, 1, vDSP_Length(side * side))
        var scale: Float = 1.0 / 255.0
        vDSP_vsmul(floatBuf, 1, &scale, &scaledBuf, 1, vDSP_Length(side * side))
        return scaledBuf.map { Double($0) }
    }

    private static func computeMirrorSymmetry(luma: [Double], mag: [Double], side: Int) -> Double {
        let half = side / 2
        var lumaDiffSum: Double = 0
        var edgeDiffSum: Double = 0
        var count: Double = 0
        let step = 2
        var y = 6
        while y < side - 6 {
            let row = y * side
            var x = 6
            while x < half {
                let mx = side - 1 - x
                lumaDiffSum += abs(luma[row + x] - luma[row + mx])
                edgeDiffSum += abs(mag[row + x] - mag[row + mx])
                count += 1
                x += step
            }
            y += step
        }
        guard count > 0 else { return 0.35 }
        let lumaSim = max(0, 1.0 - (lumaDiffSum / count) * 3.1)
        let edgeSim = max(0, 1.0 - (edgeDiffSum / count) * 4.5)
        return max(0, min(1, 0.58 * lumaSim + 0.42 * edgeSim))
    }

    private static func computeOpenSpace(
        mag: [Double],
        side: Int,
        xRange: Range<Int>,
        yRange: Range<Int>
    ) -> Double {
        var edgeSum: Double = 0
        var count: Double = 0
        for y in yRange {
            let row = y * side
            for x in xRange {
                edgeSum += min(1.0, mag[row + x] * 4.2)
                count += 1
            }
        }
        guard count > 0 else { return 0.5 }
        let density = edgeSum / count
        return max(0, min(1, 1.0 - density * 1.45))
    }

    private static func computeBorderClutter(mag: [Double], side: Int) -> Double {
        let band = max(6, side / 12)
        var sum: Double = 0
        var count: Double = 0
        for y in 0..<side {
            let row = y * side
            let isBorderY = y < band || y >= side - band
            for x in 0..<side {
                if isBorderY || x < band || x >= side - band {
                    sum += min(1.0, mag[row + x] * 4.0)
                    count += 1
                }
            }
        }
        guard count > 0 else { return 0.25 }
        return max(0, min(1, sum / count))
    }

    /// Accumulates tangent-ray votes on a coarse 9x9 vanishing-point grid over diagonal edges.
    /// Requires rays from at least 2 distinct angular quadrants so parallel stripes never fake a vanishing point.
    private static func estimateVanishingAndRadial(
        gx: [Double],
        gy: [Double],
        mag: [Double],
        side: Int
    ) -> (CGPoint?, Double, Double) {
        let gridN = 9
        var votes = [Double](repeating: 0, count: gridN * gridN)
        var leftVotes = [Double](repeating: 0, count: gridN * gridN)
        var rightVotes = [Double](repeating: 0, count: gridN * gridN)
        var totalDiagonalWeight: Double = 0

        let invSide = 1.0 / Double(side)
        let step = 3
        var y = 6
        while y < side - 6 {
            let row = y * side
            let ny = Double(y) * invSide
            var x = 6
            while x < side - 6 {
                let idx = row + x
                let m = mag[idx]
                if m > 0.085 {
                    let dx = gx[idx]
                    let dy = gy[idx]
                    // Edge tangent unit vector
                    let tx = -dy / m
                    let ty = dx / m
                    // Only consider slanted perspective lines (avoid pure 0°/90° grid lines)
                    let absTx = abs(tx)
                    let absTy = abs(ty)
                    if absTx > 0.22 && absTy > 0.22 {
                        totalDiagonalWeight += m
                        let nx = Double(x) * invSide
                        let isLeftSlope = (tx * ty) > 0 // `\` vs `/`

                        // Cast short ray intersections onto the 9x9 VP accumulator grid
                        for gyi in 1..<(gridN - 1) {
                            let cy = (Double(gyi) + 0.5) / Double(gridN)
                            for gxi in 1..<(gridN - 1) {
                                let cx = (Double(gxi) + 0.5) / Double(gridN)
                                let rx = cx - nx
                                let ry = cy - ny
                                let rDist = hypot(rx, ry)
                                guard rDist > 0.08 else { continue }
                                // Perpendicular distance from cell center to edge tangent line: |rx*ty - ry*tx|
                                let perpDist = abs(rx * ty - ry * tx)
                                if perpDist < 0.048 {
                                    let cell = gyi * gridN + gxi
                                    let w = m * (1.0 - perpDist / 0.048)
                                    votes[cell] += w
                                    if isLeftSlope { leftVotes[cell] += w } else { rightVotes[cell] += w }
                                }
                            }
                        }
                    }
                }
                x += step
            }
            y += step
        }

        guard totalDiagonalWeight > 2.0 else {
            return (nil, 0.0, 0.0)
        }

        var bestCell = -1
        var bestBalancedScore: Double = 0
        for cell in 0..<(gridN * gridN) {
            let lv = leftVotes[cell]
            let rv = rightVotes[cell]
            guard lv > 0.4 && rv > 0.4 else { continue }
            // Geometric mean rewards true bilateral convergence (lines coming from BOTH left & right)
            let balanced = sqrt(lv * rv) * 2.0
            if balanced > bestBalancedScore {
                bestBalancedScore = balanced
                bestCell = cell
            }
        }

        guard bestCell >= 0 else { return (nil, 0.0, 0.0) }
        let gxIdx = bestCell % gridN
        let gyIdx = bestCell / gridN
        let vp = CGPoint(
            x: (CGFloat(gxIdx) + 0.5) / CGFloat(gridN),
            y: (CGFloat(gyIdx) + 0.5) / CGFloat(gridN)
        )
        let concentration = min(1.0, bestBalancedScore / max(3.5, totalDiagonalWeight * 0.42))
        // Converging lines typically place the vanishing point in upper/mid frame;
        // radial hubs can sit anywhere in [0.22, 0.78] with strong balanced ray spread.
        let isUpperMidVP = vp.y >= 0.14 && vp.y <= 0.62
        let convStrength = isUpperMidVP ? concentration : concentration * 0.65
        let radStrength = min(1.0, concentration * (votes[bestCell] / max(3.0, totalDiagonalWeight * 0.55)))
        return (vp, convStrength, radStrength)
    }

    /// Detects continuous S-curve flow by tracking dominant edge horizontal center across vertical bands
    /// and checking for a clear inflection (direction reversal) with smooth continuity.
    private static func estimateSCurveScore(mag: [Double], side: Int) -> Double {
        let bands = 10
        let bandH = side / bands
        var centroids: [Double] = []
        centroids.reserveCapacity(bands)

        for b in 0..<bands {
            let y0 = b * bandH
            let y1 = min(side, y0 + bandH)
            var sumX: Double = 0
            var sumW: Double = 0
            for y in y0..<y1 {
                let row = y * side
                for x in (side / 10)..<(side * 9 / 10) {
                    let m = mag[row + x]
                    if m > 0.09 {
                        sumX += Double(x) * m
                        sumW += m
                    }
                }
            }
            guard sumW > 0.8 else { return 0.0 }
            centroids.append((sumX / sumW) / Double(side))
        }

        guard centroids.count == bands else { return 0.0 }
        // Measure first-difference steps & sign changes (true S-curve bends left then right or vice versa)
        var signChanges = 0
        var lastSign = 0
        var totalAmplitude: Double = 0
        var maxJump: Double = 0
        for i in 1..<centroids.count {
            let d = centroids[i] - centroids[i - 1]
            let ad = abs(d)
            totalAmplitude += ad
            if ad > maxJump { maxJump = ad }
            if ad > 0.025 {
                let s = d > 0 ? 1 : -1
                if lastSign != 0 && s != lastSign {
                    signChanges += 1
                }
                lastSign = s
            }
        }
        // Smooth S-curve has 1–2 clear inflections, noticeable sweep, and no discontinuous jump
        guard signChanges >= 1 && signChanges <= 2, maxJump < 0.24, totalAmplitude >= 0.16 else {
            return 0.0
        }
        return max(0, min(1, (totalAmplitude - 0.12) * 2.2))
    }

    private static func computeDepthAndFrameInFrame(
        luma: [Double],
        lumaSide: Int,
        subjectRect: CGRect?,
        depthGrid: [Double]?,
        depthSide: Int
    ) -> (depthSeparation: Double, frameInFrameScore: Double) {
        // 1. Luma rim-vs-center contrast (dark doorway/window surrounding brighter inner scene)
        var rimLuma: Double = 0
        var rimCount: Double = 0
        var coreLuma: Double = 0
        var coreCount: Double = 0
        let rimBand = max(8, lumaSide / 7)
        for y in 0..<lumaSide {
            let row = y * lumaSide
            let isRimY = y < rimBand || y >= lumaSide - rimBand
            for x in 0..<lumaSide {
                let v = luma[row + x]
                if isRimY || x < rimBand || x >= lumaSide - rimBand {
                    rimLuma += v
                    rimCount += 1
                } else if x >= lumaSide / 4 && x < lumaSide * 3 / 4 && y >= lumaSide / 4 && y < lumaSide * 3 / 4 {
                    coreLuma += v
                    coreCount += 1
                }
            }
        }
        let rimDarkerCue = max(0, ((coreLuma / max(1, coreCount)) - (rimLuma / max(1, rimCount))) * 2.4)

        guard let depth = depthGrid, depth.count == depthSide * depthSide else {
            return (0.30, min(0.75, rimDarkerCue * 0.7))
        }

        // 2. DepthAnythingV2 foreground-vs-background separation for subject
        var depthSep = 0.30
        if let rect = subjectRect {
            let x0 = max(0, min(depthSide - 1, Int(rect.minX * CGFloat(depthSide))))
            let x1 = max(x0 + 1, min(depthSide, Int(rect.maxX * CGFloat(depthSide))))
            let y0 = max(0, min(depthSide - 1, Int(rect.minY * CGFloat(depthSide))))
            let y1 = max(y0 + 1, min(depthSide, Int(rect.maxY * CGFloat(depthSide))))

            var fgSum: Double = 0
            var fgCount: Double = 0
            var bgSum: Double = 0
            var bgCount: Double = 0
            for y in 0..<depthSide {
                let row = y * depthSide
                for x in 0..<depthSide {
                    let d = depth[row + x]
                    if x >= x0 && x < x1 && y >= y0 && y < y1 {
                        fgSum += d
                        fgCount += 1
                    } else {
                        bgSum += d
                        bgCount += 1
                    }
                }
            }
            if fgCount > 0 && bgCount > 0 {
                let fgMean = fgSum / fgCount
                let bgMean = bgSum / bgCount
                // Normalized disparity is higher for closer foreground objects
                depthSep = max(0, min(1, 0.35 + (fgMean - bgMean) * 1.85))
            }
        }

        // 3. Depth Frame-in-Frame portal: outer border significantly closer than deep central portal
        let dRim = max(4, depthSide / 6)
        var dRimSum: Double = 0
        var dRimCount: Double = 0
        var dCoreSum: Double = 0
        var dCoreCount: Double = 0
        for y in 0..<depthSide {
            let row = y * depthSide
            let isRimY = y < dRim || y >= depthSide - dRim
            for x in 0..<depthSide {
                let d = depth[row + x]
                if isRimY || x < dRim || x >= depthSide - dRim {
                    dRimSum += d
                    dRimCount += 1
                } else if x >= depthSide / 4 && x < depthSide * 3 / 4 && y >= depthSide / 4 && y < depthSide * 3 / 4 {
                    dCoreSum += d
                    dCoreCount += 1
                }
            }
        }
        let rimMean = dRimSum / max(1, dRimCount)
        let coreMean = dCoreSum / max(1, dCoreCount)
        let depthPortalCue = max(0, (rimMean - coreMean) * 2.8)
        let frameScore = max(0, min(1, 0.65 * depthPortalCue + 0.35 * rimDarkerCue))

        return (depthSep, frameScore)
    }

    private static func detectHorizonDegrees(cgImage: CGImage) -> Double {
        let request = VNDetectHorizonRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        guard (try? handler.perform([request])) != nil,
              let obs = request.results?.first,
              obs.confidence >= 0.45 else {
            return 0.0
        }
        let deg = Double(obs.angle) * 180.0 / .pi
        return deg.isFinite ? max(-25.0, min(25.0, deg)) : 0.0
    }
}
