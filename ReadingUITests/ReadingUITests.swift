import XCTest

/// 橘读模拟器 UI 测试（自动测试接入首批）。
/// 空书架 → 种子书架（筛选胶囊）→ 底栏切换 → 设置数据卡 → 阅读统计，
/// 每步截图以 XCTAttachment 附带（keepAlways），CI 随 xcresult 上传。
/// 真 Face ID 私密书架、大书性能属真机验收，不在此测。
final class ReadingUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testEmptyShelf() {
        app.launch()
        XCTAssertTrue(app.staticTexts["书架还是空的"].waitForExistence(timeout: 10),
                      "空书架文案未出现")
        XCTAssertTrue(app.staticTexts["导入 EPUB、TXT 开始阅读"].exists)
        screenshot("01-empty-shelf")
    }

    func testSeededShelfChipsAndStats() {
        app.launchArguments = ["-uiTestSeed"]
        app.launch()

        // 种子书 + 筛选胶囊
        XCTAssertTrue(app.staticTexts["自动测试示例书"].waitForExistence(timeout: 10),
                      "种子书未出现")
        for chip in ["全部", "想读", "在读", "已读"] {
            XCTAssertTrue(app.buttons[chip].exists, "筛选胶囊「\(chip)」未出现")
        }
        screenshot("02-seeded-shelf")

        // 点胶囊筛选（想读应含种子书）
        app.buttons["想读"].tap()
        XCTAssertTrue(app.staticTexts["自动测试示例书"].waitForExistence(timeout: 5))
        screenshot("03-chip-want")
        app.buttons["全部"].tap()

        // 底栏：笔记 → 设置
        app.tabBars.buttons["笔记"].tap()
        screenshot("04-notes-tab")
        app.tabBars.buttons["设置"].tap()
        XCTAssertTrue(app.staticTexts["阅读时长"].waitForExistence(timeout: 10),
                      "设置数据卡未出现")
        screenshot("05-settings")

        // 点数据卡进阅读统计
        app.staticTexts["阅读时长"].tap()
        XCTAssertTrue(app.navigationBars["阅读统计"].waitForExistence(timeout: 10),
                      "阅读统计页未出现")
        screenshot("06-stats")
    }
}
