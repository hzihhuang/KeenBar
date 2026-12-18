import AppKit
import ApplicationServices
import CoreImage
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

enum ScreenCapturePermission {
    static func isGranted(request: Bool = false) -> Bool {
        CGPreflightScreenCaptureAccess() || (request && CGRequestScreenCaptureAccess())
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
