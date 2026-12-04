import Foundation
import XCTest
@testable import iScreenBarControl

final class LocalizationTests: XCTestCase {
    private let expectedTable: [(key: String, en: String, zhHans: String)] = [
        ("preset.focus", "Focus", "专注"),
        ("preset.daily", "Daily", "日常"),
        ("preset.reading", "Reading", "阅读"),
        ("preset.night", "Night", "夜间"),
        ("slider.brightness.auto_fmt", "Auto %@", "自动 %@"),
        ("mode.auto_dimming", "Auto Dimming", "自动调光"),
        ("mode.presence", "Presence", "人体感应"),
        ("mode.video", "Video Mode", "视频模式"),
        ("empty.disconnected.title", "iScreenBar Not Connected", "未连接 iScreenBar"),
        ("empty.disconnected.subtitle", "Connect it to a USB-C port on your Mac or display", "将挂灯连接到 Mac 或显示器的 USB-C 端口"),
        ("conflict.official_app", "Quit the BenQ iScreenBar app to avoid conflicts", "退出 BenQ 官方 iScreenBar App，以免控制冲突"),
        ("menu.turn_on", "Turn Light On", "打开灯光"),
        ("menu.turn_off", "Turn Light Off", "关闭灯光"),
        ("menu.settings", "Settings…", "设置…"),
        ("menu.about", "About", "关于"),
        ("menu.quit", "Quit", "退出"),
        ("about.disclaimer", "Unofficial utility. Not affiliated with BenQ or Apple.", "非官方工具，与 BenQ 及 Apple 无关联。"),
        ("a11y.power", "Power", "电源"),
        ("a11y.brightness", "Brightness", "亮度"),
        ("a11y.color_temperature", "Color Temperature", "色温"),
        ("a11y.more", "More Options", "更多选项"),
        ("statusitem.tooltip", "iScreenBar Control", "iScreenBar Control"),
        ("settings.window_title", "iScreenBar Control Settings", "iScreenBar Control 设置"),
        ("settings.presence.away_timeout", "Away Time", "离席时间"),
        ("settings.presence.minutes_fmt", "%lld Minutes", "%lld 分钟"),
        ("settings.presence.sensitivity", "Detection Sensitivity", "侦测灵敏度"),
        ("settings.sensitivity.low", "Low", "低"),
        ("settings.sensitivity.medium", "Medium", "中"),
        ("settings.sensitivity.high", "High", "高"),
        ("settings.presence.footer", "Turns the light off after you have been away for the selected time, and back on when you return.", "离开座位超过所选时间后自动关灯，回来时自动开灯。"),
        ("settings.presence.disconnected_footer", "Connect iScreenBar to change these settings.", "连接 iScreenBar 后可更改这些设置。"),
        ("settings.sleep_sync", "Turn Off When Display Sleeps", "显示器睡眠时关灯"),
        ("settings.camera_sync", "Video Mode When Camera Is On", "摄像头开启时切换到视频模式"),
        ("settings.open_at_login", "Open at Login", "登录时打开"),
        ("settings.login_needs_approval", "Allow in System Settings…", "在“系统设置”中允许…"),
        ("settings.login_requires_applications_tip", "Move the app to the Applications folder to enable Open at Login.", "移至“应用程序”文件夹后即可启用登录时打开。")
    ]

    func testAllLocalizationKeysMatchSpecVerbatimInEnglishAndSimplifiedChinese() throws {
        guard let enPath = Bundle.main.path(forResource: "en", ofType: "lproj"),
              let enBundle = Bundle(path: enPath)
        else {
            XCTFail("Compiled en.lproj missing from main bundle")
            return
        }

        guard let zhPath = Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"),
              let zhBundle = Bundle(path: zhPath)
        else {
            XCTFail("Compiled zh-Hans.lproj missing from main bundle")
            return
        }

        for entry in expectedTable {
            let actualEn = enBundle.localizedString(forKey: entry.key, value: "__MISSING__", table: "Localizable")
            let actualZh = zhBundle.localizedString(forKey: entry.key, value: "__MISSING__", table: "Localizable")
            XCTAssertEqual(actualEn, entry.en, "English mismatch for key \(entry.key)")
            XCTAssertEqual(actualZh, entry.zhHans, "zh-Hans mismatch for key \(entry.key)")
        }
    }

    @MainActor
    func testPercentFormattingAndApplicationsPathCheck() {
        let formatted = 65.formatted(.percent)
        XCTAssertTrue(formatted.contains("65"))
        let autoReadout = L10n.brightnessReadout(percent: 65, isAutoDimming: true)
        XCTAssertTrue(autoReadout.contains("65"))
        XCTAssertTrue(L10n.minutes(10).contains("10"))

        XCTAssertTrue(LoginItemController.isRunningInApplicationsFolder(
            bundleURL: URL(fileURLWithPath: "/Applications/iScreenBar Control.app")
        ))
        XCTAssertFalse(LoginItemController.isRunningInApplicationsFolder(
            bundleURL: URL(fileURLWithPath: "/Users/test/Downloads/iScreenBar Control.app")
        ))
    }
}
