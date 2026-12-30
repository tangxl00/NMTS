import Foundation

/// A single, flat DASH index for a fragmented MP4 audio track.
struct BiliSegmentIndex: Sendable {
    struct Segment: Sendable {
        let bytes: Range<Int64>
        let duration: Double
    }

    let initialization: Range<Int64>
    let segments: [Segment]

    init?(prefix: Data, totalLength: Int64) {
        guard totalLength >= Int64(prefix.count) else { return nil }
        let data = Array(prefix.prefix(64 * 1024))
        // Callers check the complete header or table before reading its fields.
        func uint(_ offset: Int, _ width: Int) -> UInt64 {
            data[offset..<(offset + width)].reduce(0) { ($0 << 8) | UInt64($1) }
        }

        var start = 0
        var initEnd: Int?
        while data.count - start >= 8 {
            let type = uint(start + 4, 4)
            var size = uint(start, 4)
            let header = size == 1 ? 16 : 8
            guard data.count - start >= header else { return nil }
            if header == 16 { size = uint(start + 8, 8) }
            guard size >= UInt64(header), size <= UInt64(data.count - start) else { return nil }
            let body = start + header
            let end = start + Int(size)
            switch type {
            case 0x66747970: // ftyp
                guard start == 0, end - body >= 8 else { return nil }
            case 0x6D6F6F76: // moov
                guard start > 0, initEnd == nil, end - body >= 8 else { return nil }
                initEnd = end
            case 0x66726565, 0x736B6970, 0x7064696E: // free, skip, pdin
                guard start > 0 else { return nil }
            case 0x73696478: // sidx
                guard let initEnd, end - body >= 24 else { return nil }
                let versionAndFlags = uint(body, 4)
                guard versionAndFlags == 0 || versionAndFlags == 0x01000000 else { return nil }
                let width = versionAndFlags == 0 ? 4 : 8
                let table = body + 16 + 2 * width
                guard table <= end else { return nil }
                let timescale = uint(body + 8, 4)
                let firstOffset = uint(body + 12 + width, width)
                let count = Int(uint(table - 2, 2))
                guard timescale > 0, count > 0, end - table == count * 12,
                      firstOffset <= UInt64(totalLength - Int64(end)) else { return nil }

                // first_offset is relative to the first byte *after* the sidx.
                var position = Int64(end) + Int64(firstOffset)
                var entries: [Segment] = []
                entries.reserveCapacity(count)
                for offset in stride(from: table, to: end, by: 12) {
                    let reference = uint(offset, 4)
                    let duration = Double(uint(offset + 4, 4)) / Double(timescale)
                    // The high bit denotes an indirect reference to another index.
                    guard reference & 0x80000000 == 0, reference > 0, reference <= 8 * 1024 * 1024,
                          Int64(reference) <= totalLength - position,
                          duration >= 0.000001, duration <= 120 else { return nil }
                    let next = position + Int64(reference)
                    entries.append(Segment(bytes: position..<next, duration: duration))
                    position = next
                }
                initialization = 0..<Int64(initEnd)
                segments = entries
                return
            default:
                return nil
            }
            start = end
        }
        return nil
    }

    var playlist: Data {
        let target = Int(ceil(segments.map(\.duration).max() ?? 1))
        var lines = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:\(target)",
            "#EXT-X-MEDIA-SEQUENCE:0",
            "#EXT-X-PLAYLIST-TYPE:VOD",
            "#EXT-X-MAP:URI=\"init.mp4\""
        ]
        let locale = Locale(identifier: "en_US_POSIX")
        for (index, segment) in segments.enumerated() {
            let seconds = String(format: "%.6f", locale: locale, segment.duration)
            lines.append("#EXTINF:\(seconds),")
            lines.append("\(index).m4s")
        }
        lines.append("#EXT-X-ENDLIST")
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }
}
