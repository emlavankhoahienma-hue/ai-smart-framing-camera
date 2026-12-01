import Foundation
import CoreImage
import CoreGraphics

/// Bo gia lap chat mau quang hoc cua cac dong may anh chup phim co dien va Toy Cam.
/// Mo phong LOMO LC-A, 120LG Medium Format, FXN 35, Toy K, CineStill 800T, 1998 Cam, 1998 Street, Kambo, CPM35 va Vintage Warm 70s.
public enum VintageCamSimulations {

    public static func apply(_ input: CIImage, preset: FilmPreset) -> CIImage? {
        switch preset {
        case .lomoLCA:
            return applyLomoLCA(input)
        case .medium120LG:
            return applyMedium120LG(input)
        case .fxn35:
            return applyFXN35(input)
        case .toyK:
            return applyToyK(input)
        case .cinestill800T:
            return applyCineStill800T(input)
        case .cam1998:
            return apply1998Cam(input)
        case .cam1998Street:
            return applyCam1998Street(input)
        case .kambo:
            return applyKambo(input)
        case .cpm35:
            return applyCPM35(input)
        case .vintageWarm:
            return applyVintageWarm(input)
        default:
            return input
        }
    }

    // MARK: - 1. LOMO LC-A (Ong kinh Minitar 1, tuong phan gat, vignetting sau, bong toi am cyan)
    private static func applyLomoLCA(_ input: CIImage) -> CIImage {
        var out = FilmSimulationCore.applyColorMatrix(
            input,
            red: CIVector(x: 1.12, y: -0.04, z: -0.02, w: 0),
            green: CIVector(x: -0.02, y: 1.10, z: 0.02, w: 0),
            blue: CIVector(x: -0.04, y: 0.02, z: 1.08, w: 0),
            bias: CIVector(x: -0.01, y: 0.02, z: 0.04, w: 0)
        )
        out = FilmSimulationCore.applyColorControls(out, contrast: 1.18, saturation: 1.22)
        out = FilmSimulationCore.applyToneCurve(
            out,
            p0: CGPoint(x: 0.00, y: 0.02),
            p1: CGPoint(x: 0.25, y: 0.18),
            p2: CGPoint(x: 0.50, y: 0.50),
            p3: CGPoint(x: 0.75, y: 0.82),
            p4: CGPoint(x: 1.00, y: 0.98)
        )
        out = FilmSimulationCore.applyOrganicGrain(out, intensity: 0.26, grainSize: 1.7)
        return FilmSimulationCore.applyVignette(out, intensity: 0.52, radius: 1.4)
    }

    // MARK: - 2. 120LG Medium Format (Film kho lon, chuyen vung sang muot ma, hat min sang trong)
    private static func applyMedium120LG(_ input: CIImage) -> CIImage {
        var out = FilmSimulationCore.applyColorMatrix(
            input,
            red: CIVector(x: 1.02, y: 0.01, z: -0.01, w: 0),
            green: CIVector(x: 0.00, y: 1.02, z: 0.01, w: 0),
            blue: CIVector(x: -0.02, y: 0.01, z: 1.00, w: 0),
            bias: CIVector(x: 0.03, y: 0.02, z: 0.02, w: 0)
        )
        out = FilmSimulationCore.applyColorControls(out, contrast: 1.04, saturation: 0.96)
        out = FilmSimulationCore.applyToneCurve(
            out,
            p0: CGPoint(x: 0.00, y: 0.06),
            p1: CGPoint(x: 0.25, y: 0.27),
            p2: CGPoint(x: 0.50, y: 0.51),
            p3: CGPoint(x: 0.75, y: 0.74),
            p4: CGPoint(x: 1.00, y: 0.95)
        )
        out = FilmSimulationCore.applyHalationGlow(out, intensity: 0.16, radius: 12.0)
        out = FilmSimulationCore.applyLensDiffusion(out, intensity: 0.15, radius: 12.0)
        out = FilmSimulationCore.applyLightLeak(out, intensity: 0.24)
        out = FilmSimulationCore.applyOrganicGrain(out, intensity: 0.14, grainSize: 1.2)
        return FilmSimulationCore.applyVignette(out, intensity: 0.28, radius: 2.0)
    }

