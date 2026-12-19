//
//  WriterTests.swift
//
//
//  Created by Hugh Bellamy on 19/12/2026.
//

import CompoundFileReader
import Foundation
import MAPI
@testable import MsgReader
import WindowsDataTypes
import XCTest

/// `MsgFileWriter`: every file it writes must check clean with `FileCheck`, read back with `MsgFile` as it was written, and be
/// the same bytes each time.
final class WriterTests: XCTestCase {
    private let customSet = GUID(0x1234_5678, 0x9ABC, 0xDEF0, 0x1122, 0x3344_5566_7788)

    /// Writes the message, checks the file, and checks that writing it again gives the same bytes.
    private func write(_ message: MsgFileWriter, file: StaticString = #filePath, line: UInt = #line) throws -> MsgFile {
        let data = try message.data()
        XCTAssertEqual(data, try message.data(), "writing again gives different bytes", file: file, line: line)
        XCTAssertEqual([], try FileCheck(data: data).problems.map(\.description), file: file, line: line)
        return try MsgFile(data: data)
    }

    private func value<O: MessageObject>(_ object: O, _ id: PropertyId) throws -> MessageProperty.Value? {
        return try object.property(id)?.value()
    }

    // MARK: - New messages

    func testEmptyMessage() throws {
        let data = try MsgFileWriter().data()
        XCTAssertEqual([], try FileCheck(data: data).problems.map(\.description))

        let file = try MsgFile(data: data)
        XCTAssertEqual(0, file.properties.count)
        XCTAssertEqual(0, file.recipients.count)
        XCTAssertEqual(0, file.attachments.count)
        XCTAssertEqual(0, file.header.nextRecipientID)
        XCTAssertEqual(0, file.namedPropertyMapping?.entries.count)

        let compoundFile = try CompoundFile(data: data)
        XCTAssertEqual(GUID(0x0002_0D0B, 0x0000, 0x0000, 0xC000, 0x0000_0000_0046), compoundFile.rootStorage.clsid)
    }

    func testEveryValueType() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let guid = GUID(0x0102_0304, 0x0506, 0x0708, 0x090A, 0x0B0C_0D0E_0F10)
        var message = MsgFileWriter()
        message.properties[.id(0x6600)] = .integer16(-2)
        message.properties[.id(0x6601)] = .integer32(-3)
        message.properties[.id(0x6602)] = .floating32(1.5)
        message.properties[.id(0x6603)] = .floating64(-2.25)
        message.properties[.id(0x6604)] = .currency(12345)
        message.properties[.id(0x6605)] = .floatingTime(45000.5)
        message.properties[.id(0x6606)] = .errorCode(0x8004_010F)
        message.properties[.id(0x6607)] = .boolean(true)
        message.properties[.id(0x6608)] = .integer64(-4)
        message.properties[.id(0x6609)] = .string("Grüße 👋")
        message.properties[.id(0x660A)] = .time(date)
        message.properties[.id(0x660B)] = .guid(guid)
        message.properties[.id(0x660C)] = .binary(Data([1, 2, 3, 0, 4]))
        message.properties[.id(0x660D)] = .multipleInteger16([1, -1])
        message.properties[.id(0x660E)] = .multipleInteger32([2, -2])
        message.properties[.id(0x660F)] = .multipleFloating32([0.5, -0.5])
        message.properties[.id(0x6610)] = .multipleFloating64([0.25, -0.25])
        message.properties[.id(0x6611)] = .multipleCurrency([10_000, -10_000])
        message.properties[.id(0x6612)] = .multipleFloatingTime([1.0, 2.0])
        message.properties[.id(0x6613)] = .multipleInteger64([3, -3])
        message.properties[.id(0x6614)] = .multipleString(["one", "", "три"])
        message.properties[.id(0x6615)] = .multipleTime([date, date.addingTimeInterval(1)])
        message.properties[.id(0x6616)] = .multipleGuid([guid, GUID.null])
        message.properties[.id(0x6617)] = .multipleBinary([Data([1]), Data(), Data([2, 3])])
        message.properties[.id(0x6618)] = .raw(type: PropertyType.boolean.rawValue, data: Data([1]))
        message.properties[.id(0x6619)] = .raw(type: PropertyType.binary.rawValue, data: Data([9, 8]))
        message.properties.setValue(.integer32(7), for: .id(0x661A), flags: [.mandatory, .readable])

