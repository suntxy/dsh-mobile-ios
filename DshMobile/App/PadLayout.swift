import UIKit

/// iPad layout metrics. iPhone stays exactly as before: every max width is larger than any
/// iPhone width, so only iPad (and wide Stage Manager / Split View windows) enters the
/// centered-column layout. Keeping the reading column bounded avoids phone-sized cards
/// stretching across a 13-inch canvas while still letting Split View fall back gracefully.
enum PadLayout {
    static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// Primary reading columns (Home / Timeline / Schedules).
    static let homeMaxWidth: CGFloat = 820
    static let timelineMaxWidth: CGFloat = 820
    static let schedulesMaxWidth: CGFloat = 820
    /// Settings has denser rows and value labels; a slightly narrower column reads better.
    static let settingsMaxWidth: CGFloat = 760
    /// Pairing / offline / launch are one-task screens.
    static let pairingMaxWidth: CGFloat = 620
    static let offlineMaxWidth: CGFloat = 560
    static let launchMaxWidth: CGFloat = 480
    /// Full-page viewers can use more of an iPad screen than reading columns.
    static let routeMaxWidth: CGFloat = 900
    static let fileViewerMaxWidth: CGFloat = 1100
    /// Floating overlays and the bottom tab dock.
    static let toastMaxWidth: CGFloat = 620
    static let alertMaxWidth: CGFloat = 600
    static let tabDockMaxWidth: CGFloat = 560
}