    // MARK: - 3. FXN 35 (May film PnS Nhat Ban thap nien 90, tone am ngot ngao)
    private static func applyFXN35(_ input: CIImage) -> CIImage {
        var out = FilmSimulationCore.applyColorMatrix(
            input,
            red: CIVector(x: 1.06, y: 0.02, z: -0.02, w: 0),
            green: CIVector(x: 0.01, y: 1.03, z: 0.00, w: 0),
            blue: CIVector(x: -0.03, y: 0.01, z: 0.96, w: 0),
            bias: CIVector(x: 0.02, y: 0.01, z: -0.01, w: 0)
        )
        out = FilmSimulationCore.applyColorControls(out, contrast: 1.10, saturation: 1.05)
        out = FilmSimulationCore.applyToneCurve(
            out,
            p0: CGPoint(x: 0.00, y: 0.04),
            p1: CGPoint(x: 0.25, y: 0.23),
            p2: CGPoint(x: 0.50, y: 0.50),
            p3: CGPoint(x: 0.75, y: 0.77),
            p4: CGPoint(x: 1.00, y: 0.97)
        )
        out = FilmSimulationCore.applyOrganicGrain(out, intensity: 0.20, grainSize: 1.5)
        return FilmSimulationCore.applyVignette(out, intensity: 0.25, radius: 1.9)
    }

    // MARK: - 4. Toy K (May anh nhua Holga / Diana, bien mo ao, mau ruc lo-fi)
    private static func applyToyK(_ input: CIImage) -> CIImage {
        var out = FilmSimulationCore.applyColorMatrix(
            input,
            red: CIVector(x: 1.10, y: -0.02, z: -0.04, w: 0),
            green: CIVector(x: -0.02, y: 1.08, z: 0.01, w: 0),
            blue: CIVector(x: -0.03, y: 0.02, z: 1.04, w: 0),
            bias: CIVector(x: 0.01, y: 0.02, z: 0.03, w: 0)
        )
        out = FilmSimulationCore.applyColorControls(out, contrast: 1.14, saturation: 1.15, brightness: 0.01)
        out = FilmSimulationCore.applyToneCurve(
            out,
            p0: CGPoint(x: 0.00, y: 0.06),
            p1: CGPoint(x: 0.25, y: 0.25),
            p2: CGPoint(x: 0.50, y: 0.50),
            p3: CGPoint(x: 0.75, y: 0.76),
            p4: CGPoint(x: 1.00, y: 0.94)
        )
        out = FilmSimulationCore.applyLensDiffusion(out, intensity: 0.18, radius: 10.0)
        out = FilmSimulationCore.applyLightLeak(out, intensity: 0.22)
        out = FilmSimulationCore.applyOrganicGrain(out, intensity: 0.30, grainSize: 1.8)
        return FilmSimulationCore.applyVignette(out, intensity: 0.48, radius: 1.5)
    }

    // MARK: - 5. CineStill 800T (Phim dien anh quay dem, bong toi am cyan, halation do ruc ro quanh anh sang)
    private static func applyCineStill800T(_ input: CIImage) -> CIImage {
        var out = FilmSimulationCore.applyColorMatrix(
            input,
            red: CIVector(x: 0.94, y: 0.02, z: 0.00, w: 0),
            green: CIVector(x: -0.02, y: 1.02, z: 0.04, w: 0),
            blue: CIVector(x: -0.06, y: 0.06, z: 1.14, w: 0),
            bias: CIVector(x: -0.01, y: 0.02, z: 0.05, w: 0)
        )
        out = FilmSimulationCore.applyColorControls(out, contrast: 1.12, saturation: 1.04)
        out = FilmSimulationCore.applyToneCurve(
            out,
            p0: CGPoint(x: 0.00, y: 0.03),
            p1: CGPoint(x: 0.25, y: 0.21),
            p2: CGPoint(x: 0.50, y: 0.49),
            p3: CGPoint(x: 0.75, y: 0.78),
            p4: CGPoint(x: 1.00, y: 0.98)
        )
        out = FilmSimulationCore.applyHalationGlow(out, intensity: 0.45, radius: 18.0)
        out = FilmSimulationCore.applyOrganicGrain(out, intensity: 0.28, grainSize: 1.6)
        return FilmSimulationCore.applyVignette(out, intensity: 0.24, radius: 2.0)
    }

