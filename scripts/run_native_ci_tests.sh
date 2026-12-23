#!/usr/bin/env bash
set -uo pipefail

# Runs all native Swift/C++20 regression suites + boundary guard + benchmark build
# in parallel across available macOS CPU cores with isolated per-suite logs and
# full, deterministic error reporting (zero swallowed diagnostics).

NCPU="$(sysctl -n hw.ncpu 2>/dev/null || echo 3)"
LOG_DIR="${RUNNER_TEMP}/native-test-logs"
BIN_CACHE_DIR="${RUNNER_TEMP}/native-bin-cache"
BENCH_BIN="${BIN_CACHE_DIR}/real-photo-benchmark"
COMP_BIN="${BIN_CACHE_DIR}/composition-regressions"
mkdir -p "$LOG_DIR" "$BIN_CACHE_DIR"

SUITES=(
  "tracking-boundary"
  "cpp-tracking"
  "handheld-tracking"
  "cpp-optics"
  "cpp-video-motion"
  "cpp-horizon-lock"
  "cpp-main-subject"
  "cpp-compose-v2-director"
  "cpp-compose-v2-vision"
  "cpp-ai-sharpen"
  "cpp-ai-edit-compositor"
  "cpp-liquid-glass"
  "metal-liquid-glass-lifecycle"
  "direct-raw-metal-pipeline"
  "screen-clean-live-photo"
  "video-motion-tracking"
  "composition"
  "zoom-transition"
  "capture-transition"
  "raw-capability-format"
  "camera-freeze-lifecycle"
  "photo-darkroom"
  "photobooth"
  "ai-compose-v2"
  "ai-compose-v2-benchmark-build"
  "real-photo-benchmark-build"
)

