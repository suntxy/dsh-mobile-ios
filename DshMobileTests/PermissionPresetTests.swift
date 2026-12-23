import XCTest
@testable import DshMobile

final class PermissionPresetTests: XCTestCase {
    func testBuiltinPresetLabelsFollowDshProductLabels() {
        XCTAssertEqual(PermissionPresetDisplay.label(value: "read-only", hostName: "read-only"), L10n.t("仅可查看"))
        XCTAssertEqual(PermissionPresetDisplay.label(value: "workspace-write", hostName: "workspace-write"), L10n.t("工作区内修改"))
        XCTAssertEqual(PermissionPresetDisplay.label(value: "danger-full-access", hostName: "danger-full-access"), L10n.t("完全权限"))
        XCTAssertEqual(PermissionPresetDisplay.label(value: "auto", hostName: "auto"), L10n.t("自动审查"))
    }

    func testHostCustomNameWinsAndKebabCaseIsTitleCased() {
        XCTAssertEqual(PermissionPresetDisplay.label(value: "workspace-write", hostName: "Team Sandbox"), "Team Sandbox")
        XCTAssertEqual(PermissionPresetDisplay.label(value: "company-code", hostName: "company-code"), "Company Code")
        XCTAssertEqual(PermissionPresetDisplay.label(value: "custom"), "Custom")
        XCTAssertEqual(PermissionPresetDisplay.displayPresetName("menu_bar"), "menu_bar")
    }

    func testPermissionCatalogDecodesTheGatewayShape() throws {
        let json = """
        {"options":[{"value":"read-only","name":"read-only"},{"value":"workspace-write","name":"workspace-write","description":"Write in the workspace"},{"value":"danger-full-access","name":"danger-full-access"}],"defaultOptions":[{"value":"workspace-write","name":"workspace-write"}],"defaultPreset":"danger-full-access"}
        """.data(using: .utf8)!
        let cat = try JSONDecoder().decode(PermissionCatalog.self, from: json)
        XCTAssertEqual(cat.options.map(\.value), ["read-only", "workspace-write", "danger-full-access"])
        XCTAssertEqual(cat.defaultPreset, "danger-full-access")
        XCTAssertEqual(cat.options[1].displayName, L10n.t("工作区内修改"))
        XCTAssertEqual(cat.options[1].description, "Write in the workspace")
    }
}
