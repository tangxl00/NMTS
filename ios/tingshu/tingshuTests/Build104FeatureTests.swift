import XCTest
@testable import tingshu

final class Build104FeatureTests: XCTestCase {

    // MARK: - 版本落点

    func testVersionLanding() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.8.1"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 144"))
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.8.1</string>"))
        XCTAssertTrue(plist.contains("<string>144</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.8.1+93"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.8.1'"))
    }

    // MARK: - 工具

    private static func source(_ rel: String) throws -> String {
        let testDir = (#filePath as NSString).deletingLastPathComponent
        let projectDir = (testDir as NSString).deletingLastPathComponent
        let path = projectDir + "/" + rel
        guard FileManager.default.fileExists(atPath: path) else {
            XCTFail("\(rel) 不存在：\(path)")
            throw NSError(domain: "TestSourceMissing", code: 1)
        }
        return try String(contentsOfFile: path, encoding: .utf8)
    }
}