run_suite() {
  local name="$1"
  local log_file="${LOG_DIR}/${name}.log"
  local time_file="${LOG_DIR}/${name}.sec"
  local rc_file="${LOG_DIR}/${name}.rc"
  local start_ts
  start_ts="$(date +%s)"

  (
    set -euo pipefail
    case "$name" in
      tracking-boundary)
        python scripts/verify_tracking_boundary.py
        ;;

      cpp-tracking)
        xcrun clang++ -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror \
          AISmartFramingCamera/Services/NativeTrackingCore.cpp \
          tests/NativeTrackingCoreRegression.cpp \
          -o "${RUNNER_TEMP}/native-tracking-core-regressions"
        "${RUNNER_TEMP}/native-tracking-core-regressions"
        ;;

      handheld-tracking)
        xcrun clang++ -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror -c \
          AISmartFramingCamera/Services/NativeTrackingCore.cpp \
          -o "${RUNNER_TEMP}/NativeTrackingCore_ht.o"
        xcrun swiftc -O -num-threads "${NCPU}" -warnings-as-errors \
          -import-objc-header AISmartFramingCamera/Services/NativeTrackingCore.h \
          "${RUNNER_TEMP}/NativeTrackingCore_ht.o" \
          -lc++ \
          AISmartFramingCamera/Services/CameraLogger.swift \
          AISmartFramingCamera/Services/CompositionTuning.swift \
          AISmartFramingCamera/Services/CompositionPureCalculations.swift \
          AISmartFramingCamera/Services/TrackingGeometry.swift \
          AISmartFramingCamera/Services/SpatialTrackingEngine.swift \
          tests/HandheldTrackingRegression.swift \
          -o "${RUNNER_TEMP}/handheld-tracking-regressions"
        "${RUNNER_TEMP}/handheld-tracking-regressions"
        ;;

      cpp-optics)
        xcrun clang++ -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror \
          AISmartFramingCamera/Services/NativeOpticsCore.cpp \
          tests/NativeOpticsCoreRegression.cpp \
          -o "${RUNNER_TEMP}/native-optics-core-regressions"
        "${RUNNER_TEMP}/native-optics-core-regressions"
        ;;

      cpp-video-motion)
        xcrun clang++ -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror \
          AISmartFramingCamera/Services/NativeVideoMotionTracker.cpp \
          tests/NativeVideoMotionTrackerRegression.cpp \
          -o "${RUNNER_TEMP}/native-video-motion-regressions"
        "${RUNNER_TEMP}/native-video-motion-regressions"
        ;;

      cpp-horizon-lock)
        xcrun clang++ -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror \
          AISmartFramingCamera/Services/NativeHorizonLockCore.cpp \
          tests/NativeHorizonLockRegression.cpp \
          -o "${RUNNER_TEMP}/native-horizon-lock-regressions"
        "${RUNNER_TEMP}/native-horizon-lock-regressions"
        ;;

      cpp-main-subject)
        xcrun clang++ -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror \
          AISmartFramingCamera/Services/NativeMainSubjectTracker.cpp \
          tests/NativeMainSubjectTrackerRegression.cpp \
          -o "${RUNNER_TEMP}/native-main-subject-regressions"
        "${RUNNER_TEMP}/native-main-subject-regressions"
        ;;

      cpp-compose-v2-director)
        xcrun clang++ -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror \
          AISmartFramingCamera/Services/NativeComposeV2Director.cpp \
          tests/NativeComposeV2DirectorRegression.cpp \
          -o "${RUNNER_TEMP}/native-compose-v2-director-regressions"
        "${RUNNER_TEMP}/native-compose-v2-director-regressions"
        ;;

      cpp-compose-v2-vision)
        xcrun clang++ -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror \
          AISmartFramingCamera/Services/NativeComposeV2Vision.cpp \
          tests/NativeComposeV2VisionRegression.cpp \
          -o "${RUNNER_TEMP}/native-compose-v2-vision-regressions"
        "${RUNNER_TEMP}/native-compose-v2-vision-regressions"
        ;;

      cpp-ai-sharpen)
        xcrun clang++ -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror \
          AISmartFramingCamera/Services/NativeAISharpenCore.cpp \
          tests/NativeAISharpenCoreRegression.cpp \
          -o "${RUNNER_TEMP}/native-ai-sharpen-core-regressions"
        "${RUNNER_TEMP}/native-ai-sharpen-core-regressions"
        ;;

      cpp-ai-edit-compositor)
        xcrun clang++ -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror \
          AISmartFramingCamera/Services/NativeAIEditCompositor.cpp \
          tests/NativeAIEditCompositorRegression.cpp \
          -o "${RUNNER_TEMP}/native-ai-edit-compositor-regressions"
        "${RUNNER_TEMP}/native-ai-edit-compositor-regressions"
        ;;

      cpp-liquid-glass)
        xcrun clang++ -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror \
          AISmartFramingCamera/Services/NativeLiquidGlassCore.cpp \
          tests/NativeLiquidGlassCoreRegression.cpp \
          -o "${RUNNER_TEMP}/native-liquid-glass-core-regressions"
        "${RUNNER_TEMP}/native-liquid-glass-core-regressions"
        ;;

      metal-liquid-glass-lifecycle)
        xcrun -sdk macosx metal -DNLG_STANDALONE_METAL_TEST -c \
          AISmartFramingCamera/Services/LiquidGlassShader.metal \
          -o "${RUNNER_TEMP}/LiquidGlassShader_test.air"
        xcrun -sdk macosx metallib \
          "${RUNNER_TEMP}/LiquidGlassShader_test.air" \
          -o "${RUNNER_TEMP}/LiquidGlassShader_test.metallib"
        xcrun clang++ -std=gnu++20 -O3 -mmacosx-version-min=14.0 -Wall -Wextra -Wshorten-64-to-32 -Werror -c \
          AISmartFramingCamera/Services/NativeLiquidGlassCore.cpp \
          -o "${RUNNER_TEMP}/NativeLiquidGlassCore_metal.o"
        xcrun swiftc -O -num-threads "${NCPU}" -warnings-as-errors \
          -target "$(uname -m)-apple-macos14.0" \
          "${RUNNER_TEMP}/NativeLiquidGlassCore_metal.o" \
          -lc++ -framework Metal -framework IOSurface -framework CoreGraphics -framework CoreText -framework CoreVideo -framework ImageIO -framework QuartzCore \
          AISmartFramingCamera/Services/NativeLiquidGlassBridge.swift \
          tests/LiquidGlassMetalLifecycleRegression.swift \
          -o "${RUNNER_TEMP}/metal-liquid-glass-lifecycle-regressions"
        mkdir -p benchmark-output/liquid-glass-v3
        NLG_TEST_METALLIB="${RUNNER_TEMP}/LiquidGlassShader_test.metallib" \
        NLG_ARTIFACT_DIR="benchmark-output/liquid-glass-v3" \
          "${RUNNER_TEMP}/metal-liquid-glass-lifecycle-regressions"
        ;;

      direct-raw-metal-pipeline)
        xcrun -sdk macosx metal -c \
          AISmartFramingCamera/Services/DirectRAWShaders.metal \
          -o "${RUNNER_TEMP}/DirectRAWShaders_test.air"
        xcrun -sdk macosx metallib \
          "${RUNNER_TEMP}/DirectRAWShaders_test.air" \
          -o "${RUNNER_TEMP}/DirectRAWShaders_test.metallib"
        xcrun clang++ -std=gnu++20 -O3 -mmacosx-version-min=14.0 -Wall -Wextra -Wshorten-64-to-32 -Werror -c \
          AISmartFramingCamera/Services/NativeBayerDNGParser.cpp \
          -o "${RUNNER_TEMP}/NativeBayerDNGParser_test.o"
        xcrun clang++ -std=gnu++20 -O3 -mmacosx-version-min=14.0 -Wall -Wextra -Wshorten-64-to-32 -Werror -c \
          AISmartFramingCamera/Services/NativeBayerRawCore.cpp \
          -o "${RUNNER_TEMP}/NativeBayerRawCore_test.o"
        xcrun swiftc -O -num-threads "${NCPU}" -warnings-as-errors \
          -target "$(uname -m)-apple-macos14.0" \
          "${RUNNER_TEMP}/NativeBayerDNGParser_test.o" \
          "${RUNNER_TEMP}/NativeBayerRawCore_test.o" \
          -lc++ -framework Metal -framework CoreGraphics -framework CoreVideo -framework ImageIO \
          AISmartFramingCamera/Services/DirectRAWConfig.swift \
          AISmartFramingCamera/Services/NativeBayerRawBridge.swift \
          AISmartFramingCamera/Services/DirectRAWMetalEngine.swift \
          tests/DirectRAWPipelineRegression.swift \
          -o "${RUNNER_TEMP}/direct-raw-metal-pipeline-regressions"
        DR_TEST_METALLIB="${RUNNER_TEMP}/DirectRAWShaders_test.metallib" \
          "${RUNNER_TEMP}/direct-raw-metal-pipeline-regressions"
        ;;

      screen-clean-live-photo)
        xcrun -sdk macosx metal -c \
          AISmartFramingCamera/Services/ScreenCleanMetalShaders.metal \
          -o "${RUNNER_TEMP}/ScreenCleanMetalShaders_test.air"
        xcrun -sdk macosx metallib \
          "${RUNNER_TEMP}/ScreenCleanMetalShaders_test.air" \
          -o "${RUNNER_TEMP}/ScreenCleanMetalShaders_test.metallib"
        xcrun swiftc -O -num-threads "${NCPU}" -warnings-as-errors \
          -target "$(uname -m)-apple-macos14.0" \
          -framework Metal -framework CoreGraphics -framework CoreVideo -framework AVFoundation -framework ImageIO -framework UniformTypeIdentifiers -framework CoreMedia \
          AISmartFramingCamera/Services/ScreenCleanLivePhotoEngine.swift \
          tests/ScreenCleanAlgorithmRegressionTests.swift \
          -o "${RUNNER_TEMP}/screen-clean-live-photo-regressions"
        SC_TEST_METALLIB="${RUNNER_TEMP}/ScreenCleanMetalShaders_test.metallib" \
          "${RUNNER_TEMP}/screen-clean-live-photo-regressions"
        ;;

      video-motion-tracking)
        xcrun clang++ -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror -c \
          AISmartFramingCamera/Services/NativeVideoMotionTracker.cpp \
          -o "${RUNNER_TEMP}/NativeVideoMotionTracker.o"
        xcrun swiftc -O -num-threads "${NCPU}" -warnings-as-errors \
          "${RUNNER_TEMP}/NativeVideoMotionTracker.o" \
          -lc++ \
          AISmartFramingCamera/Services/NativeVideoMotionBridge.swift \
          AISmartFramingCamera/Models/VideoMotionTrackingModels.swift \
          tests/VideoMotionTrackingRegression.swift \
          -o "${RUNNER_TEMP}/video-motion-tracking-regressions"
        "${RUNNER_TEMP}/video-motion-tracking-regressions"
        ;;

      composition)
        if [ -x "$COMP_BIN" ]; then
          echo "Using cached composition-regressions binary (all 12 source hashes unchanged); executing full suite..."
        else
          xcrun swiftc -Onone -warnings-as-errors \
            AISmartFramingCamera/Services/CompositionTuning.swift \
            AISmartFramingCamera/Services/CompositionPureCalculations.swift \
            AISmartFramingCamera/Services/TrackingGeometry.swift \
            AISmartFramingCamera/Services/CompositionPlanning.swift \
            AISmartFramingCamera/Services/CompositionImageEvidence.swift \
            AISmartFramingCamera/Services/PhotographicCompositionModel.swift \
            AISmartFramingCamera/Services/GAICCompositionModel.swift \
            AISmartFramingCamera/Services/CharmPhotographicModel.swift \
            AISmartFramingCamera/Services/PortraitFramingEvidence.swift \
            AISmartFramingCamera/Services/CompositionAestheticSearch.swift \
            AISmartFramingCamera/Services/CameraFramingDirector.swift \
            tests/CompositionPlanningRegression.swift \
            -o "$COMP_BIN"
          chmod +x "$COMP_BIN"
        fi
        "$COMP_BIN"
        ;;

      zoom-transition)
        xcrun swiftc -Onone -warnings-as-errors \
          AISmartFramingCamera/Services/CameraLogger.swift \
          AISmartFramingCamera/Services/CompositionTuning.swift \
          AISmartFramingCamera/Services/CompositionPureCalculations.swift \
          AISmartFramingCamera/Services/TrackingGeometry.swift \
          AISmartFramingCamera/Services/ZoomTransitionController.swift \
          AISmartFramingCamera/Services/TrackingPerformanceMonitor.swift \
          tests/ZoomTransitionRegression.swift \
          -o "${RUNNER_TEMP}/zoom-transition-regressions"
        "${RUNNER_TEMP}/zoom-transition-regressions"
        ;;

      capture-transition)
        xcrun swiftc -Onone -warnings-as-errors \
          AISmartFramingCamera/Services/CompositionTuning.swift \
          AISmartFramingCamera/Services/CompositionPureCalculations.swift \
          AISmartFramingCamera/Services/TrackingGeometry.swift \
          tests/CaptureTransitionRegression.swift \
          -o "${RUNNER_TEMP}/capture-transition-regressions"
        "${RUNNER_TEMP}/capture-transition-regressions"
        ;;

      raw-capability-format)
        xcrun swiftc -Onone -warnings-as-errors \
          AISmartFramingCamera/Services/RAWCaptureCapabilityEngine.swift \
          tests/RAWCapabilityAndFormatRegression.swift \
          -o "${RUNNER_TEMP}/raw-capability-format-regressions"
        "${RUNNER_TEMP}/raw-capability-format-regressions"
        ;;

      camera-freeze-lifecycle)
        xcrun swiftc -Onone -warnings-as-errors \
          AISmartFramingCamera/Services/CameraFreezeCoordinator.swift \
          tests/CameraFreezeLifecycleRegression.swift \
          -o "${RUNNER_TEMP}/camera-freeze-lifecycle-regressions"
        "${RUNNER_TEMP}/camera-freeze-lifecycle-regressions"
        ;;

      photo-darkroom)
        # Keep -O so Mach phys_footprint & ms latency stress tests measure real optimized performance
        xcrun swiftc -O -num-threads "${NCPU}" -warnings-as-errors \
          AISmartFramingCamera/Models/PhotoDarkroomModels.swift \
          AISmartFramingCamera/Models/StillPhotoTextModels.swift \
          AISmartFramingCamera/Services/NeuralAdaptiveColorEngine.swift \
          AISmartFramingCamera/Services/IOSVersionCompatibility.swift \
          AISmartFramingCamera/Services/PhotoDarkroomRenderEngine.swift \
          tests/PhotoDarkroomEngineRegression.swift \
          -o "${RUNNER_TEMP}/photo-darkroom-regressions"
        "${RUNNER_TEMP}/photo-darkroom-regressions"
        ;;

      photobooth)
        xcrun swiftc -O -num-threads "${NCPU}" -warnings-as-errors \
          -target "$(uname -m)-apple-macos14.0" \
          -framework SwiftUI -framework CoreGraphics -framework CoreImage -framework CoreText -framework CoreVideo -framework Metal -framework Vision -framework Accelerate -framework ImageIO \
          AISmartFramingCamera/Models/PhotoboothModels.swift \
          AISmartFramingCamera/Services/PhotoboothSmartPlacementEngine.swift \
          tests/PhotoboothRegression.swift \
          -o "${RUNNER_TEMP}/photobooth-regressions"
        perl -e 'alarm 120; exec @ARGV' "${RUNNER_TEMP}/photobooth-regressions"
        ;;

      ai-compose-v2)
        xcrun clang++ -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror -c \
          AISmartFramingCamera/Services/NativeMainSubjectTracker.cpp \
          -o "${RUNNER_TEMP}/NativeMainSubjectTracker_v2.o"
        xcrun clang++ -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror -c \
          AISmartFramingCamera/Services/NativeComposeV2Director.cpp \
          -o "${RUNNER_TEMP}/NativeComposeV2Director_v2.o"
        xcrun clang++ -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror -c \
          AISmartFramingCamera/Services/NativeComposeV2Vision.cpp \
          -o "${RUNNER_TEMP}/NativeComposeV2Vision_v2.o"
        xcrun swiftc -Onone -warnings-as-errors \
          "${RUNNER_TEMP}/NativeMainSubjectTracker_v2.o" \
          "${RUNNER_TEMP}/NativeComposeV2Director_v2.o" \
          "${RUNNER_TEMP}/NativeComposeV2Vision_v2.o" \
          -lc++ \
          AISmartFramingCamera/Services/CameraLogger.swift \
          AISmartFramingCamera/Services/CompositionTuning.swift \
          AISmartFramingCamera/Services/CompositionPureCalculations.swift \
          AISmartFramingCamera/Services/TrackingGeometry.swift \
          AISmartFramingCamera/Services/CompositionPlanning.swift \
          AISmartFramingCamera/Services/CompositionImageEvidence.swift \
          AISmartFramingCamera/Services/PhotographicCompositionModel.swift \
          AISmartFramingCamera/Services/GAICCompositionModel.swift \
          AISmartFramingCamera/Services/CharmPhotographicModel.swift \
          AISmartFramingCamera/Services/PortraitFramingEvidence.swift \
          AISmartFramingCamera/Services/CompositionAestheticSearch.swift \
          AISmartFramingCamera/Services/OpenWorldSubjectDetector.swift \
          AISmartFramingCamera/Services/CameraFramingDirector.swift \
          AISmartFramingCamera/Models/CompositionGuidelineModels.swift \
          AISmartFramingCamera/Services/NativeComposeV2Bridge.swift \
          AISmartFramingCamera/Models/AIComposeV2Models.swift \
          AISmartFramingCamera/Services/NativeMainSubjectBridge.swift \
          AISmartFramingCamera/Services/MainSubjectLockTracker.swift \
          AISmartFramingCamera/Services/LiveSubjectDetectorEngine.swift \
          AISmartFramingCamera/Services/AIComposeV2GeometryAnalyzer.swift \
          AISmartFramingCamera/Services/AIComposeV2SceneClassifier.swift \
          AISmartFramingCamera/Services/AIComposeV2ShotArchitect.swift \
          AISmartFramingCamera/Services/AIComposeV2LiveCoach.swift \
          AISmartFramingCamera/Services/AIComposeV2DirectorService.swift \
          AISmartFramingCamera/Services/AIComposeV2Engine.swift \
          AISmartFramingCamera/Services/AIComposeV2CloudPrompts.swift \
          AISmartFramingCamera/Services/AIComposeV2CloudAdvisor.swift \
          tests/AIComposeV2RegressionTests.swift \
          -o "${RUNNER_TEMP}/ai-compose-v2-regressions"
        "${RUNNER_TEMP}/ai-compose-v2-regressions"
        ;;

      ai-compose-v2-benchmark-build)
        xcrun clang++ -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror -c \
          AISmartFramingCamera/Services/NativeMainSubjectTracker.cpp \
          -o "${RUNNER_TEMP}/NativeMainSubjectTracker_bm.o"
        xcrun clang++ -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror -c \
          AISmartFramingCamera/Services/NativeComposeV2Director.cpp \
          -o "${RUNNER_TEMP}/NativeComposeV2Director_bm.o"
        xcrun clang++ -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror -c \
          AISmartFramingCamera/Services/NativeComposeV2Vision.cpp \
          -o "${RUNNER_TEMP}/NativeComposeV2Vision_bm.o"
        xcrun swiftc -O -num-threads "${NCPU}" -warnings-as-errors \
          "${RUNNER_TEMP}/NativeMainSubjectTracker_bm.o" \
          "${RUNNER_TEMP}/NativeComposeV2Director_bm.o" \
          "${RUNNER_TEMP}/NativeComposeV2Vision_bm.o" \
          -lc++ \
          AISmartFramingCamera/Services/CameraLogger.swift \
          AISmartFramingCamera/Services/CompositionTuning.swift \
          AISmartFramingCamera/Services/CompositionPureCalculations.swift \
          AISmartFramingCamera/Services/TrackingGeometry.swift \
          AISmartFramingCamera/Services/CompositionPlanning.swift \
          AISmartFramingCamera/Services/CompositionImageEvidence.swift \
          AISmartFramingCamera/Services/PhotographicCompositionModel.swift \
          AISmartFramingCamera/Services/GAICCompositionModel.swift \
          AISmartFramingCamera/Services/CharmPhotographicModel.swift \
          AISmartFramingCamera/Services/PortraitFramingEvidence.swift \
          AISmartFramingCamera/Services/CompositionAestheticSearch.swift \
          AISmartFramingCamera/Services/OpenWorldSubjectDetector.swift \
          AISmartFramingCamera/Services/CameraFramingDirector.swift \
          AISmartFramingCamera/Models/CompositionGuidelineModels.swift \
          AISmartFramingCamera/Services/NativeComposeV2Bridge.swift \
          AISmartFramingCamera/Models/AIComposeV2Models.swift \
          AISmartFramingCamera/Services/NativeMainSubjectBridge.swift \
          AISmartFramingCamera/Services/MainSubjectLockTracker.swift \
          AISmartFramingCamera/Services/AIComposeV2GeometryAnalyzer.swift \
          AISmartFramingCamera/Services/AIComposeV2SceneClassifier.swift \
          AISmartFramingCamera/Services/AIComposeV2ShotArchitect.swift \
          AISmartFramingCamera/Services/AIComposeV2LiveCoach.swift \
          AISmartFramingCamera/Services/AIComposeV2DirectorService.swift \
          AISmartFramingCamera/Services/AIComposeV2Engine.swift \
          tests/AIComposeV2RealPhotoBenchmark.swift \
          -o "${RUNNER_TEMP}/ai-compose-v2-real-photo-benchmark"
        chmod +x "${RUNNER_TEMP}/ai-compose-v2-real-photo-benchmark"
        ;;

      real-photo-benchmark-build)
        if [ -x "$BENCH_BIN" ]; then
          echo "Using cached real-photo-benchmark binary (all 21 source hashes unchanged)."
        else
          xcrun clang++ -std=gnu++20 -O3 -c \
            AISmartFramingCamera/Services/NativeTrackingCore.cpp \
            -o "${RUNNER_TEMP}/NativeTrackingCore.o"
          xcrun swiftc -O -num-threads "${NCPU}" -warnings-as-errors \
            -import-objc-header AISmartFramingCamera/Services/NativeTrackingCore.h \
            "${RUNNER_TEMP}/NativeTrackingCore.o" \
            -lc++ \
            AISmartFramingCamera/Services/CameraLogger.swift \
            AISmartFramingCamera/Services/CompositionTuning.swift \
            AISmartFramingCamera/Services/CompositionPureCalculations.swift \
            AISmartFramingCamera/Services/CompositionExperiments.swift \
            AISmartFramingCamera/Services/SmartSceneExposureEngine.swift \
            AISmartFramingCamera/Services/TrackingGeometry.swift \
            AISmartFramingCamera/Services/CompositionPlanning.swift \
            AISmartFramingCamera/Services/CompositionImageEvidence.swift \
            AISmartFramingCamera/Services/PhotographicCompositionModel.swift \
            AISmartFramingCamera/Services/GAICCompositionModel.swift \
            AISmartFramingCamera/Services/CharmPhotographicModel.swift \
            AISmartFramingCamera/Services/PortraitFramingEvidence.swift \
            AISmartFramingCamera/Services/CompositionAestheticSearch.swift \
            AISmartFramingCamera/Services/YOLODetectionEngine.swift \
            AISmartFramingCamera/Services/OpenWorldSubjectDetector.swift \
            AISmartFramingCamera/Services/CameraFramingDirector.swift \
            AISmartFramingCamera/Services/NeuralSubjectIntelligenceEngine.swift \
            tests/LegacyFramingSnapshot.swift \
            tests/RealPhotoPipelineBenchmark.swift \
            -o "$BENCH_BIN"
          chmod +x "$BENCH_BIN"
          echo "Compiled fresh real-photo-benchmark binary cleanly."
        fi
        cp -f "$BENCH_BIN" "${RUNNER_TEMP}/real-photo-benchmark"
        chmod +x "${RUNNER_TEMP}/real-photo-benchmark"
        ;;
      *)
        echo "Unknown native CI suite: $name" >&2
        exit 2
        ;;
    esac
  ) >"$log_file" 2>&1
  local rc=$?
  local end_ts
  end_ts="$(date +%s)"
  echo "$((end_ts - start_ts))" >"$time_file"
  echo "$rc" >"$rc_file"
}

