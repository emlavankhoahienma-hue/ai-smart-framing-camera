//
//  DirectRAWConfigStore.swift
//  AISmartFramingCamera
//
//  Persistent XML Config & .cube LUT Manager for Direct RAW.
//  - Default state: `isEnabled == false` -> 0 RAM, 0 Metal allocations, 0 impact on standard camera flow.
//  - Stores user configs as standard `.xml` files in `Documents/DirectRAWConfigs/` for seamless sharing,
//    editing, Files import/export, and AirDrop/Zalo/Telegram exchange (LMC 8.4 workflow).
//

import Foundation
import Combine

@MainActor
public final class DirectRAWConfigStore: ObservableObject {
    public static let shared = DirectRAWConfigStore()

    public static let enabledDefaultsKey = "align_direct_raw_enabled"
    public static let activeConfigIDDefaultsKey = "align_direct_raw_active_config_id"

    @Published public private(set) var builtInConfigs: [DirectRAWConfig] = DirectRAWConfig.builtInPresets
    @Published public private(set) var customConfigs: [DirectRAWConfig] = []
    @Published public private(set) var activeConfigID: String
    @Published public private(set) var availableLUTFiles: [String] = []
    /// Live working tweaks when adjusting an immutable built-in preset (applies immediately on the next capture
    /// without forcing the user to tap Save first; user can commit to a custom XML file or revert anytime).
    @Published public private(set) var liveBuiltInDraft: DirectRAWConfig? = nil

    private var pendingAutoSaveWorkItem: DispatchWorkItem?

    public var allConfigs: [DirectRAWConfig] {
        builtInConfigs + customConfigs
    }

    public var activeConfig: DirectRAWConfig {
        if let draft = liveBuiltInDraft, draft.id == activeConfigID {
            return draft
        }
        if let found = allConfigs.first(where: { $0.id == activeConfigID }) {
            return found
        }
        return DirectRAWConfig.daylightCrisp
    }

    public var hasUnsavedBuiltInTweaks: Bool {
        guard let draft = liveBuiltInDraft,
              draft.id == activeConfigID,
              let base = builtInConfigs.first(where: { $0.id == activeConfigID }) else {
            return false
        }
        return draft != base
    }

    private let fileManager = FileManager.default
    private let configsDirectoryURL: URL
    private let lutsDirectoryURL: URL

    public init(baseDirectoryURL: URL? = nil) {
        let base = baseDirectoryURL ?? (FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory)
        self.configsDirectoryURL = base.appendingPathComponent("DirectRAWConfigs", isDirectory: true)
        self.lutsDirectoryURL = configsDirectoryURL.appendingPathComponent("LUTs", isDirectory: true)

        let savedID = UserDefaults.standard.string(forKey: Self.activeConfigIDDefaultsKey)
            ?? DirectRAWConfig.daylightCrisp.id
        self.activeConfigID = savedID

        reloadFromDisk()
        if !allConfigs.contains(where: { $0.id == activeConfigID }) {
            activeConfigID = DirectRAWConfig.daylightCrisp.id
            UserDefaults.standard.set(activeConfigID, forKey: Self.activeConfigIDDefaultsKey)
        }
    }

    private func ensureDirectoriesExist() {
        try? fileManager.createDirectory(at: configsDirectoryURL, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: lutsDirectoryURL, withIntermediateDirectories: true)
    }

