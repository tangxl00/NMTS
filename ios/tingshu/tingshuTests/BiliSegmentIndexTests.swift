import Foundation
import XCTest
@testable import tingshu

final class BiliSegmentIndexTests: XCTestCase {
    private func be<T: FixedWidthInteger>(_ value: T) -> Data {
        var encoded = value.bigEndian
        return withUnsafeBytes(of: &encoded) { Data($0) }
    }

    private func box(_ type: String, _ body: Data, large: Bool = false) -> Data {
        var bytes = be(UInt32(large ? 1 : body.count + 8))
        bytes.append(Data(type.utf8))
        if large { bytes.append(be(UInt64(body.count + 16))) }
        bytes.append(body)
        return bytes
    }

    private var initialization: Data {
        let ftyp = box("ftyp", Data("iso6".utf8) + be(UInt32(0)) + Data("dash".utf8))
        return ftyp + box("moov", box("mvhd", Data(repeating: 0, count: 100)))
    }

    private func sidx(version: UInt8 = 0, large: Bool = false, scale: UInt32 = 1000,
                      first: UInt64 = 0, count: UInt16 = 2, size: UInt32 = 640,
                      ticks: UInt32 = 4125) -> Data {
        var body = Data([version, 0, 0, 0])
        body.append(be(UInt32(1))) // reference_ID
        body.append(be(scale))
        if version == 1 {
            body.append(be(UInt64(1) << 34)) // earliest_presentation_time
            body.append(be(first))
        } else {
            body.append(be(UInt32(900)))
            body.append(be(UInt32(first)))
        }
        body.append(be(UInt16(0)))
        body.append(be(count))
        for word: UInt32 in [size, ticks, 0x90000000, 360, 2500, 0x90000000] {
            body.append(be(word))
        }
        return box("sidx", body, large: large)
    }

    func testFlatIndexProducesRelativeVODPlaylistAndExactRanges() throws {
        let prefix = initialization + box("free", Data()) + sidx(first: 8)
        let start = Int64(prefix.count) + 8
        let index = try XCTUnwrap(BiliSegmentIndex(prefix: prefix + box("free", Data()),
                                                  totalLength: start + 1000))
        XCTAssertEqual(index.initialization, 0..<Int64(initialization.count))
        XCTAssertEqual(index.segments.map(\.bytes), [start..<(start + 640), (start + 640)..<(start + 1000)])
        XCTAssertEqual(index.segments.map(\.duration), [4.125, 2.5])
        XCTAssertEqual(String(decoding: index.playlist, as: UTF8.self), """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-TARGETDURATION:5
        #EXT-X-MEDIA-SEQUENCE:0
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-MAP:URI="init.mp4"
        #EXTINF:4.125000,
        0.m4s
        #EXTINF:2.500000,
        1.m4s
        #EXT-X-ENDLIST

        """)
    }

    func testVersionOneUses64BitOffsetAndExtendedBoxSize() throws {
        let skip = UInt64(1) << 33
        let prefix = initialization + sidx(version: 1, large: true, first: skip)
        let start = Int64(prefix.count) + Int64(skip)
        let index = try XCTUnwrap(BiliSegmentIndex(prefix: prefix, totalLength: start + 1000))
        XCTAssertEqual(index.segments.first?.bytes, start..<(start + 640))
        XCTAssertEqual(index.segments.last?.bytes.upperBound, start + 1000)
    }

    func testTruncatedAndMalformedBoxesAreRejected() {
        let prefix = initialization + sidx(version: 1, large: true)
        for length in 0..<prefix.count {
            XCTAssertNil(BiliSegmentIndex(prefix: prefix.prefix(length), totalLength: 5000))
        }
        let overflow = be(UInt32(1)) + Data("sidx".utf8) + be(UInt64.max)
        for bad in [sidx(), initialization + overflow, initialization + box("sidx", Data()),
                    initialization + sidx(version: 2), initialization + sidx(count: .max),
                    initialization + box("free", Data(repeating: 0, count: 65536)) + sidx()] {
            XCTAssertNil(BiliSegmentIndex(prefix: bad, totalLength: .max))
        }
    }

    func testRejectsIndirectEmptyOversizedAndOutOfBoundsReferences() {
        for bad in [sidx(scale: 0), sidx(ticks: 0), sidx(ticks: 120001), sidx(size: 0),
                    sidx(size: 0x80000001), sidx(size: 8 * 1024 * 1024 + 1),
                    sidx(version: 1, first: .max)] {
            XCTAssertNil(BiliSegmentIndex(prefix: initialization + bad, totalLength: .max))
        }
        let prefix = initialization + sidx()
        XCTAssertNil(BiliSegmentIndex(prefix: prefix, totalLength: Int64(prefix.count) + 999))
        XCTAssertNil(BiliSegmentIndex(prefix: prefix, totalLength: -1))
    }
}
