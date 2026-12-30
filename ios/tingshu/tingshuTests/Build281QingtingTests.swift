import Foundation
import XCTest
@testable import tingshu

/// v2.8.1：蜻蜓章节 fee=0.2 必须能解码，同时保留收费章节标记。
final class Build281QingtingTests: XCTestCase {
    func testIntegerZeroFeeDecodesAsFree() throws {
        let program = try decodeProgram(
            #"{"programId":1,"title":"免费章节","duration":120,"fee":0,"saleStatus":"free","canPlay":true}"#
        )

        XCTAssertEqual(program.fee, 0)
        XCTAssertFalse(QingtingAdapter.isPaid(program))
    }

    func testFractionalFeeDecodesAndRemainsPaid() throws {
        let program = try decodeProgram(
            #"{"programId":2,"title":"收费章节","duration":120,"fee":0.2,"saleStatus":"free","canPlay":true}"#
        )

        XCTAssertEqual(try XCTUnwrap(program.fee), 0.2, accuracy: 0.000001)
        XCTAssertTrue(QingtingAdapter.isPaid(program), "小数费用仍须标记收费，不能当成免费")
    }

    func testNullAndMissingFeesRemainOptional() throws {
        let payloads = [
            #"{"programId":3,"title":"费用为空","fee":null,"saleStatus":"free","canPlay":true}"#,
            #"{"programId":4,"title":"费用未提供","saleStatus":"free","canPlay":true}"#,
        ]

        for payload in payloads {
            let program = try decodeProgram(payload)
            XCTAssertNil(program.fee)
            XCTAssertFalse(QingtingAdapter.isPaid(program))
        }
    }

    func testProgramsResponseDecodesMixedFeesAndPreservesChapterOrder() throws {
        // 与 /api/mobile/channels/451516/programs 相同的响应结构；
        // 一章的小数费用不能导致其他章节和整页目录一起丢失。
        let data = Data(#"""
        {
          "total": 388,
          "version": "1",
          "programs": [
            {"programId":11,"title":"第1集","duration":180,"isFree":true,"fee":0,"saleStatus":"free","canPlay":true},
            {"programId":12,"title":"第2集","duration":180,"isFree":false,"fee":0.2,"saleStatus":"paid","canPlay":false},
            {"programId":13,"title":"第3集","duration":180,"fee":null,"saleStatus":"free","canPlay":true},
            {"programId":14,"title":"第4集","duration":180,"saleStatus":"free","canPlay":true}
          ]
        }
        """#.utf8)

        let response = try JSONDecoder().decode(QingtingAdapter.ProgramsResponse.self, from: data)
        let programs = try XCTUnwrap(response.programs)

        XCTAssertEqual(response.total, 388)
        XCTAssertEqual(response.version, "1")
        XCTAssertEqual(programs.map(\.programId), [11, 12, 13, 14])
        XCTAssertEqual(programs.map(\.title), ["第1集", "第2集", "第3集", "第4集"])
        XCTAssertEqual(try XCTUnwrap(programs[1].fee), 0.2, accuracy: 0.000001)
        XCTAssertEqual(programs.map { QingtingAdapter.isPaid($0) }, [false, true, false, false])
    }

    func testPaidStatusAndPlaybackRestrictionRemainEffectiveWithZeroFee() throws {
        let payloads = [
            #"{"programId":5,"title":"按状态收费","fee":0,"saleStatus":"paid","canPlay":true}"#,
            #"{"programId":6,"title":"不允许播放","fee":0,"saleStatus":"free","canPlay":false}"#,
        ]

        for payload in payloads {
            XCTAssertTrue(QingtingAdapter.isPaid(try decodeProgram(payload)))
        }
    }

    private func decodeProgram(_ json: String) throws -> QingtingAdapter.Program {
        try JSONDecoder().decode(QingtingAdapter.Program.self, from: Data(json.utf8))
    }
}
