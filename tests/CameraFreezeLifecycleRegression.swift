import Foundation

@main
enum CameraFreezeLifecycleRegression {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static func require(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw Failure(description: message)
        }
    }

    static func main() throws {
        // =====================================================================
        // T1: Quick Control Center / Notification Center Peek (< 2.2s)
        // =====================================================================
        do {
            var sm = CameraFreezeStateMachine()
            let d1 = sm.setReason(.sceneInactive, active: true, now: 10.0)
            try require(d1.currentTier == .softFreeze, "T1: quick inactive must enter softFreeze")
            try require(!d1.shouldSuspendHardwareSession, "T1: quick inactive must NOT stop AVCaptureSession immediately")
            try require(d1.shouldSuppressCameraTelemetry && d1.shouldPauseMetalAndAnalyzers, "T1: softFreeze must suppress telemetry & Metal")
            try require(!d1.shouldCancelAISession, "T1: brief Control Center peek should preserve active AI session")
            try require(abs((d1.nextEscalationDelay ?? 0) - 2.20) < 1e-4, "T1: expected 2.20s escalation delay")

            let d2 = sm.setReason(.sceneInactive, active: false, now: 11.1)
            try require(d2.currentTier == .active, "T1: returning from quick peek must restore active")
            try require(!d2.shouldResumeHardwareSession, "T1: hardware stayed warm -> 0ms resume without cold restart")
            try require(!d2.isHardwareSessionSuspended, "T1: hardware session must remain unsuspended")
            print("[T1] Quick Control Center Peek (<2.2s): 0ms warm resume PASS")
        }

        // =====================================================================
        // T2: Extended Control Center / Notification Center (>= 2.2s) -> DeepFreeze
        // =====================================================================
        do {
            var sm = CameraFreezeStateMachine()
            _ = sm.setReason(.sceneInactive, active: true, now: 20.0)
            let dEarly = sm.handleEscalationTimerFired(now: 21.5)
            try require(dEarly.currentTier == .softFreeze && !dEarly.shouldSuspendHardwareSession, "T2: must not escalate before 2.2s")

            let dDeep = sm.handleEscalationTimerFired(now: 22.2)
            try require(dDeep.currentTier == .deepFreeze, "T2: inactive >= 2.2s must escalate to deepFreeze")
            try require(dDeep.shouldSuspendHardwareSession && dDeep.isHardwareSessionSuspended, "T2: deepFreeze must stop hardware session")
            try require(dDeep.shouldSuspendMotionAndTracking && dDeep.shouldCancelAISession, "T2: deepFreeze must stop CoreMotion 200Hz & AI")
            try require(dDeep.cacheFlushScope == .cameraAndPhotoEditor, "T2: unexpected flush scope \(dDeep.cacheFlushScope)")

            let dWake = sm.setReason(.sceneInactive, active: false, now: 35.0)
            try require(dWake.currentTier == .active && dWake.shouldResumeHardwareSession, "T2: wakeup from deepFreeze must resume hardware")
            print("[T2] Extended Control Center (>=2.2s): DeepFreeze -> Clean Wake PASS")
        }

        // =====================================================================
        // T3: Control Center Pulled Down WHILE RECORDING VIDEO (Must NEVER Stop!)
        // =====================================================================
        do {
            var sm = CameraFreezeStateMachine()
            _ = sm.setActiveWork([.recordingVideo], now: 40.0)
            let dInact = sm.setReason(.sceneInactive, active: true, now: 40.5)
            try require(dInact.currentTier == .softFreeze, "T3: inactive while recording enters softFreeze")
            try require(!dInact.mustStopRecording, "T3: Control Center pull-down MUST NOT stop video recording")
            try require(!dInact.shouldSuspendHardwareSession, "T3: Control Center pull-down MUST NOT stop AVCaptureSession")
            try require(dInact.keepHorizonGyroRunning, "T3: Horizon Lock gyro must stay active while recording during inactive")
            try require(!dInact.shouldShowFrozenVeil, "T3: must not cover live recording preview during Control Center peek")
            try require(dInact.nextEscalationDelay == nil, "T3: must not schedule DeepFreeze escalation while recording")

            // Even 60s later while still recording & Notification Center open
            let dLong = sm.handleEscalationTimerFired(now: 100.5)
            try require(dLong.currentTier == .softFreeze && !dLong.isHardwareSessionSuspended && !dLong.mustStopRecording, "T3: long inactive while recording must keep recording alive")

            // True backgrounding MUST finalize recording safely & enter DeepFreeze
            let dBg = sm.setReason(.appBackground, active: true, now: 105.0)
            try require(dBg.currentTier == .deepFreeze && dBg.mustStopRecording && dBg.shouldSuspendHardwareSession, "T3: true appBackground must safely stop recording & hardware")
            try require(dBg.cacheFlushScope == .allIncludingEditors, "T3: background must flush all caches")
            print("[T3] Control Center During 4K60 Recording Protection + Safe Background Finalize PASS")
        }

        // =====================================================================
        // T4: Control Center / Cover Mid-Photo or UltraSharp Capture Guard
        // =====================================================================
        do {
            var sm = CameraFreezeStateMachine()
            _ = sm.setActiveWork([.capturingPhoto], now: 120.0)
            let dInact = sm.setReason(.sceneInactive, active: true, now: 120.1)
            try require(dInact.currentTier == .softFreeze && dInact.nextEscalationDelay == nil && !dInact.shouldSuspendHardwareSession, "T4: must not kill hardware mid-photo capture")

            let dGal = sm.setReason(.gallery, active: true, now: 120.2)
            try require(dGal.currentTier == .softFreeze && !dGal.shouldSuspendHardwareSession, "T4: must defer deepFreeze until capture completes")

            // Capture completes while gallery is still open (>0.30s already elapsed since gallery opened!)
            let dDone = sm.setActiveWork([], now: 120.6)
            try require(dDone.currentTier == .deepFreeze && dDone.shouldSuspendHardwareSession, "T4: once capture ends, deferred gallery deepFreeze must engage")
            print("[T4] Mid-Capture / UltraSharp Protection & Deferred DeepFreeze PASS")
        }

        // =====================================================================
        // T5: Background -> Unlock/Active WHILE GALLERY/VIDEO EDITOR IS OPEN (Fixes Bug #3!)
        // =====================================================================
        do {
            var sm = CameraFreezeStateMachine()
            let dOpen = sm.setReason(.gallery, active: true, now: 200.0)
            try require(dOpen.currentTier == .softFreeze && abs((dOpen.nextEscalationDelay ?? 0) - 0.30) < 1e-4, "T5: gallery debounce expected 0.30s")

            let dDeep = sm.handleEscalationTimerFired(now: 200.31)
            try require(dDeep.currentTier == .deepFreeze && dDeep.shouldSuspendHardwareSession, "T5: gallery must reach deepFreeze")
            try require(dDeep.cacheFlushScope == .cameraOnly, "T5: gallery must preserve darkroom/gallery caches")

            let dBg = sm.setReason(.appBackground, active: true, now: 205.0)
            try require(dBg.currentTier == .deepFreeze && !dBg.shouldSuspendHardwareSession, "T5: already suspended")
            try require(dBg.cacheFlushScope == .allIncludingEditors, "T5: entering background flushes editor caches once")

            let dBgDup = sm.evaluate(now: 206.0)
            try require(dBgDup.cacheFlushScope == .none, "T5: must not re-flush editor caches repeatedly in background")

            // Return from lockscreen: background -> inactive -> active while Gallery STILL OPEN!
            _ = sm.setReason(.appBackground, active: false, now: 220.0)
            let dPeek = sm.setReason(.sceneInactive, active: true, now: 220.0)
            try require(dPeek.currentTier == .deepFreeze && !dPeek.shouldResumeHardwareSession, "T5: lockscreen peek behind gallery must not wake hardware")

            let dAct = sm.setReason(.sceneInactive, active: false, now: 220.4)
            try require(dAct.currentTier == .deepFreeze && !dAct.shouldResumeHardwareSession && dAct.isHardwareSessionSuspended, "T5: returning to active behind open Gallery MUST NEVER restart AVCaptureSession!")

            let dClose = sm.setReason(.gallery, active: false, now: 230.0)
            try require(dClose.currentTier == .active && dClose.shouldResumeHardwareSession && !dClose.isHardwareSessionSuspended, "T5: closing Gallery must cleanly resume hardware once")
            print("[T5] Background->Active Behind Open Gallery/Editor (Zero Rogue Wakeup) PASS")
        }

        // =====================================================================
        // T6: Rapid Open/Close Sheet Bounce (< 0.30s) -> Zero Cold-Start Thrash
        // =====================================================================
        do {
            var sm = CameraFreezeStateMachine()
            let d1 = sm.setReason(.settings, active: true, now: 300.0)
            try require(d1.currentTier == .softFreeze && !d1.shouldSuspendHardwareSession, "T6: rapid open stays softFreeze")
            let d2 = sm.setReason(.settings, active: false, now: 300.18)
            try require(d2.currentTier == .active && !d2.shouldResumeHardwareSession, "T6: rapid dismiss wakes in 0ms without stop/start thrash")
            let dStale = sm.handleEscalationTimerFired(now: 300.35)
            try require(dStale.currentTier == .active && !dStale.shouldSuspendHardwareSession, "T6: stale timer must not freeze active viewfinder")
            print("[T6] Rapid <0.30s Open/Close Bounce Debounce PASS")
        }

        // =====================================================================
        // T7: Nested Navigation (Gallery -> PhotoDetail -> Gallery -> Close)
        // =====================================================================
        do {
            var sm = CameraFreezeStateMachine()
            var suspends = 0, resumes = 0
            func track(_ d: CameraFreezeDecision) {
                if d.shouldSuspendHardwareSession { suspends += 1 }
                if d.shouldResumeHardwareSession { resumes += 1 }
            }
            track(sm.setReason(.gallery, active: true, now: 400.0))
            track(sm.handleEscalationTimerFired(now: 400.35))
            track(sm.setReason(.photoDetail, active: true, now: 402.0))
            track(sm.setReason(.qrDetail, active: true, now: 403.0))
            track(sm.setReason(.qrDetail, active: false, now: 404.0))
            track(sm.setReason(.photoDetail, active: false, now: 405.0))
            try require(sm.currentTier == .deepFreeze && suspends == 1 && resumes == 0, "T7: nested transitions must keep hardware steadily suspended")
            track(sm.setReason(.gallery, active: false, now: 408.0))
            try require(sm.currentTier == .active && suspends == 1 && resumes == 1, "T7: exact 1 suspend & 1 resume across full nested chain")
            print("[T7] Nested Gallery->Photo->QR->Gallery->Close (1 suspend / 1 resume) PASS")
        }

        // =====================================================================
        // T8: Partial Quick Sheets (Stay SoftFreeze for Instant 0ms Resume)
        // =====================================================================
        do {
            var sm = CameraFreezeStateMachine()
            for sheet: CameraFreezeReason in [.qrDetail, .qrMultiList, .compositionPreview, .compositionRule, .masterWatermarkConfig] {
                let dOpen = sm.setReason(sheet, active: true, now: 500.0)
                try require(dOpen.currentTier == .softFreeze && !dOpen.shouldSuspendHardwareSession && dOpen.nextEscalationDelay == nil, "T8: \(sheet.debugSummary) must stay softFreeze")
                let dLate = sm.handleEscalationTimerFired(now: 560.0)
                try require(dLate.currentTier == .softFreeze && !dLate.isHardwareSessionSuspended, "T8: partial sheet must not escalate")
                let dClose = sm.setReason(sheet, active: false, now: 561.0)
                try require(dClose.currentTier == .active && !dClose.shouldResumeHardwareSession, "T8: partial sheet must wake in 0ms")
            }
            print("[T8] All 5 Partial Quick Sheets SoftFreeze & 0ms Wake PASS")
        }

        // =====================================================================
        // T9: Context-Aware Cache Flush Scope (Protect Active Editor Caches!)
        // =====================================================================
        do {
            var smPhoto = CameraFreezeStateMachine()
            _ = smPhoto.setReason(.photoDetail, active: true, now: 0.0)
            let dPhoto = smPhoto.handleEscalationTimerFired(now: 0.35)
            try require(dPhoto.cacheFlushScope == .cameraOnly, "T9: photoDetail must use .cameraOnly")

            var smBooth = CameraFreezeStateMachine()
            _ = smBooth.setReason(.photoboothEditor, active: true, now: 0.0)
            let dBooth = smBooth.handleEscalationTimerFired(now: 0.35)
            try require(dBooth.cacheFlushScope == .cameraOnly, "T9: photoboothEditor must use .cameraOnly")

            var smVideo = CameraFreezeStateMachine()
            _ = smVideo.setReason(.videoPreview, active: true, now: 0.0)
            let dVideo = smVideo.handleEscalationTimerFired(now: 0.35)
            try require(dVideo.cacheFlushScope == .cameraAndPhotoEditor, "T9: videoPreview should reclaim photo darkroom too")
            print("[T9] Context-Aware Cache Flush Scopes PASS")
        }

        // =====================================================================
        // T10: Permission Gate Immediate DeepFreeze & Clean Recovery
        // =====================================================================
        do {
            var sm = CameraFreezeStateMachine()
            let dGate = sm.setReason(.permissionGate, active: true, now: 0.0)
            try require(dGate.currentTier == .deepFreeze && dGate.shouldSuspendHardwareSession, "T10: permissionGate must enter immediate deepFreeze")
            let dClear = sm.setReason(.permissionGate, active: false, now: 2.0)
            try require(dClear.currentTier == .active && dClear.shouldResumeHardwareSession, "T10: clearing permissionGate resumes cleanly")
            print("[T10] Permission Gate Immediate DeepFreeze PASS")
        }

        // =====================================================================
        // T11 & T12: 50-Cycle Randomized Deterministic Stress Test + Monotonic Epochs
        // =====================================================================
        do {
            var sm = CameraFreezeStateMachine()
            var t: TimeInterval = 1000.0
            var lastEpoch: UInt64 = 0
            var totalSuspends = 0
            var totalResumes = 0

            func step(_ d: CameraFreezeDecision) throws {
                if d.tierChanged || d.shouldSuspendHardwareSession || d.shouldResumeHardwareSession {
                    try require(d.epoch > lastEpoch, "T11: epoch must strictly increase on transitions (\(d.epoch) vs \(lastEpoch))")
                    lastEpoch = d.epoch
                }
                if d.shouldSuspendHardwareSession { totalSuspends += 1 }
                if d.shouldResumeHardwareSession { totalResumes += 1 }
            }

            for cycle in 1...50 {
                switch cycle % 5 {
                case 0:
                    // Quick Control Center peek
                    try step(sm.setReason(.sceneInactive, active: true, now: t)); t += 0.9
                    try step(sm.setReason(.sceneInactive, active: false, now: t)); t += 0.5
                case 1:
                    // Gallery full deep freeze + background + unlock + close
                    try step(sm.setReason(.gallery, active: true, now: t)); t += 0.35
                    try step(sm.handleEscalationTimerFired(now: t)); t += 1.0
                    try step(sm.setReason(.appBackground, active: true, now: t)); t += 2.0
                    try step(sm.setReason(.appBackground, active: false, now: t)); t += 0.5
                    try step(sm.setReason(.gallery, active: false, now: t)); t += 0.5
                case 2:
                    // Control Center while recording video (must never suspend!)
                    try step(sm.setActiveWork([.recordingVideo], now: t)); t += 0.2
                    try step(sm.setReason(.sceneInactive, active: true, now: t)); t += 4.0
                    try step(sm.handleEscalationTimerFired(now: t))
                    try require(!sm.isHardwareSessionSuspended, "T12: cycle \(cycle) suspended recording during inactive!")
                    try step(sm.setReason(.sceneInactive, active: false, now: t)); t += 0.2
                    try step(sm.setActiveWork([], now: t)); t += 0.4
                case 3:
                    // Rapid <0.30s Settings bounce
                    try step(sm.setReason(.settings, active: true, now: t)); t += 0.12
                    try step(sm.setReason(.settings, active: false, now: t)); t += 0.4
                default:
                    // Extended inactive (>2.2s) -> DeepFreeze -> active
                    try step(sm.setReason(.sceneInactive, active: true, now: t)); t += 2.5
                    try step(sm.handleEscalationTimerFired(now: t)); t += 1.0
                    try step(sm.setReason(.sceneInactive, active: false, now: t)); t += 0.5
                }
            }
            try require(sm.currentTier == .active && !sm.isHardwareSessionSuspended, "T12: must finish active")
            try require(totalSuspends == totalResumes && totalSuspends == 20, "T12: exact suspend/resume parity failed (\(totalSuspends) vs \(totalResumes))")
            print("[T11-T12] 50-Cycle Stress Bounce & Monotonic Epochs (suspends=\(totalSuspends) resumes=\(totalResumes) epoch=\(lastEpoch)) PASS")
        }

        print("=== ALL 12 CAMERA FREEZE LIFECYCLE REGRESSIONS PASSED ===")
    }
}
