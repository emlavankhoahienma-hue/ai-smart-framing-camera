//
//  NativeLiquidGlassCoreRegression.cpp
//  AISmartFramingCamera Native C++20 Regression Suite
//
//  Verifies mathematical & physical invariants of NativeLiquidGlassCore.cpp:
//    1. Exact Squircle/Capsule SDF + Smooth-Min Liquid Metaball Union (`smin`)
//    2. Flat Crisp Center vs Convex C^1 Meniscus Rim (zero center text distortion, strong rim lensing)
//    3. Exact 3D Snell's Law Refraction & Cauchy Chromatic RGB Dispersion Ordering (|dR| < |dG| < |dB|)
//    4. Exact Schlick Fresnel Reflectance at normal incidence (F0) vs grazing rim
//    5. 2nd-Order Spring Convergence + 2D Capillary Ripple Perturbation + Automatic Idle Sleep (0% idle GPU)
//    6. CoreMotion Gyro Light Glide + Adaptive Backdrop Luminance Smoke Contrast + NaN Safety
//

#include "../AISmartFramingCamera/Services/NativeLiquidGlassCore.h"

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <limits>
#include <vector>

namespace {

int gFailures = 0;

void check(bool cond, const char* msg) {
    if (!cond) {
        std::fprintf(stderr, "FAIL: %s\n", msg);
        ++gFailures;
    } else {
        std::printf("PASS: %s\n", msg);
    }
}

void testSDFAndMetaballUnion() {
    NLGPhysicsState st{};
    nlg_state_init(&st, NLG_VARIANT_CLEAR);

    NLGCapsuleDesc pill{};
    pill.centerX = 100.0f;
    pill.centerY = 40.0f;
    pill.halfW = 60.0f;
    pill.halfH = 22.0f;
    pill.cornerRadius = 22.0f;

    NLGOpticalSample sCenter{}, sEdge{}, sOutside{};
    nlg_evaluate_optics(&st, &pill, 1, 0.0f, 100.0f, 40.0f, 390.0f, 844.0f, NLG_VARIANT_CLEAR, &sCenter);
    nlg_evaluate_optics(&st, &pill, 1, 0.0f, 100.0f, 18.0f, 390.0f, 844.0f, NLG_VARIANT_CLEAR, &sEdge);
    nlg_evaluate_optics(&st, &pill, 1, 0.0f, 100.0f, 5.0f,  390.0f, 844.0f, NLG_VARIANT_CLEAR, &sOutside);

    std::printf("  [SDF] center=%.2f edge=%.2f outside=%.2f\n", sCenter.sdf, sEdge.sdf, sOutside.sdf);
    check(std::fabs(sCenter.sdf - (-22.0f)) < 0.05f, "Capsule center SDF equals -halfH (-22pt)");
    check(std::fabs(sEdge.sdf) < 0.05f, "Capsule boundary SDF equals 0.0pt");
    check(sOutside.sdf > 12.0f, "Point outside capsule has positive SDF");

    // Two adjacent pills 6pt apart -> smooth-min metaball k=16 pulls a liquid meniscus bridge across the midpoint!
    NLGCapsuleDesc pair[2]{};
    pair[0] = { 60.0f, 40.0f, 30.0f, 20.0f, 20.0f, 0.0f, 0.0f, 0.0f };  // right edge at x=90
    pair[1] = { 126.0f, 40.0f, 30.0f, 20.0f, 20.0f, 0.0f, 0.0f, 0.0f }; // left edge at x=96 (6pt gap -> midpoint x=93)

    NLGOpticalSample sHard{}, sLiquid{};
    nlg_evaluate_optics(&st, pair, 2, 0.0f,  93.0f, 40.0f, 390.0f, 844.0f, NLG_VARIANT_CLEAR, &sHard);
    nlg_evaluate_optics(&st, pair, 2, 16.0f, 93.0f, 40.0f, 390.0f, 844.0f, NLG_VARIANT_CLEAR, &sLiquid);
    std::printf("  [Metaball Gap=6pt] hardSDF=%.2f liquidSDF=%.2f\n", sHard.sdf, sLiquid.sdf);
    check(sHard.sdf > 2.5f && sLiquid.sdf < 0.0f,
          "Smooth-min liquid metaball bridges a 6pt gap (hard>0, liquid<0)");

    // When far apart (gap=40pt > k=16), midpoint stays strictly outside (> 10pt -> zero liquid bridge),
    // and interior of pill 0 (where |d1 - d2| = 90 > k) is untouched bit-for-bit (`sLiquid == sHard`).
    pair[1].centerX = 160.0f; // left edge x=130, gap=40pt, midpoint x=110
    nlg_evaluate_optics(&st, pair, 2, 0.0f,  110.0f, 40.0f, 390.0f, 844.0f, NLG_VARIANT_CLEAR, &sHard);
    nlg_evaluate_optics(&st, pair, 2, 16.0f, 110.0f, 40.0f, 390.0f, 844.0f, NLG_VARIANT_CLEAR, &sLiquid);
    NLGOpticalSample sPill0Hard{}, sPill0Liquid{};
    nlg_evaluate_optics(&st, pair, 2, 0.0f,  60.0f, 40.0f, 390.0f, 844.0f, NLG_VARIANT_CLEAR, &sPill0Hard);
    nlg_evaluate_optics(&st, pair, 2, 16.0f, 60.0f, 40.0f, 390.0f, 844.0f, NLG_VARIANT_CLEAR, &sPill0Liquid);
    check(sLiquid.sdf > 10.0f && std::fabs(sPill0Hard.sdf - sPill0Liquid.sdf) < 1e-4f,
          "Far-apart pills do not spuriously merge when separation exceeds smoothK");
}

void testSnellCauchyFresnelOptics() {
    NLGPhysicsState st{};
    nlg_state_init(&st, NLG_VARIANT_LENS);

    NLGCapsuleDesc orb{};
    orb.centerX = 100.0f;
    orb.centerY = 100.0f;
    orb.halfW = 36.0f;
    orb.halfH = 36.0f;
    orb.cornerRadius = 36.0f;

    // 1. Flat optical center: text must remain undistorted (normal = (0,0,1), UV shift ~ 0, Fresnel = F0)
    NLGOpticalSample sCenter{};
    nlg_evaluate_optics(&st, &orb, 1, 0.0f, 100.0f, 100.0f, 390.0f, 844.0f, NLG_VARIANT_LENS, &sCenter);
    NLGOpticalProfile prof{};
    nlg_get_optical_profile(NLG_VARIANT_LENS, &prof);
    const float expectedF0 = ((1.0f - prof.ior) / (1.0f + prof.ior)) * ((1.0f - prof.ior) / (1.0f + prof.ior));

    std::printf("  [Center Optics] nz=%.5f duG=%.6f fresnel=%.5f (expectedF0=%.5f)\n",
                sCenter.nz, sCenter.refractUVDeltaGX, sCenter.fresnel, expectedF0);
    check(sCenter.nz > 0.9999f && std::fabs(sCenter.refractUVDeltaGX) < 1e-5f && std::fabs(sCenter.refractUVDeltaGY) < 1e-5f,
          "Center plateau stays optically flat with zero text distortion");
    check(std::fabs(sCenter.fresnel - expectedF0) < 1e-4f,
          "Normal-incidence Schlick Fresnel matches exact optical F0 = ((n1-n2)/(n1+n2))^2");

    // 2. Curved meniscus rim (3pt inside right edge -> x = 133): strong Snell bend + ordered Cauchy dispersion
    NLGOpticalSample sRim{}, sGrazing{};
    nlg_evaluate_optics(&st, &orb, 1, 0.0f, 133.0f, 100.0f, 390.0f, 844.0f, NLG_VARIANT_LENS, &sRim);
    nlg_evaluate_optics(&st, &orb, 1, 0.0f, 135.7f, 100.0f, 390.0f, 844.0f, NLG_VARIANT_LENS, &sGrazing);
    const float absR = std::fabs(sRim.refractUVDeltaRX);
    const float absG = std::fabs(sRim.refractUVDeltaGX);
    const float absB = std::fabs(sRim.refractUVDeltaBX);
    std::printf("  [Rim Optics] rim=%.3f nx=%.3f nz=%.3f |duR|=%.5f |duG|=%.5f |duB|=%.5f fresnel=%.4f grazingFresnel=%.4f\n",
                sRim.rimFactor, sRim.nx, sRim.nz, absR, absG, absB, sRim.fresnel, sGrazing.fresnel);
    check(sRim.nx > 0.40f && sRim.nz < 0.92f, "Curved meniscus rim produces genuine outward 3D surface normal");
    check(absG > 0.005f && absR < absG && absG < absB,
          "Cauchy chromatic dispersion strictly orders refraction magnitude |dR| < |dG| < |dB|");
    check(sRim.fresnel > expectedF0 && sGrazing.fresnel > expectedF0 * 2.0f,
          "Grazing meniscus rim exhibits sharply higher Schlick Fresnel reflectance than center");

    // 3. Band-limited bell-curve directional rim + opposite-light caustic counter-rim:
    //    Light is top-left (-0.46, -0.62) -> boundary (0.02pt) stays smooth (zero Nyquist step cliff!),
    //    peaking cleanly at 0.72pt inside top-left rim, decaying sharply by 4.5pt inward,
    //    perpendicular arc staying subtle (zero 360-degree chalky outline), and opposite bottom-right getting caustic glow.
    NLGOpticalSample sTopLeftBoundary{}, sTopLeftPeak{}, sTopLeftInward{}, sPerpPeak{}, sBotRight{};
    nlg_evaluate_optics(&st, &orb, 1, 0.0f,  74.56f,  74.56f, 390.0f, 844.0f, NLG_VARIANT_LENS, &sTopLeftBoundary);
    nlg_evaluate_optics(&st, &orb, 1, 0.0f,  75.05f,  75.05f, 390.0f, 844.0f, NLG_VARIANT_LENS, &sTopLeftPeak);
    nlg_evaluate_optics(&st, &orb, 1, 0.0f,  77.73f,  77.73f, 390.0f, 844.0f, NLG_VARIANT_LENS, &sTopLeftInward);
    nlg_evaluate_optics(&st, &orb, 1, 0.0f, 124.95f,  75.05f, 390.0f, 844.0f, NLG_VARIANT_LENS, &sPerpPeak);
    nlg_evaluate_optics(&st, &orb, 1, 0.0f, 122.98f, 122.98f, 390.0f, 844.0f, NLG_VARIANT_LENS, &sBotRight);
    std::printf("  [Band-Limited Rim] TLBound=%.3f TLPeak0.72pt=%.3f TLIn4.5pt=%.3f PerpPeak=%.3f BR(spec=%.3f,caust=%.3f)\n",
                sTopLeftBoundary.specular, sTopLeftPeak.specular, sTopLeftInward.specular, sPerpPeak.specular, sBotRight.specular, sBotRight.caustic);
    check(sTopLeftBoundary.specular < sTopLeftPeak.specular * 0.35f,
          "Band-limited rim starts smoothly at boundary d=0 (zero Nyquist aliasing cliff)");
    check(sTopLeftPeak.specular > 0.55f && sTopLeftInward.specular < sTopLeftPeak.specular * 0.40f,
          "Specular glass lip peaks cleanly at ~0.72pt inside rim and decays rapidly inward");
    check(sPerpPeak.specular < sTopLeftPeak.specular * 0.35f,
          "Rim highlight is strictly directional rather than a uniform 360-degree chalky outline");
    check(sBotRight.caustic > sTopLeftPeak.caustic + 0.05f,
          "Internal caustic counter-glow focuses on opposite bottom-right rim");
}

void testSpringRipplesGyroAndIdleSleep() {
    NLGPhysicsState st{};
    nlg_state_init(&st, NLG_VARIANT_REGULAR);
    check(st.needsRedraw == 0, "Freshly initialized state starts idle (0% idle GPU)");

    // Trigger press + touch ripple
    nlg_set_interaction(&st, 1, 0.6f, -0.3f);
    nlg_trigger_ripple(&st, 100.0f, 40.0f, 0.85f);
    check(st.needsRedraw == 1, "Touch interaction + ripple wakes CADisplayLink");

    // Step 0.08s -> ripple wavefront at r ~ 12pt should perturb flat center normal!
    for (int i = 0; i < 5; ++i) {
        nlg_step_physics(&st, 1.0f / 60.0f);
    }
    NLGCapsuleDesc widePill{ 100.0f, 40.0f, 80.0f, 30.0f, 24.0f, 0.0f, 0.0f, 0.0f };
    NLGOpticalSample sWave{};
    nlg_evaluate_optics(&st, &widePill, 1, 0.0f, 112.0f, 40.0f, 390.0f, 844.0f, NLG_VARIANT_REGULAR, &sWave);
    std::printf("  [Touch Ripple @83ms] pressPos=%.3f activeRipples=%d waveNx=%.4f\n",
                st.pressSpringPos, st.activeRippleCount, sWave.nx);
    check(st.pressSpringPos > 0.35f && st.pressSpringPos < 1.25f, "Spring press responds snappily without instability");
    check(std::fabs(sWave.nx) > 0.01f, "2D capillary water ripple visibly perturbs flat interior glass normal");

    // Release and advance 1.5s -> springs and ripples MUST converge and return needsRedraw == 0!
    nlg_set_interaction(&st, 0, 0.0f, 0.0f);
    int32_t awake = 1;
    for (int i = 0; i < 95; ++i) {
        awake = nlg_step_physics(&st, 1.0f / 60.0f);
    }
    std::printf("  [Idle Sleep after 1.5s] awake=%d pressPos=%.5f ripples=%d gyroE=%.5f\n",
                awake, st.pressSpringPos, st.activeRippleCount, st.gyroMotionEnergy);
    check(awake == 0 && st.activeRippleCount == 0 && std::fabs(st.pressSpringPos) < 1e-4f,
          "Settled physics automatically pauses CADisplayLink (needsRedraw == 0)");

    // Gyro tilt glides light vector smoothly, handles NaN safely
    const float lxBefore = st.lightX;
    for (int i = 0; i < 20; ++i) {
        nlg_update_gyro_gravity(&st, 0.65f, -0.55f, -0.52f, 1.0f / 30.0f);
        nlg_step_physics(&st, 1.0f / 30.0f);
    }
    nlg_update_gyro_gravity(&st, std::numeric_limits<float>::quiet_NaN(), 0.0f, 0.0f, 1.0f / 30.0f);
    check(std::isfinite(st.lightX) && st.lightX > lxBefore + 0.12f,
          "Gyro gravity smoothly glides studio light direction and ignores NaN inputs");

    // Adaptive backdrop luminance contrast
    std::vector<uint8_t> brightSky(32 * 32 * 4, 240);
    const float skyLuma = nlg_compute_mean_luma_bgra(brightSky.data(), 32, 32, 32 * 4, 0, 0, 32, 32);
    for (int i = 0; i < 25; ++i) {
        nlg_update_backdrop_luma(&st, skyLuma, 0.40f, 1.0f / 30.0f);
    }
    std::printf("  [Adaptive Contrast] skyLuma=%.3f tintOpacity=%.3f\n", skyLuma, st.adaptiveTintOpacity);
    check(skyLuma > 0.90f && st.adaptiveTintOpacity > 0.55f,
          "Bright sky backdrop automatically deepens neutral glass smoke for white-ink legibility");
}

} // namespace

int main() {
    std::printf("=== NativeLiquidGlassCore C++20 Regression Suite ===\n");
    testSDFAndMetaballUnion();
    testSnellCauchyFresnelOptics();
    testSpringRipplesGyroAndIdleSleep();

    if (gFailures > 0) {
        std::fprintf(stderr, "FAILED: %d regression(s)\n", gFailures);
        return 1;
    }
    std::printf("ALL NativeLiquidGlassCore REGRESSIONS PASSED!\n");
    return 0;
}
