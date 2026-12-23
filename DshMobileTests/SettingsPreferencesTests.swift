import XCTest
import SwiftUI
@testable import DshMobile

final class SettingsPreferencesTests: XCTestCase {
    @MainActor
    func testSystemThemeFollowsDeviceAppearanceAndRestoresPreference() {
        let settings = AppSettings.shared
        let originalTheme = settings.theme
        let originalSystem = settings.systemIsDark
        defer {
            settings.theme = originalTheme
            settings.updateSystemColorScheme(originalSystem ? .dark : .light)
        }

        settings.theme = .dark
        XCTAssertTrue(settings.effectiveIsDark, "显式深色不受系统外观影响")
        settings.theme = .light
        XCTAssertFalse(settings.effectiveIsDark, "显式浅色不受系统外观影响")

        settings.theme = .system
        settings.updateSystemColorScheme(.dark)
        XCTAssertTrue(settings.effectiveIsDark, "跟随系统 · 系统深色")
        XCTAssertTrue(settings.isDarkTheme)
        XCTAssertEqual(settings.theme, .system, "解析系统外观不能覆盖用户主题偏好")

        settings.updateSystemColorScheme(.light)
        XCTAssertFalse(settings.effectiveIsDark, "跟随系统 · 系统浅色")
        XCTAssertEqual(settings.theme, .system)
    }

    func testDshAlignedEnumsKeepHostValues() {
        XCTAssertEqual(AppTheme.system.rawValue, "system")
        XCTAssertEqual(AppTheme.dark.rawValue, "dark")
        XCTAssertEqual(AppTheme.light.rawValue, "light")
        XCTAssertEqual(BusyEnterBehavior.steer.rawValue, "steer")
        XCTAssertEqual(BusyEnterBehavior.queue.rawValue, "queue")
        XCTAssertEqual(BusyEnterBehavior.allCases.map(\.rawValue), ["steer", "queue"])
    }
}