        let file = try write(message)
        func value(_ id: UInt16) throws -> MessageProperty.Value? {
            return try file.property(id: id)?.value()
        }
        guard case .integer16(-2)? = try value(0x6600), case .integer32(-3)? = try value(0x6601),
              case .floating32(1.5)? = try value(0x6602), case .floating64(-2.25)? = try value(0x6603),
              case .currency(12345)? = try value(0x6604), case .floatingTime(45000.5)? = try value(0x6605),
              case .errorCode(0x8004_010F)? = try value(0x6606), case .boolean(true)? = try value(0x6607),
              case .integer64(-4)? = try value(0x6608), case .string("Grüße 👋")? = try value(0x6609),
              case .time(date)? = try value(0x660A), case .guid(guid)? = try value(0x660B),
              case .binary(Data([1, 2, 3, 0, 4]))? = try value(0x660C),
              case .multipleInteger16([1, -1])? = try value(0x660D), case .multipleInteger32([2, -2])? = try value(0x660E),
              case .multipleFloating32([0.5, -0.5])? = try value(0x660F), case .multipleFloating64([0.25, -0.25])? = try value(0x6610),
              case .multipleCurrency([10_000, -10_000])? = try value(0x6611), case .multipleFloatingTime([1.0, 2.0])? = try value(0x6612),
              case .multipleInteger64([3, -3])? = try value(0x6613), case .multipleString(["one", "", "три"])? = try value(0x6614),
              case .multipleTime([date, date.addingTimeInterval(1)])? = try value(0x6615),
              case .multipleGuid([guid, GUID.null])? = try value(0x6616),
              case .multipleBinary([Data([1]), Data(), Data([2, 3])])? = try value(0x6617),
              case .boolean(true)? = try value(0x6618), case .binary(Data([9, 8]))? = try value(0x6619),
              case .integer32(7)? = try value(0x661A) else {
            return XCTFail("\(file)")
        }

        XCTAssertEqual([.mandatory, .readable], file.property(id: 0x661A)?.flags)
        XCTAssertEqual(MsgFileWriter.Properties.defaultFlags, file.property(id: 0x6600)?.flags)