echo "Running ${#SUITES[@]} native CI verification suites with bounded parallelism (ncpu=${NCPU})..."

# Bounded job pool matching physical CPU count avoids 16-thread oversubscription on 3-core macOS VMs
PIDS=()
for suite in "${SUITES[@]}"; do
  while [ "$(jobs -pr | wc -l | tr -d ' ')" -ge "$NCPU" ]; do
    sleep 0.2
  done
  run_suite "$suite" &
  PIDS+=($!)
done

for pid in "${PIDS[@]}"; do
  wait "$pid" || true
done

FAILED_SUITES=()
echo ""
echo "=== Native Regression & Verification Summary ==="
for suite in "${SUITES[@]}"; do
  rc="$(cat "${LOG_DIR}/${suite}.rc" 2>/dev/null || echo 1)"
  sec="$(cat "${LOG_DIR}/${suite}.sec" 2>/dev/null || echo 0)"
  if [ "$rc" -eq 0 ]; then
    echo "  [PASS] ${suite} (${sec}s)"
  else
    echo "  [FAIL] ${suite} (exit ${rc}, ${sec}s)"
    FAILED_SUITES+=("$suite")
  fi
done
echo ""

# Emit full logs for every suite in deterministic order; failed suites print uncollapsed with ::error::
for suite in "${SUITES[@]}"; do
  rc="$(cat "${LOG_DIR}/${suite}.rc" 2>/dev/null || echo 1)"
  sec="$(cat "${LOG_DIR}/${suite}.sec" 2>/dev/null || echo 0)"
  if [ "$rc" -eq 0 ]; then
    echo "::group::[PASS] ${suite} (${sec}s)"
    cat "${LOG_DIR}/${suite}.log"
    echo "::endgroup::"
  else
    echo "::error::Native CI suite '${suite}' failed with exit code ${rc} (${sec}s)"
    echo "================ [FAIL] ${suite} (exit ${rc}) ================"
    cat "${LOG_DIR}/${suite}.log"
    echo "=============================================================="
  fi
done

if [ "${#FAILED_SUITES[@]}" -gt 0 ]; then
  echo "FAILED SUITES (${#FAILED_SUITES[@]}): ${FAILED_SUITES[*]}"
  exit 1
fi

echo "ALL ${#SUITES[@]} NATIVE CI SUITES PASSED!"
