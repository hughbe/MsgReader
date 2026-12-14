//
//  Outlook97ImsgTests.swift
//
//
//  Created by Hugh Bellamy on 14/12/2026.
//

import Foundation
import MAPI
import WindowsDataTypes
import XCTest
@testable import MsgReader

/// Checks that MsgReader reads each .msg file as Outlook 97's own MAPI does: every property IMsg lists, with the same
/// value, and no others.
///
/// PstReader's Tools/Outlook97/generate.py had Outlook 97's MAPI save each message of its sample PSTs as a .msg file, as
/// Save As does (OpenIMsgOnIStg, then CopyTo), and asked IMsg for each object's properties (IMAPIProp::GetProps with no
/// tags): Resources/outlook97/<recipe>.<NID>.msg and <recipe>.<NID>.imsg.json. PstReader checks its PSTs against MSPST32
/// the same way, so the same message reads the same from either file.
///
/// Tools/imsg.py asked IMsg the same about every other .msg file in Resources, made by later Outlooks and other
/// programs: <name>.imsg.json beside each. IMsg can't open two of them (ctabin/jotlmsg's with-attachments-2.msg and
/// many-attachments.msg), which have none: OpenIMsgOnIStg gives MAPI_W_ERRORS_RETURNED and no message when an attachment
/// is missing PidTagRecordKey or PidTagRenderingPosition, and theirs have neither.
final class Outlook97ImsgTests: XCTestCase {
    private var failures: [String] = []

