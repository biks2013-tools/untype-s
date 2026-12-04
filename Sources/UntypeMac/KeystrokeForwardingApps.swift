import Foundation

/// Apps that pass the keyboard on to another computer: virtual machines and
/// remote desktops. They forward which physical key was pressed and drop the
/// text a synthetic key event carries, so untype's Unicode keystrokes arrive
/// as the same key over and over ("aaa…" or "ααα…"). Only real keys
/// (Command-V, Backspace, Return) and the shared clipboard reach the other
/// side, so text goes to these apps by pasting, never by typing.
public enum KeystrokeForwardingApps {
    /// The value logged as `target_kind` for these apps.
    public static let targetKind = "keystroke-forwarding"

    public static func contains(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else {
            return false
        }
        let normalized = bundleIdentifier.lowercased()
        let exact: Set<String> = [
            "com.vmware.fusion",
            "com.vmware.horizon",
            "com.utmapp.utm",
            "com.microsoft.rdc.macos",
            "com.microsoft.rdc.mac",
            "com.citrix.receiver.icaviewer.mac",
            "com.apple.screensharing",
            "com.realvnc.vncviewer",
            "com.teamviewer.teamviewer",
            "com.philandro.anydesk",
            "com.jumpdesktop.jump-desktop",
            "com.microsoft.windowsapp"
        ]
        if exact.contains(normalized) {
            return true
        }
        return normalized.hasPrefix("com.parallels.")
            || normalized.hasPrefix("org.virtualbox.")
            || normalized.hasPrefix("com.utmapp.")
    }
}