    public func reloadFromDisk() {
        ensureDirectoriesExist()

        var loaded: [DirectRAWConfig] = []
        if let items = try? fileManager.contentsOfDirectory(at: configsDirectoryURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for url in items where url.pathExtension.lowercased() == "xml" {
                if let data = try? Data(contentsOf: url),
                   var cfg = try? DirectRAWConfigXMLCodec.decode(from: data, forceCustomID: false) {
                    cfg.isBuiltIn = false
                    if cfg.id.hasPrefix("builtin.") {
                        cfg.id = "custom.\(url.deletingPathExtension().lastPathComponent)"
                    }
                    loaded.append(cfg)
                }
            }
        }
        customConfigs = loaded.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        var luts: [String] = []
        if let lutItems = try? fileManager.contentsOfDirectory(at: lutsDirectoryURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for url in lutItems where url.pathExtension.lowercased() == "cube" {
                luts.append(url.lastPathComponent)
            }
        }
        availableLUTFiles = luts.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    public func selectConfig(id: String) {
        guard allConfigs.contains(where: { $0.id == id }) else { return }
        if activeConfigID != id {
            liveBuiltInDraft = nil
        }
        activeConfigID = id
        UserDefaults.standard.set(id, forKey: Self.activeConfigIDDefaultsKey)
    }

    /// Applies slider/toggle edits live so the very next photo uses the exact updated parameters.
    /// - Custom XML configs: updated immediately in memory + debounced atomic write to disk.
    /// - Built-in presets: kept as an instant live draft overlay (never overwrites the built-in template).
    public func applyLiveEdit(_ edited: DirectRAWConfig) {
        var target = edited
        target.clampAll()

        if target.isBuiltIn || target.id.hasPrefix("builtin.") {
            if let base = builtInConfigs.first(where: { $0.id == target.id }), base == target {
                liveBuiltInDraft = nil
            } else {
                liveBuiltInDraft = target
            }
            return
        }

        liveBuiltInDraft = nil
        if let idx = customConfigs.firstIndex(where: { $0.id == target.id }) {
            customConfigs[idx] = target
        }
        scheduleCustomAutoSave(target)
    }

    public func discardLiveBuiltInDraft() {
        liveBuiltInDraft = nil
    }

    @discardableResult
    public func renameCustomConfig(id: String, newName: String) -> DirectRAWConfig? {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = customConfigs.firstIndex(where: { $0.id == id }) else { return nil }
        var updated = customConfigs[idx]
        updated.name = String(trimmed.prefix(64))
        return saveEditedConfig(updated)
    }

    private func scheduleCustomAutoSave(_ config: DirectRAWConfig) {
        pendingAutoSaveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.ensureDirectoriesExist()
            let fileURL = self.xmlFileURL(forID: config.id)
            let data = DirectRAWConfigXMLCodec.encodeToData(config)
            try? data.write(to: fileURL, options: [.atomic])
        }
        pendingAutoSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: work)
    }

    /// Saves edits to the active config. If editing an immutable built-in preset, automatically forks it into
    /// a custom XML file (`"<Preset> (Tùy chỉnh)"`) so built-in references always stay clean and restorable.
    @discardableResult
    public func saveEditedConfig(_ edited: DirectRAWConfig) -> DirectRAWConfig {
        pendingAutoSaveWorkItem?.cancel()
        ensureDirectoriesExist()
        var target = edited
        target.clampAll()

        if target.isBuiltIn || target.id.hasPrefix("builtin.") {
            target.id = "custom.\(UUID().uuidString.lowercased())"
            target.isBuiltIn = false
            if !target.name.contains("Tùy chỉnh") {
                target.name = String("\(target.name) (Tùy chỉnh)".prefix(64))
            }
            target.author = "Người dùng"
        }

        let fileURL = xmlFileURL(forID: target.id)
        let data = DirectRAWConfigXMLCodec.encodeToData(target)
        try? data.write(to: fileURL, options: [.atomic])

        if let idx = customConfigs.firstIndex(where: { $0.id == target.id }) {
            customConfigs[idx] = target
        } else {
            customConfigs.append(target)
            customConfigs.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        liveBuiltInDraft = nil
        selectConfig(id: target.id)
        return target
    }

    @discardableResult
    public func duplicateConfig(_ source: DirectRAWConfig, newName: String? = nil) -> DirectRAWConfig {
        var copy = source
        copy.id = "custom.\(UUID().uuidString.lowercased())"
        copy.isBuiltIn = false
        let baseName = newName?.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.name = (baseName?.isEmpty == false) ? baseName! : "\(source.name) (Bản sao)"
        return saveEditedConfig(copy)
    }

    public func deleteCustomConfig(id: String) {
        guard let idx = customConfigs.firstIndex(where: { $0.id == id }) else { return }
        customConfigs.remove(at: idx)
        try? fileManager.removeItem(at: xmlFileURL(forID: id))
        if activeConfigID == id {
            selectConfig(id: DirectRAWConfig.daylightCrisp.id)
        }
    }

    public func importXMLFile(from url: URL) throws -> DirectRAWConfig {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        var parsed = try DirectRAWConfigXMLCodec.decode(from: data, forceCustomID: true)
        if parsed.name == "Ban ngày sắc nét" || parsed.name == "Cấu hình RAW" {
            let stem = url.deletingPathExtension().lastPathComponent
            if !stem.isEmpty { parsed.name = String(stem.prefix(64)) }
        }
        return saveEditedConfig(parsed)
    }

    public func exportTemporaryXMLFile(for config: DirectRAWConfig) -> URL? {
        let safeStem = Self.sanitizedFilename(config.name)
        let tempDir = fileManager.temporaryDirectory.appendingPathComponent("DirectRAWExports", isDirectory: true)
        try? fileManager.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let outURL = tempDir.appendingPathComponent("\(safeStem).xml")
        let data = DirectRAWConfigXMLCodec.encodeToData(config)
        do {
            try data.write(to: outURL, options: [.atomic])
            return outURL
        } catch {
            return nil
        }
    }

    public func importCubeLUTFile(from url: URL) throws -> String {
        ensureDirectoriesExist()
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let fileName = Self.sanitizedFilename(url.deletingPathExtension().lastPathComponent) + ".cube"
        let dstURL = lutsDirectoryURL.appendingPathComponent(fileName)
        let data = try Data(contentsOf: url)
        try data.write(to: dstURL, options: [.atomic])
        reloadFromDisk()
        return fileName
    }

    public func resolveLUTURL(fileName: String) -> URL? {
        let clean = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let candidate = lutsDirectoryURL.appendingPathComponent((clean as NSString).lastPathComponent)
        return fileManager.fileExists(atPath: candidate.path) ? candidate : nil
    }

    private func xmlFileURL(forID id: String) -> URL {
        let safeID = Self.sanitizedFilename(id)
        return configsDirectoryURL.appendingPathComponent("\(safeID).xml")
    }

    public static func sanitizedFilename(_ raw: String) -> String {
        let folded = raw.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        var out = ""
        for scalar in folded.unicodeScalars {
            if allowed.contains(scalar) {
                out.unicodeScalars.append(scalar)
            } else if scalar == " " || scalar == "." {
                if !out.hasSuffix("_") { out.append("_") }
            }
        }
        let trimmed = out.trimmingCharacters(in: CharacterSet(charactersIn: "_-"))
        return trimmed.isEmpty ? "DirectRAW_Config" : String(trimmed.prefix(48))
    }
}
