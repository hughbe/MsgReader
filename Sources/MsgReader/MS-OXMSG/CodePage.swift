//
//  CodePage.swift
//
//
//  Created by Hugh Bellamy on 13/12/2026.
//

import CodePages
import Foundation

/// Decodes the text of string properties.
internal enum CodePage: Sendable {
    /// The code page used when a message names no code page, or one that can't decode its PtypString8 values: Windows-1252.
    static let defaultCodePage: UInt32 = 1252

    /// `codePage`, such as the value of PidTagMessageCodepage, if it can decode PtypString8 values.
    static func string8CodePage(_ codePage: UInt32) -> UInt32? {
        switch codePage {
        case 1200, 1201, 12000, 12001:
            // UTF-16 and UTF-32 can't encode a PtypString8, whose value ends at its first zero byte.
            return nil
        default:
            return CodePages.isSupported(codePage: codePage) ? codePage : nil
        }
    }

    /// [MS-OXCDATA] 2.11.1 PtypString: UTF-16LE text, terminated by a NUL character. Text from the first NUL on is not part of
    /// the value. An unpaired surrogate becomes U+FFFD rather than making the whole value unreadable.
    static func decodeString(_ data: Data) -> String {
        var units = [UInt16]()
        units.reserveCapacity(data.count / 2)
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset + 1 < bytes.count {
                let unit = UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
                if unit == 0 {
                    break
                }

                units.append(unit)
                offset += 2
            }
        }

        return String(decoding: units, as: UTF16.self)
    }

    /// [MS-OXCDATA] 2.11.1 PtypString8: 8-bit text in the message's code page, terminated by a NUL character.
    static func string8Bytes(_ data: Data) -> Data {
        guard let end = data.firstIndex(of: 0) else {
            return data
        }

        return data[data.startIndex..<end]
    }

    /// Decodes a PtypString8. If its bytes are not valid in `codePage`, they are read as UTF-8 if they are valid UTF-8, and
    /// otherwise as Windows-1252, which decodes any bytes, so that a wrong code page gives readable text rather than none.
    static func decodeString8(_ data: Data, codePage: UInt32) -> String {
        return CodePages.decodeLeniently(string8Bytes(data), codePage: codePage)
    }
}
