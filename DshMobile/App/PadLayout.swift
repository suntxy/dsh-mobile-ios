import SwiftUI
import UIKit

/// iPad layout metrics.
///
/// Main iPad pages use the **full width of the content pane** next to a persistent,
/// resizable left sidebar modeled on DSH desktop. Portrait and landscape therefore both
/// fill the window: the side navigation owns the left edge and the page owns the rest.
/// On iPhone the bottom tab bar and its full-width pages are unchanged.
///
enum PadLayout {
    static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// Full content-pane width used by top-level pages on iPad (unchanged on iPhone).
    static let pageMaxWidth: CGFloat = .infinity
    /// Keep the small Tasks/Results switcher from stretching across a 13-inch canvas.
    static let segmentedMaxWidth: CGFloat = 440

    // MARK: - iPad left sidebar (the same geometry as DSH desktop: 264–420, default 280)

    static let sidebarWidthKey = "dsh.pad.sidebar.width"
    static let sidebarCollapsedKey = "dsh.pad.sidebar.collapsed"
    static let sidebarDefaultWidth: CGFloat = 280
    static let sidebarMinWidth: CGFloat = 264
    static let sidebarMaxWidth: CGFloat = 420
    static let sidebarRailWidth: CGFloat = 56
    /// Keep enough room for the page when an iPad is in a narrow Split View window.
    static let sidebarMinMainWidth: CGFloat = 360

    /// Floating overlays and the launch card stay compact and centered.
    static let toastMaxWidth: CGFloat = 620
    static let alertMaxWidth: CGFloat = 600
    static let launchMaxWidth: CGFloat = 480
}
