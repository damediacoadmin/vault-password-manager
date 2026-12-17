#if os(macOS)
import AppKit

/// Copies secrets on the Mac (Vault app and its AutoFill extension) the safe way:
/// - current host only: not sent to your other Apple devices through Universal Clipboard
/// - marked concealed (org.nspasteboard.ConcealedType), so clipboard managers skip it
/// - cleared after 60 seconds if nothing else was copied since
/// The AutoFill extension quits right after it copies, so it also signals the Vault app, which
/// does the clearing when it is running.
enum Clipboard {
    static var clearAfter: TimeInterval = 60
    static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    static let signal = TestMode.isOn ? "com.damediaco.vault.clipboard.test" : "com.damediaco.vault.clipboard"

    /// The general clipboard; a private one in test mode so tests never touch yours.
    static var board: NSPasteboard {
        #if DEBUG
        if TestMode.isOn { return NSPasteboard(name: NSPasteboard.Name("com.damediaco.vault.test.clipboard")) }
        #endif
        return .general
    }

    static func copy(_ s: String) {
        let pb = board
        pb.prepareForNewContents(with: .currentHostOnly)
        pb.setString(s, forType: .string)
        pb.setString("", forType: concealed)
        clearLater(pb.changeCount)
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(signal as CFString), nil, nil, true)
    }

    /// Clears the clipboard after `clearAfter` seconds if it still holds what Vault put there.
    static func clearLater(_ change: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + clearAfter) {
            let pb = board
            if pb.changeCount == change && pb.types?.contains(concealed) == true { pb.clearContents() }
        }
    }

    private final class Token {}
    private static let token = Token()
    /// In the Vault app: also clears what the AutoFill extension copied.
    static func watch() {
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(token).toOpaque(),
                                        { _, _, _, _, _ in DispatchQueue.main.async { Clipboard.clearLater(Clipboard.board.changeCount) } },
                                        signal as CFString, nil, .deliverImmediately)
    }
}
#endif