    func testEveryObjectHasImsgsProperties() throws {
        let folder = try XCTUnwrap(Bundle.module.resourceURL)
        var count = 0
        for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)! where url.lastPathComponent.hasSuffix(".imsg.json") {
            let name = String(url.lastPathComponent.dropLast(".imsg.json".count))
            let label = url.deletingLastPathComponent().lastPathComponent + "/" + name
            let view = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any], label)
            let msg = try MsgFile(data: try Data(contentsOf: url.deletingLastPathComponent().appendingPathComponent(name + ".msg")))
            try compareMessage(label, view, msg, msg.recipients, msg.attachments)
            count += 1
        }

        XCTAssertEqual(158, count)
        XCTAssert(failures.isEmpty, "\(failures.count) differences from IMsg:\n" + failures.prefix(40).joined(separator: "\n"))
    }

    private func compareMessage(_ where: String, _ view: [String: Any], _ message: some MessageObject, _ recipients: [Recipient], _ attachments: [Attachment]) throws {
        compare(`where`, try XCTUnwrap(view["properties"] as? [String: Any]), message)
        let expectedRecipients = try XCTUnwrap(view["recipients"] as? [[String: Any]])
        XCTAssertEqual(expectedRecipients.count, recipients.count, "\(`where`) recipients")
        for (index, (expected, recipient)) in zip(expectedRecipients, recipients).enumerated() {
            compare("\(`where`) recipient \(index)", expected, recipient)
        }

        let expectedAttachments = try XCTUnwrap(view["attachments"] as? [[String: Any]])
        XCTAssertEqual(expectedAttachments.count, attachments.count, "\(`where`) attachments")
        for (index, (expected, attachment)) in zip(expectedAttachments, attachments).enumerated() {
            compare("\(`where`) attachment \(index)", try XCTUnwrap(expected["properties"] as? [String: Any]), attachment)
            let embedded = try attachment.readEmbeddedMessage()
            XCTAssertEqual(expected["embedded"] != nil, embedded != nil, "\(`where`) attachment \(index) embedded")
            if let view = expected["embedded"] as? [String: Any], let embedded = embedded {
                try compareMessage("\(`where`) attachment \(index) embedded", view, embedded, embedded.recipients, embedded.attachments)
            }
        }
    }

    /// Compares IMsg's properties, keyed by "XXXXTTTT" tag, with MsgReader's.
    private func compare(_ where: String, _ expected: [String: Any], _ object: some MessageObject) {
        var actual: [UInt16: Any] = [:]
        for property in object.properties {
            do {
                if let value = try property.value()?.anyValue {
                    actual[property.id] = value
                }
            } catch {
                failures.append("\(`where`) 0x\(String(format: "%04X", property.id)): unreadable: \(error)")
            }
        }

        var seen: Set<UInt16> = []
        for (tag, value) in expected {
            let id = UInt16(tag.prefix(4), radix: 16)!
            let type = UInt16(tag.suffix(4), radix: 16)!
            seen.insert(id)
            let label = "\(`where`) \(tag)"
            if let error = value as? [String: Any], let code = error["error"] {
                // A table's default column for a property the row also has under another type: a recipient table asks
                // for PtypString8, and a row whose strings are PtypString has both, the PtypString8 one as an error.
                let shadowed = expected.contains { other in
                    other.key != tag && other.key.hasPrefix(tag.prefix(4)) && (other.value as? [String: Any])?["error"] == nil
                }
                if shadowed {
                    continue
                }
                // IMsg lists the property but has no value for it.
                if actual[id] != nil {
                    failures.append("\(label): IMsg gives error \(code), MsgReader \(actual[id]!)")
                }
                continue
            }
            if type == 0x000D {
                // A PtypObject property, which MAPI opens rather than reads, such as an embedded message's
                // PidTagAttachDataObject: it has no value, as in PstReader.
                if actual[id] != nil {
                    failures.append("\(label): IMsg gives an object, MsgReader \(actual[id]!)")
                }
                continue
            }
            guard let found = actual[id] else {
                failures.append("\(label): only IMsg lists it")
                continue
            }
            if !same(type, value, found) {
                failures.append("\(label): IMsg \(value), MsgReader \(found)")
            }
        }

        for (id, value) in actual where !seen.contains(id) {
            failures.append("\(`where`) 0x\(String(format: "%04X", id)): only MsgReader lists it, \(value)")
        }
    }

    /// Whether MsgReader's value is the one IMsg gave, in mspst.py's JSON form.
    private func same(_ type: UInt16, _ expected: Any, _ actual: Any?) -> Bool {
        guard let actual = actual else {
            return false
        }

        func hex(_ data: Data) -> Any {
            // Values over 4,096 bytes are given as their size and SHA-256, which the test checks by size alone.
            return data.count > 4096 ? ["bytes": data.count] : data.map { String(format: "%02x", $0) }.joined()
        }
        func number(_ value: Any) -> Double? {
            switch value {
            case let v as Int: return Double(v)
            case let v as Int16: return Double(v)
            case let v as Int32: return Double(v)
            case let v as Int64: return Double(v)
            case let v as UInt32: return Double(v)
            case let v as Float: return Double(v)
            case let v as Double: return v
            case let v as NSNumber: return v.doubleValue
            default: return nil
            }
        }
        func date(_ value: Any) -> Date? {
            if let date = value as? Date {
                return date
            }
            return nil
        }
        func filetime(_ value: Any) -> Date? {
            guard let ticks = (value as? NSNumber)?.uint64Value else {
                return nil
            }
            return Date(timeIntervalSince1970: (Double(ticks) - 116_444_736_000_000_000) / 10_000_000)
        }
        func oleDate(_ value: Any) -> Date? {
            guard let days = number(value) else {
                return nil
            }
            return Date(timeIntervalSince1970: days * 86_400 - 2_209_161_600)
        }
        func guid(_ value: Any) -> String? {
            guard let v = value as? GUID else {
                return nil
            }
            var data = Data()
            withUnsafeBytes(of: v.data1.littleEndian) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: v.data2.littleEndian) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: v.data3.littleEndian) { data.append(contentsOf: $0) }
            data.append(contentsOf: v.data4)
            return data.map { String(format: "%02x", $0) }.joined()
        }
        func one(_ type: UInt16, _ expected: Any, _ actual: Any) -> Bool {
            switch type {
            case 0x0040:
                guard let a = filetime(expected), let b = date(actual) else { return false }
                return abs(a.timeIntervalSince(b)) < 0.002
            case 0x0007:
                guard let a = oleDate(expected), let b = date(actual) else { return false }
                return abs(a.timeIntervalSince(b)) < 0.002
            case 0x0006:
                guard let a = number(expected), let b = number(actual) else { return false }
                return abs(a / 10_000 - b) < 1e-9
            case 0x0002, 0x0003, 0x0014:
                guard let a = (expected as? NSNumber)?.int64Value, let b = number(actual) else { return false }
                return Double(a) == b
            case 0x0004, 0x0005:
                guard let a = number(expected), let b = number(actual) else { return false }
                return abs(a - b) <= 1e-6 * max(1, abs(a))
            case 0x000B:
                return (expected as? Bool) == (actual as? Bool)
            case 0x001E, 0x001F:
                if let big = expected as? [String: Any] {
                    // Its size in Windows-1252, which has one byte for each character. Not with Foundation's
                    // encoder, which Swift 6.0's Foundation on Linux doesn't have.
                    return (big["bytes"] as? Int) == (actual as? String)?.unicodeScalars.count
                }
                return (expected as? String) == (actual as? String)
            case 0x0048:
                return (expected as? String) == guid(actual)
            case 0x0102:
                guard let data = actual as? Data else { return false }
                if let big = expected as? [String: Any] {
                    return (big["bytes"] as? Int) == data.count
                }
                return (expected as? String) == hex(data) as? String
            default:
                return false
            }
        }

        if type & 0x1000 != 0 {
            guard let expected = expected as? [Any], let actual = actual as? [Any], expected.count == actual.count else {
                return false
            }
            return zip(expected, actual).allSatisfy { one(type & 0x0FFF, $0, $1) }
        }
        return one(type, expected, actual)
    }
}