    // MARK: - 6. 1998 Cam (May chup dung 1 lan thap nien 90, flash gat, am vang reu)
    private static func apply1998Cam(_ input: CIImage) -> CIImage {
        var out = FilmSimulationCore.applyColorMatrix(
            input,
            red: CIVector(x: 1.08, y: 0.02, z: -0.04, w: 0),
            green: CIVector(x: 0.02, y: 1.05, z: 0.00, w: 0),
            blue: CIVector(x: -0.04, y: 0.02, z: 0.92, w: 0),
            bias: CIVector(x: 0.03, y: 0.03, z: -0.01, w: 0)
        )
        out = FilmSimulationCore.applyColorControls(out, contrast: 1.10, saturation: 1.06, brightness: 0.01)
        out = FilmSimulationCore.applyToneCurve(
            out,
            p0: CGPoint(x: 0.00, y: 0.06),
            p1: CGPoint(x: 0.25, y: 0.26),
            p2: CGPoint(x: 0.50, y: 0.51),
            p3: CGPoint(x: 0.75, y: 0.76),
            p4: CGPoint(x: 1.00, y: 0.95)
        )
        out = FilmSimulationCore.applyLightLeak(out, intensity: 0.20)
        out = FilmSimulationCore.applyOrganicGrain(out, intensity: 0.32, grainSize: 1.8)
        return FilmSimulationCore.applyVignette(out, intensity: 0.36, radius: 1.7)
    }

    // MARK: - 7. 1998 Street (Chat lieu anh phong su duong pho 1998, do hat tho, tuong phan cao)
    private static func applyCam1998Street(_ input: CIImage) -> CIImage {
        var out = FilmSimulationCore.applyColorMatrix(
            input,
            red: CIVector(x: 1.06, y: 0.01, z: -0.02, w: 0),
            green: CIVector(x: 0.01, y: 1.04, z: 0.01, w: 0),
            blue: CIVector(x: -0.03, y: 0.01, z: 0.95, w: 0),
            bias: CIVector(x: 0.01, y: 0.01, z: 0.00, w: 0)
        )
        out = FilmSimulationCore.applyColorControls(out, contrast: 1.16, saturation: 1.02)
        out = FilmSimulationCore.applyToneCurve(
            out,
            p0: CGPoint(x: 0.00, y: 0.04),
            p1: CGPoint(x: 0.25, y: 0.22),
            p2: CGPoint(x: 0.50, y: 0.49),
            p3: CGPoint(x: 0.75, y: 0.77),
            p4: CGPoint(x: 1.00, y: 0.97)
        )
        out = FilmSimulationCore.applyOrganicGrain(out, intensity: 0.35, grainSize: 1.9)
        return FilmSimulationCore.applyVignette(out, intensity: 0.30, radius: 1.8)
    }

    // MARK: - 8. Kambo (Phong cach bao chi thoi trang retro, xanh da troi sau, da hong)
    private static func applyKambo(_ input: CIImage) -> CIImage {
        var out = FilmSimulationCore.applyColorMatrix(
            input,
            red: CIVector(x: 1.05, y: 0.01, z: -0.02, w: 0),
            green: CIVector(x: 0.00, y: 1.03, z: 0.01, w: 0),
            blue: CIVector(x: -0.02, y: 0.02, z: 1.06, w: 0),
            bias: CIVector(x: 0.02, y: 0.01, z: 0.01, w: 0)
        )
        out = FilmSimulationCore.applyColorControls(out, contrast: 1.08, saturation: 1.04)
        out = FilmSimulationCore.applyToneCurve(
            out,
            p0: CGPoint(x: 0.00, y: 0.04),
            p1: CGPoint(x: 0.25, y: 0.24),
            p2: CGPoint(x: 0.50, y: 0.50),
            p3: CGPoint(x: 0.75, y: 0.77),
            p4: CGPoint(x: 1.00, y: 0.97)
        )
        out = FilmSimulationCore.applyLensDiffusion(out, intensity: 0.12, radius: 8.0)
        out = FilmSimulationCore.applyOrganicGrain(out, intensity: 0.18, grainSize: 1.4)
        return FilmSimulationCore.applyVignette(out, intensity: 0.22, radius: 2.1)
    }

