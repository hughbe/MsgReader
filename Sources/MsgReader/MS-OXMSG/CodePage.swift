//
//  CodePage.swift
//
//
//  Created by Hugh Bellamy on 13/12/2026.
//

import Foundation
#if canImport(Darwin)
import CoreFoundation
#endif

/// Decodes the text of string properties.
internal enum CodePage: Sendable {
    /// The encoding used when a message names no code page, or one Foundation cannot decode.
    static let defaultEncoding = String.Encoding.windowsCP1252

    /// The string encoding for a Windows code page, such as the value of PidTagMessageCodepage.
    static func encoding(_ codePage: UInt32) -> String.Encoding? {
        switch codePage {
        case 1250: return .windowsCP1250
        case 1251: return .windowsCP1251
        case 1252: return .windowsCP1252
        case 1253: return .windowsCP1253
        case 1254: return .windowsCP1254
        case 932: return .shiftJIS
        case 10000: return .macOSRoman
        case 20127: return .ascii
        case 20932, 51932: return .japaneseEUC
        case 28591: return .isoLatin1
        case 28592: return .isoLatin2
        case 50220, 50221, 50222: return .iso2022JP
        case 65001: return .utf8
        case 1200, 1201:
            // UTF-16 cannot encode a PtypString8, whose value ends at its first zero byte.
            return nil
        default:
            #if canImport(Darwin)
            let encoding = CFStringConvertWindowsCodepageToEncoding(codePage)
            guard encoding != kCFStringEncodingInvalidId else {
                return nil
            }

            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
            #else
            return nil
            #endif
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

    /// Decodes a PtypString8. If its bytes are not valid in `encoding`, they are read as Windows-1252, then as ISO 8859-1, which
    /// decodes any bytes, so that a wrong code page gives readable text rather than none.
    static func decodeString8(_ data: Data, encoding: String.Encoding) -> String {
        let bytes = string8Bytes(data)
        if let string = String(data: bytes, encoding: encoding) {
            return string
        }
        if encoding != .windowsCP1252, let string = String(data: bytes, encoding: .windowsCP1252) {
            return string
        }

        return String(data: bytes, encoding: .isoLatin1) ?? ""
    }
}
