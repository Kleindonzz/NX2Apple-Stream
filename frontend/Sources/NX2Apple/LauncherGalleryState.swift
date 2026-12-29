import Foundation

/// What the state gallery opens the launcher with (DesignGallery): the default is a player's launch.
struct LauncherGalleryState {
    var profileHelpOpen = false
    var resignNote: String?
    var buildLogOpen = false
    var signatureExpiry: [UUID: Date] = [:]
}
