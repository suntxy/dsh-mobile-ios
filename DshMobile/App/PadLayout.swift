import SwiftUI
import UIKit

/// iPad layout metrics.
///
/// Main pages (Home / Timeline / Schedules / Settings / viewers / pairing / offline) use
/// the **full available window width** on iPad. The previous release kept fixed centered
/// columns (820pt / 760pt / 620pt …); on a 13-inch iPad that left 100–300pt blank on each
/// side in portrait and landscape. These screens already own their standard horizontal
/// padding (12–22pt), so filling the page removes the dead gutters without changing the
/// iPhone layout: every old max width was larger than any iPhone screen, so iPhone was
/// already effectively full-width.
///
enum PadLayout {
    static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// Full-window page width used by top-level pages on iPad (and unchanged on iPhone).
    static let pageMaxWidth: CGFloat = .infinity
    /// Keep the small Tasks/Results switcher from stretching across a 13-inch canvas.
    static let segmentedMaxWidth: CGFloat = 440

    /// Floating overlays, launch card and the bottom tab dock stay compact and centered.
    static let toastMaxWidth: CGFloat = 620
    static let alertMaxWidth: CGFloat = 600
    static let tabDockMaxWidth: CGFloat = 560
    static let launchMaxWidth: CGFloat = 480
}
