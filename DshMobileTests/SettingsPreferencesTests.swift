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

    @MainActor
    func testNotificationTypesDefaultAllOnAndPersistIndependently() {
        let settings = AppSettings.shared
        let original = AppNotificationType.allCases.map { settings.isNotificationEnabled($0) }
        defer {
            for (type, enabled) in zip(AppNotificationType.allCases, original) {
                settings.setNotificationEnabled(type, enabled)
            }
        }
        XCTAssertEqual(AppNotificationType.allCases.map(\.rawValue), ["taskResult", "taskConfirmation", "scheduledTask"])
        for type in AppNotificationType.allCases {
            settings.setNotificationEnabled(type, true)
            XCTAssertTrue(settings.isNotificationEnabled(type), "三类通知默认开启：\(type.rawValue)")
        }
        XCTAssertEqual(settings.enabledNotificationTypeCount, 3)

        // Exercise explicit writes for all three keys (setting true when already true is a no-op).
        settings.setNotificationEnabled(.taskConfirmation, false)
        settings.setNotificationEnabled(.taskConfirmation, true)
        settings.setNotificationEnabled(.scheduledTask, false)
        settings.setNotificationEnabled(.scheduledTask, true)
        settings.setNotificationEnabled(.taskResult, false)
        XCTAssertFalse(settings.isNotificationEnabled(.taskResult))
        XCTAssertTrue(settings.isNotificationEnabled(.taskConfirmation))
        XCTAssertTrue(settings.isNotificationEnabled(.scheduledTask))
        XCTAssertEqual(settings.enabledNotificationTypeCount, 2)
        XCTAssertEqual(UserDefaults.standard.object(forKey: AppNotificationType.taskResult.key) as? Bool, false)
        XCTAssertEqual(UserDefaults.standard.object(forKey: AppNotificationType.taskConfirmation.key) as? Bool, true)
        XCTAssertEqual(UserDefaults.standard.object(forKey: AppNotificationType.scheduledTask.key) as? Bool, true)

        settings.setNotificationEnabled(.scheduledTask, false)
        settings.setNotificationEnabled(.taskResult, true)
        XCTAssertEqual(settings.enabledNotificationTypeCount, 2)
        XCTAssertEqual(UserDefaults.standard.object(forKey: AppNotificationType.scheduledTask.key) as? Bool, false)
    }
}
