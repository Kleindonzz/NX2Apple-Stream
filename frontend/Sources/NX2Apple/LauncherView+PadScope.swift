import SwiftUI

/// The controller scope of the launcher window. A move out of LauncherView.swift (SourceSizeTests), the state stays in LauncherView.
extension LauncherView {
    func openKeysSettingsFromDiagnostics() {
        skippedItemsOpen = false
        page = .settings
        settingsCategory = .tools
    }

    /// The scope a controller acts in when no menu is open: the innermost sheet, else the window.
    var currentPadScope: String {
        dropdowns.custom != nil ? "engineDropdown" : stores.seedCompression.phase != nil ? "seedCompress" : (devices.shellCopy != nil || devices.shellWaiting) ? "shellCopy" : updates.showUpdateSheet ? "update" : updates.uninstallPlan != nil ? "uninstall" : mngMigration.isActive ? "mngmigration" : cloudGate.isActive ? "cloudsave" : selectingGames ? "batch" : controllerSheet ? "console.controllers" : controllerMappingOpen ? "controls" : batchRefreshOpen ? "batchRefresh" : missingImgGuideFor != nil ? "imgGuide" : rebuildSheetGame != nil ? "rebuildMode" : artworkEditor != nil ? "artwork" : savesFor != nil ? "saves" : cheatsFor != nil ? "cheats" : amiiboFor != nil ? "amiibo" : freeSpaceFor != nil ? "free" : stores.buildFiles.confirming != nil ? "buildfiles" : deleting != nil ? "delete" : removing != nil ? "remove" : skippedItemsOpen ? "skipped" : activityLogOpen ? "activity" : supportedGames != nil ? "supported" : renaming != nil ? "rename" : optionsFor != nil ? "launch" : controlsOpen ? "controls" : "main"
    }
}