        // Entries are in ID order, and the Unicode flag is added because the message has PtypString values.
        let ids = file.properties.map(\.id)
        XCTAssertEqual(ids.sorted(), ids)
        guard case .integer32(0x0004_0000)? = try value(PropertyId.tagStoreSupportMask.rawValue) else {
            return XCTFail("No PidTagStoreSupportMask")
        }
    }

    func testRecipientsAttachmentsAndEmbeddedMessages() throws {
        var inner = MsgFileWriter()
        inner[.tagSubject] = .string("Inner")
        var innerRecipient = MsgFileWriter.Properties()
        innerRecipient[.tagDisplayName] = .string("Inner Recipient")
        inner.recipients = [innerRecipient]
        var innerAttachment = MsgFileWriter.Properties()
        innerAttachment[.tagAttachMethod] = .integer32(AttachMethod.byValue.rawValue)
        innerAttachment[.tagAttachLongFilename] = .string("inner.txt")
        innerAttachment[.tagAttachDataBinary] = .binary(Data("inner".utf8))
        inner.attachments = [innerAttachment]

        var message = MsgFileWriter()
        message[.tagSubject] = .string("Outer")
        message.recipients = (0..<20).map { index in
            var recipient = MsgFileWriter.Properties()
            recipient[.tagRowid] = .integer32(Int32(index))
            recipient[.tagDisplayName] = .string("Recipient \(index)")
            return recipient
        }

        var file = MsgFileWriter.Properties()
        file[.tagAttachMethod] = .integer32(AttachMethod.byValue.rawValue)
        file[.tagAttachLongFilename] = .string("data.bin")
        file[.tagAttachDataBinary] = .binary(Data(repeating: 7, count: 100_000))

        var embedded = MsgFileWriter.Properties()
        embedded[.tagAttachMethod] = .integer32(AttachMethod.embeddedMessage.rawValue)
        embedded[.tagAttachDataBinary] = .embeddedMessage(inner)

        var custom = MsgFileWriter.Properties()
        custom[.tagAttachMethod] = .integer32(AttachMethod.storage.rawValue)
        var object = CompoundFileWriter.Storage(clsid: customSet)
        object.addStream("Contents", data: Data("custom".utf8))
        custom[.tagAttachDataBinary] = .object(.storage(object))
        message.attachments = [file, embedded, custom]

        let read = try write(message)
        XCTAssertEqual(20, read.header.recipientCount)
        XCTAssertEqual(20, read.header.nextRecipientID)
        XCTAssertEqual(3, read.header.attachmentCount)
        XCTAssertEqual((0..<20).map { "Recipient \($0)" }, read.recipients.map(\.displayName))
        XCTAssertEqual("__recip_version1.0_#00000013", read.recipients[19].storage.name)

        XCTAssertEqual("data.bin", read.attachments[0].name)
        XCTAssertEqual(Data(repeating: 7, count: 100_000), read.attachments[0].attachDataBinary)

        let readInner = try XCTUnwrap(try read.attachments[1].readEmbeddedMessage())
        XCTAssertEqual("Inner", readInner.subject)
        XCTAssertEqual(1, readInner.header.recipientCount)
        XCTAssertEqual(["Inner Recipient"], readInner.recipients.map(\.displayName))
        XCTAssertEqual(Data("inner".utf8), readInner.attachments.first?.attachDataBinary)
        XCTAssertEqual(GUID.null, readInner.storage.clsid)

        let readCustom = try XCTUnwrap(read.attachments[2].customAttachmentStorage)
        XCTAssertEqual(customSet, readCustom.clsid)
        XCTAssertEqual(Data("custom".utf8), try readCustom["Contents"]?.readData())
    }

    func testNamedProperties() throws {
        let names = [
            NamedProperty(set: .common, lid: 0x8580),
            NamedProperty(set: .publicStrings, name: "Keywords"),
            NamedProperty(set: .mapi, lid: 0x0001),
            NamedProperty(set: .internetHeaders, name: "X-Custom-Header"),
            NamedProperty(guid: customSet, name: "Custom"),
            NamedProperty(guid: customSet, lid: 1),
            NamedProperty(set: .appointment, lid: 0x8205),
        ]
        var inner = MsgFileWriter()
        inner[names[0]] = .string("in the embedded message")
        inner[NamedProperty(guid: customSet, name: "Only in the embedded message")] = .boolean(true)

        var message = MsgFileWriter()
        for (index, name) in names.enumerated() {
            message[name] = .integer32(Int32(index))
        }
        var recipient = MsgFileWriter.Properties()
        recipient[names[1]] = .string("recipient")
        message.recipients = [recipient]
        var attachment = MsgFileWriter.Properties()
        attachment[.tagAttachMethod] = .integer32(AttachMethod.embeddedMessage.rawValue)
        attachment[.tagAttachDataBinary] = .embeddedMessage(inner)
        message.attachments = [attachment]

        let file = try write(message)
        let mapping = try XCTUnwrap(file.namedPropertyMapping)
        XCTAssertEqual(names.count + 1, mapping.entries.count)
        XCTAssertEqual(Array(0x8000..<0x8000 + mapping.entries.count).map(UInt16.init), mapping.entries.map(\.id))
        for (index, name) in names.enumerated() {
            guard case .integer32(Int32(index))? = try file.property(name: name)?.value() else {
                return XCTFail("\(name)")
            }
        }
        XCTAssertEqual("recipient", file.recipients[0].getProperty(name: names[1]))
        let embedded = try XCTUnwrap(try file.attachments[0].readEmbeddedMessage())
        XCTAssertEqual("in the embedded message", embedded.getProperty(name: names[0]))
        XCTAssertEqual(true, embedded.getProperty(name: NamedProperty(guid: customSet, name: "Only in the embedded message")))

        // The same names give the same IDs, whatever order they were set in.
        var reversed = MsgFileWriter()
        for (index, name) in names.enumerated().reversed() {
            reversed[name] = .integer32(Int32(index))
        }
        var forward = MsgFileWriter()
        for (index, name) in names.enumerated() {
            forward[name] = .integer32(Int32(index))
        }
        XCTAssertEqual(try forward.data(), try reversed.data())
    }

    // MARK: - Strings

    func testUnicodeMessageDecodesEightBitStrings() throws {
        let windows1251 = String8(bytes: Data([0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2]), codePage: 1251)
        var message = MsgFileWriter()
        message[.tagSubject] = .string("Unicode")
        message[.tagBody] = .string8(windows1251)
        message.properties[.id(0x6600)] = .multipleString8([windows1251])
        var recipient = MsgFileWriter.Properties()
        recipient[.tagDisplayName] = .string8(String8(bytes: Data("Sam".utf8), codePage: 1252))
        message.recipients = [recipient]

        let file = try write(message)
        guard case .string("Привет")? = try value(file, .tagBody),
              case .multipleString(["Привет"])? = try file.property(id: 0x6600)?.value(),
              case .string("Sam")? = try value(file.recipients[0], .tagDisplayName) else {
            return XCTFail("\(file)")
        }
    }

    func testStoreSupportMaskKeepsItsOtherFlags() throws {
        var message = MsgFileWriter()
        message[.tagStoreSupportMask] = .integer32(0x0000_0001)
        message[.tagSubject] = .string("Unicode")
        let file = try write(message)
        guard case .integer32(0x0004_0001)? = try value(file, .tagStoreSupportMask) else {
            return XCTFail("\(file)")
        }
    }

    func testNonUnicodeMessageKeepsEightBitStrings() throws {
        var message = MsgFileWriter()
        message[.tagSubject] = .string8(String8(bytes: Data("8-bit".utf8), codePage: 1252))
        message[.tagMessageCodepage] = .integer32(1252)
        let file = try write(message)
        XCTAssertNil(file.property(.tagStoreSupportMask))
        XCTAssertEqual(PropertyType.string8, file.property(.tagSubject)?.type)
        XCTAssertEqual("8-bit", file.subject)
    }

    func testEmptyStrings() throws {
        var message = MsgFileWriter()
        message[.tagSubject] = .string("")
        var eightBit = MsgFileWriter()
        eightBit[.tagSubject] = .string8(String8(bytes: Data(), codePage: 1252))
        for message in [message, eightBit] {
            let file = try write(message)
            XCTAssertEqual("", file.subject)
        }
    }

    // MARK: - Errors

    func testInvalidRawValues() {
        for (type, data) in [(PropertyType.integer32.rawValue, Data(count: 9)), (PropertyType.multipleBinary.rawValue, Data()),
                             (PropertyType.objectOrEmbeddedTable.rawValue, Data())] {
            var message = MsgFileWriter()
            message.properties[.id(0x6600)] = .raw(type: type, data: data)
            XCTAssertThrowsError(try message.data()) { error in
                XCTAssertEqual(MsgFileWriterError.invalidRawValue(tag: 0x6600_0000 | UInt32(type)), error as? MsgFileWriterError)
            }
        }
    }

    func testTooManyRecipientsAndAttachments() {
        var message = MsgFileWriter()
        message.recipients = Array(repeating: MsgFileWriter.Properties(), count: 2049)
        XCTAssertThrowsError(try message.data()) { error in
            XCTAssertEqual(MsgFileWriterError.tooManyRecipients(2049), error as? MsgFileWriterError)
        }

        message.recipients = []
        message.attachments = Array(repeating: MsgFileWriter.Properties(), count: 2049)
        XCTAssertThrowsError(try message.data()) { error in
            XCTAssertEqual(MsgFileWriterError.tooManyAttachments(2049), error as? MsgFileWriterError)
        }
    }

    func testProperties() {
        var properties = MsgFileWriter.Properties()
        XCTAssertTrue(properties.isEmpty)
        let name = NamedProperty(set: .common, lid: 0x8580)
        properties[name] = .boolean(true)
        properties[.tagSubject] = .string("Subject")
        properties.setValue(.integer32(1), for: .id(0x0017), flags: [.readable])
        XCTAssertEqual([.id(0x0017), .id(0x0037), .name(name)], properties.keys)
        XCTAssertEqual(3, properties.count)

        // Setting a value keeps the property's flags.
        properties[.id(0x0017)] = .integer32(2)
        XCTAssertEqual([.readable], properties.flags(for: .id(0x0017)))
        properties[.tagSubject] = nil
        XCTAssertNil(properties[.tagSubject])
        XCTAssertNil(properties.flags(for: .id(0x0037)))
        XCTAssertEqual(2, properties.count)
    }

    // MARK: - Copying

    /// Every .msg file in the test resources that can be read: copying it and writing the copy must give a file that checks
    /// clean and has the same properties, and copying that file must give the same bytes.
    func testCopyingFiles() throws {
        let resources = try XCTUnwrap(Bundle.module.resourceURL)
        let names = try FileManager.default.contentsOfDirectory(atPath: resources.path).filter { $0.hasSuffix(".msg") }.sorted()
        var copied = 0
        for name in names {
            let data = try Data(contentsOf: resources.appendingPathComponent(name))
            guard let original = try? MsgFile(data: data), let copy = try? MsgFileWriter(copying: original) else {
                continue
            }

            let written = try copy.data()
            XCTAssertEqual([], try FileCheck(data: written).problems.map(\.description), name)
            let read = try MsgFile(data: written)
            var differences = [String]()
            compare(original, read, path: "", differences: &differences)
            XCTAssertEqual([], differences, name)
            XCTAssertEqual(written, try MsgFileWriter(copying: read).data(), name)
            copied += 1
        }
        XCTAssertGreaterThan(copied, 140)
    }

    private func compare<M: Message>(_ original: M, _ copy: M, path: String, differences: inout [String]) {
        compareProperties(original, copy, path: path, differences: &differences)
        if original.recipients.count != copy.recipients.count || original.attachments.count != copy.attachments.count {
            differences.append("\(path): \(original.recipients.count) recipients and \(original.attachments.count) attachments, copied as \(copy.recipients.count) and \(copy.attachments.count)")
            return
        }
        for (index, (a, b)) in zip(original.recipients, copy.recipients).enumerated() {
            compareProperties(a, b, path: "\(path)/recipient \(index)", differences: &differences)
        }
        for (index, (a, b)) in zip(original.attachments, copy.attachments).enumerated() {
            let attachmentPath = "\(path)/attachment \(index)"
            compareProperties(a, b, path: attachmentPath, differences: &differences)
            if let a = try? a.readEmbeddedMessage() {
                guard let b = try? b.readEmbeddedMessage() else {
                    differences.append("\(attachmentPath): the embedded message wasn't copied")
                    continue
                }
                compare(a, b, path: attachmentPath + "/message", differences: &differences)
            }
        }
    }

    private func compareProperties<O: MessageObject>(_ original: O, _ copy: O, path: String, differences: inout [String]) {
        var seen = Set<String>()
        for property in original.properties {
            let copied: MessageProperty?
            let label: String
            if property.id < 0x8000 {
                copied = copy.property(id: property.id)
                label = "0x" + String(property.id, radix: 16)
            } else if let name = property.namedProperty {
                copied = copy.property(name: name)
                label = "\(name)"
            } else {
                continue
            }
            guard seen.insert(label).inserted else {
                continue
            }
            guard let copiedProperty = copied else {
                differences.append("\(path) \(label): missing")
                continue
            }
            if property.flags != copiedProperty.flags {
                differences.append("\(path) \(label): flags \(property.flags.rawValue), copied as \(copiedProperty.flags.rawValue)")
            }
            if property.type == .time || property.type == .multipleTime {
                if (try? property.rawData()) != (try? copiedProperty.rawData()) {
                    differences.append("\(path) \(label): the time's bytes changed")
                }
                continue
            }
            let a = (try? property.value()).map(comparable) ?? "unreadable"
            let b = (try? copiedProperty.value()).map(comparable) ?? "unreadable"
            if a != b && !(property.type == .objectOrEmbeddedTable) {
                differences.append("\(path) \(label): \(a.prefix(200)), copied as \(b.prefix(200))")
            }
        }
    }

    /// A value as text that's the same for equal values, with 8-bit and Unicode strings alike, and bytes by their hash.
    private func comparable(_ value: MessageProperty.Value?) -> String {
        /// The length and 64-bit FNV-1a hash of the bytes.
        func hex(_ data: Data) -> String {
            var hash: UInt64 = 0xCBF2_9CE4_8422_2325
            data.withUnsafeBytes { bytes in
                for byte in bytes {
                    hash = (hash ^ UInt64(byte)) &* 0x0100_0000_01B3
                }
            }
            return "\(data.count) bytes, \(String(hash, radix: 16))"
        }
        guard let value = value else {
            return "nil"
        }
        switch value {
        case let .string8(value): return "string \(value.string)"
        case let .string(value): return "string \(value)"
        case let .multipleString8(values): return "strings \(values.map(\.string))"
        case let .multipleString(values): return "strings \(values)"
        case let .binary(value): return "binary \(hex(value))"
        case let .multipleBinary(values): return "binaries \(values.map(hex))"
        case let .floating32(value): return "float \(value.bitPattern)"
        case let .floating64(value): return "double \(value.bitPattern)"
        case let .floatingTime(value): return "floating time \(value.bitPattern)"
        case let .multipleFloating32(values): return "floats \(values.map(\.bitPattern))"
        case let .multipleFloating64(values): return "doubles \(values.map(\.bitPattern))"
        case let .multipleFloatingTime(values): return "floating times \(values.map(\.bitPattern))"
        case .object: return "object"
        default: return "\(value)"
        }
    }

    func testCopyingAndChangingAFile() throws {
        let original = try MsgFile(data: try getData(name: "hughbe_Sample"))
        var copy = try MsgFileWriter(copying: original)
        copy[.tagSubject] = .string("Changed")
        copy.attachments.removeAll()
        let file = try write(copy)
        XCTAssertEqual("Changed", file.subject)
        XCTAssertEqual(0, file.attachments.count)
        XCTAssertEqual(original.recipients.count, file.recipients.count)
        XCTAssertEqual(original.body, file.body)
    }
}