    // MARK: - 9. CPM35 (May phim compact 35mm kieu Dazz Cam: 2-scale optical soft-focus/bloom + 3D LUT CPM35-Dazz + hat phim huu co)
    private static func applyCPM35(_ input: CIImage) -> CIImage {
        let extent = input.extent
        let shortSide = max(32.0, min(extent.width, extent.height))
        let scaleRef = max(0.25, shortSide / 2688.0)
        var out = input

        // Scale 1: Compact 35mm optical lens softness (sigma1 = 2.0px @2688w, blend 65%)
        let sigma1 = max(1.0, 2.0 * scaleRef)
        if let blur1 = CIFilter(name: "CIGaussianBlur") {
            blur1.setValue(out.clampedToExtent(), forKey: kCIInputImageKey)
            blur1.setValue(sigma1, forKey: kCIInputRadiusKey)
            if let b1 = blur1.outputImage?.cropped(to: extent) {
                out = FilmSimulationCore.applyIntensityBlend(original: out, filtered: b1, intensity: 0.65)
            }
        }
        // Scale 2: Wide atmospheric dreamy mist haze (sigma2 = 18.0px @2688w, blend 18%) + gentle highlight bloom
        let sigma2 = max(4.0, 18.0 * scaleRef)
        if let blur2 = CIFilter(name: "CIGaussianBlur") {
            blur2.setValue(out.clampedToExtent(), forKey: kCIInputImageKey)
            blur2.setValue(sigma2, forKey: kCIInputRadiusKey)
            if let b2 = blur2.outputImage?.cropped(to: extent) {
                out = FilmSimulationCore.applyIntensityBlend(original: out, filtered: b2, intensity: 0.18)
            }
        }
        out = FilmSimulationCore.applyLensDiffusion(out, intensity: 0.14, radius: Float(max(4.0, 14.0 * scaleRef)))

        if let cubeData = FilmSimulationCore.load3DLUT(named: "CPM35-Dazz", dimension: 32) {
            let srgbCS = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            if let cube = CIFilter(name: "CIColorCubeWithColorSpace") {
                cube.setValue(out, forKey: kCIInputImageKey)
                cube.setValue(32, forKey: "inputCubeDimension")
                cube.setValue(cubeData, forKey: "inputCubeData")
                cube.setValue(srgbCS, forKey: "inputColorSpace")
                if let graded = cube.outputImage {
                    out = graded
                }
            }
        } else {
            out = FilmSimulationCore.applyColorMatrix(
                out,
                red: CIVector(x: 0.96, y: 0.03, z: 0.01, w: 0),
                green: CIVector(x: -0.01, y: 1.03, z: 0.02, w: 0),
                blue: CIVector(x: -0.01, y: 0.04, z: 0.93, w: 0),
                bias: CIVector(x: 0.04, y: 0.08, z: 0.06, w: 0)
            )
            out = FilmSimulationCore.applyColorControls(out, contrast: 0.94, saturation: 0.88)
        }
        out = FilmSimulationCore.applyHalationGlow(out, intensity: 0.05, radius: 10.0)
        out = FilmSimulationCore.applyOrganicGrain(out, intensity: 0.30, grainSize: 1.45)
        return FilmSimulationCore.applyVignette(out, intensity: 0.16, radius: 2.2)
    }

    // MARK: - 10. Vintage Warm 70s (Tone mau am ap thap nien 70, vang dong hoai niem)
    private static func applyVintageWarm(_ input: CIImage) -> CIImage {
        var out = FilmSimulationCore.applyColorMatrix(
            input,
            red: CIVector(x: 1.08, y: 0.03, z: -0.04, w: 0),
            green: CIVector(x: 0.02, y: 1.04, z: -0.01, w: 0),
            blue: CIVector(x: -0.04, y: 0.01, z: 0.90, w: 0),
            bias: CIVector(x: 0.04, y: 0.03, z: -0.01, w: 0)
        )
        out = FilmSimulationCore.applyColorControls(out, contrast: 1.06, saturation: 1.02)
        out = FilmSimulationCore.applyToneCurve(
            out,
            p0: CGPoint(x: 0.00, y: 0.07),
            p1: CGPoint(x: 0.25, y: 0.28),
            p2: CGPoint(x: 0.50, y: 0.51),
            p3: CGPoint(x: 0.75, y: 0.74),
            p4: CGPoint(x: 1.00, y: 0.94)
        )
        out = FilmSimulationCore.applyOrganicGrain(out, intensity: 0.25, grainSize: 1.6)
        return FilmSimulationCore.applyVignette(out, intensity: 0.26, radius: 1.9)
    }
}
