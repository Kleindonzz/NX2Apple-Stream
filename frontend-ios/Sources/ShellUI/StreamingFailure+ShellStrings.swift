import Foundation
import MoonlightCore

extension StreamingFailure {
    /// The failure copy in the shell's language. The catalog is keyed by the English
    /// sentence (`message`), generated from the `ios.ui.streamingFailed*` lines of
    /// `frontend/l10n/*.json` by `tools/l10n_shell_catalogs.py`, so the lookup goes
    /// through `ShellStrings`, the shell's own API. The Mac launcher's `L10n` table
    /// is a package-internal type of the Mac frontend and is not visible here.
    /// A reason with no catalog entry (`.other`) stays as it is, in English.
    public func localizedMessage(bundle: Bundle = ShellStrings.bundle) -> String {
        ShellStrings.setting(message, bundle: bundle)
    }
}
