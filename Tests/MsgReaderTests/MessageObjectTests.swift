//
//  MessageObjectTests.swift
//
//  Tests of the property-level API (MessageObject, MessageProperty, NamedPropertyMapping, MessageHeader), of
//  check(), and of reading damaged files.
//

import CompoundFileReader
import Foundation
import MAPI
import MsgReader
import XCTest

final class MessageObjectTests: XCTestCase {
    // MARK: - Decoding

    func testString8UsesWindows1252WithoutACodePage() throws {
        // charset.msg has no PidTagMessageCodepage or PidTagInternetCodepage, and its 8-bit body has 0x85 (an
        // ellipsis in Windows-1252). 1.x decoded it as ASCII and returned nil.
        let msg = try MsgFile(data: try getData(name: "charset"))
        XCTAssertEqual(1252, msg.string8CodePage)
        XCTAssertEqual("This email contains an email\u{2026} Email-ception!!!\n\n", msg.body)
    }

    /// A PtypString8 value keeps its bytes and the code page it was decoded with, so it can be decoded again with another.
    func testString8Value() throws {
        let msg = try MsgFile(data: try getData(name: "charset"))
        let property = try XCTUnwrap(msg.property(.tagBody))
        XCTAssertEqual(.string8, property.type)
        guard case let .string8(body)? = try property.value() else {
            return XCTFail("Expected PtypString8")
        }
        XCTAssertEqual(1252, body.codePage)
        XCTAssertEqual(msg.body, body.string)
        XCTAssertEqual(try property.rawData().prefix { $0 != 0 }, body.bytes)
        XCTAssertEqual("This email contains an email\u{2026} Email-ception!!!\n\n", body.string)
        XCTAssertEqual("This email contains an email\u{E0} Email-ception!!!\n\n", body.string(codePage: 437))
    }

    func testAccessorsReadTheStoredType() throws {
        // PidTagMessageSize and PidTagMessageSizeExtended share ID 0x0E08: a file stores one of them.
        let msg = try MsgFile(data: try getData(name: "EmailWithAttachments"))
        guard case .integer32(91238)? = try msg.property(.tagMessageSize)?.value() else {
            return XCTFail("Expected PtypInteger32 91238")
        }
        XCTAssertEqual(91238, msg.messageSize)
        XCTAssertNil(msg.messageSizeExtended)

        // PidTagBodyHtml is stored as PtypString8 here, but MAPI's accessor asks for Data: the string's bytes.
        let qwerty = try MsgFile(data: try getData(name: "qwerty_3"))
        XCTAssertEqual(.string8, qwerty.property(.tagBodyHtml)?.type)
        XCTAssertTrue(String(decoding: try XCTUnwrap(qwerty.bodyHtml), as: UTF8.self).hasPrefix("<!DOCTYPE HTML PUBLIC"))
    }

    func testEmbeddedMessageAttachment() throws {
        let msg = try MsgFile(data: try getData(name: "complete"))
        let attachment = msg.attachments[0]
        XCTAssertEqual(.embeddedMessage, attachment.attachMethod)

        // Its PidTagAttachDataObject is a storage: the embedded message, not bytes.
        XCTAssertNil(attachment.attachDataBinary)
        let property = try XCTUnwrap(attachment.property(id: 0x3701))
        XCTAssertEqual(.objectOrEmbeddedTable, property.type)
        XCTAssertEqual("__substg1.0_3701000D", property.streamName)
        guard case let .object(storage)? = try property.value() else {
            return XCTFail("Expected an object value")
        }
        XCTAssertTrue(storage.isStorage)
        XCTAssertThrowsError(try property.rawData()) { error in
            XCTAssertEqual(.notAStream(name: "__substg1.0_3701000D"), error as? MsgReadError)
        }
        XCTAssertThrowsError(try property.openStream()) { error in
            XCTAssertEqual(.notAStream(name: "__substg1.0_3701000D"), error as? MsgReadError)
        }
        XCTAssertNil(try attachment.openDataStream())

        let embedded = try XCTUnwrap(try attachment.readEmbeddedMessage())
        XCTAssertEqual(storage.name, embedded.storage.name)
        XCTAssertEqual(embedded.recipients.count, Int(embedded.header.recipientCount))
        XCTAssertEqual(embedded.attachments.count, Int(embedded.header.attachmentCount))
    }

    // MARK: - Raw properties

    func testRawProperties() throws {
        let msg = try MsgFile(data: try getData(name: "EmailWithAttachments"))
        XCTAssertFalse(msg.properties.isEmpty)
        XCTAssertEqual(Array(msg.properties.indices), msg.properties.map(\.index))

        let fixed = try XCTUnwrap(msg.property(.tagMessageSize))
        XCTAssertEqual(0x0E080003, fixed.tag)
        XCTAssertEqual(0x0E08, fixed.id)
        XCTAssertEqual(0x0003, fixed.rawType)
        XCTAssertEqual(.tagMessageSize, fixed.propertyId)
        XCTAssertTrue(fixed.isFixedLength)
        XCTAssertNil(fixed.streamName)
        XCTAssertNil(fixed.namedProperty)
        XCTAssertEqual(91238, fixed.entryValue & 0xFFFFFFFF)
        // rawData() is the value's own bytes; entryValue is the entry's whole 8-byte value field.
        XCTAssertEqual(Data([0x66, 0x64, 0x01, 0x00]), try fixed.rawData())

        // A string's raw data is its stream, terminator included; its value is not.
        let subject = try XCTUnwrap(msg.property(.tagSubject))
        XCTAssertFalse(subject.isFixedLength)
        XCTAssertEqual(String(format: "__substg1.0_%08X", subject.tag), subject.streamName)
        guard case let .string(text)? = try subject.value() else {
            return XCTFail("Expected a string value")
        }
        XCTAssertEqual(msg.subject, text)
        XCTAssertFalse(text.hasSuffix("\0"))
        let raw = try subject.rawData()
        XCTAssertGreaterThanOrEqual(raw.count, text.utf16.count)
    }

    func testOpenStreamReadsValuesInPieces() throws {
        let msg = try MsgFile(data: try getData(name: "EmailWithAttachments"))
        var checked = 0
        for attachment in msg.attachments {
            guard let data = attachment.attachDataBinary else {
                XCTAssertNil(try attachment.openDataStream())
                continue
            }

            let stream = try XCTUnwrap(try attachment.openDataStream())
            XCTAssertEqual(data.count, stream.count)
            XCTAssertEqual(data, stream.readData())
            for offset in stride(from: 0, to: data.count, by: max(1, data.count / 7)) {
                let count = min(100, data.count - offset)
                XCTAssertEqual(data[data.startIndex + offset ..< data.startIndex + offset + count],
                               try stream.readData(offset: offset, count: count))
            }
            checked += 1
        }
        XCTAssertGreaterThan(checked, 0)

        // A fixed-length value is in its entry: it has no stream.
        XCTAssertNil(try msg.property(id: 0x0E08)?.openStream())
        XCTAssertEqual(msg.subject.map { Data($0.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }) },
                       try msg.property(id: 0x0037)?.openStream()?.readData())
    }

    func testNamedPropertyGivenSeveralIDs() throws {
        // complete.msg's mapping gives PidLidAgingDontAgeMe seven IDs, and its properties use more than one.
        let msg = try MsgFile(data: try getData(name: "complete"))
        let mapping = try XCTUnwrap(msg.namedPropertyMapping)
        XCTAssertEqual(7, mapping.entries.count)
        XCTAssertEqual([0x8000, 0x8001, 0x8002, 0x8003, 0x8004, 0x8005, 0x8006], mapping.ids(of: .lidAgingDontAgeMe))
        XCTAssertEqual(0x8000, mapping.id(of: .lidAgingDontAgeMe))
        XCTAssertEqual(.lidAgingDontAgeMe, mapping.property(id: 0x8003))
        XCTAssertEqual(false, msg.agingDontAgeMe)
        XCTAssertEqual(.lidAgingDontAgeMe, msg.property(name: .lidAgingDontAgeMe)?.namedProperty)

        let duplicates = msg.check().problems.filter { problem in
            if case .namedPropertyMap(.duplicateName) = problem.kind { return true }
            return false
        }
        XCTAssertEqual((0x8001...0x8006).map {
            FileCheck.Problem(.namedPropertyMap(.duplicateName(of: 0x8000)), at: .storage("__nameid_version1.0"), property: $0)
        }, duplicates)
    }

    // MARK: - check()

    func testCheckReportsUnexpectedEntries() throws {
        let msg = try MsgFile(data: try getData(name: "attachments"))
        let unexpected = msg.check().problems.filter { problem in
            if case .unexpectedEntry = problem.kind { return true }
            return false
        }
        XCTAssertEqual([
            "message: \\u{5}SummaryInformation isn't one [MS-OXMSG] defines here ([MS-OXMSG] 2.2.1, 2.2.2, 2.3)",
            "message: \\u{5}DocumentSummaryInformation isn't one [MS-OXMSG] defines here ([MS-OXMSG] 2.2.1, 2.2.2, 2.3)",
        ], unexpected.map(\.description))
    }

    func testCheckReportsUnmappedNamedProperty() throws {
        let msg = try MsgFile(data: try getData(name: "qwerty_3"))
        XCTAssertTrue(msg.check().problems.contains(FileCheck.Problem(.unmappedNamedProperty, at: .message, property: 0x8A5C)))
        XCTAssertNil(msg.property(id: 0x8A5C)?.namedProperty)
    }

    // MARK: - Damaged files

    func testUnreadableNamedPropertyEntry() throws {
        // Make the first entry a string name whose offset is far outside the string stream. 1.x crashed.
        let data = try getData(name: "complete")
        let entryStream = ["__nameid_version1.0", "__substg1.0_00030102"]
        var damaged = try patch(data, stream: entryStream, at: 0, bytes: [0xF0, 0xFF, 0xFF, 0x7F])
        damaged = try patch(damaged, stream: entryStream, at: 4, bytes: [0x07, 0x00])

        let msg = try MsgFile(data: damaged)
        let mapping = try XCTUnwrap(msg.namedPropertyMapping)
        XCTAssertEqual([0], mapping.unreadableEntries)
        XCTAssertEqual(6, mapping.entries.count)
        XCTAssertNil(mapping.property(id: 0x8000))
        XCTAssertTrue(msg.check().problems.contains(
            FileCheck.Problem(.namedPropertyMap(.stringNotInStream(offset: 0x7FFF_FFF0)), at: .storage("__nameid_version1.0"), property: 0x8000)
        ))
    }

    func testUnreadableRecipientIsLeftOut() throws {
        // A recipient's property stream must have at least its 8-byte header.
        let data = try getData(name: "EmailWithAttachments")
        let original = try MsgFile(data: data)
        XCTAssertGreaterThanOrEqual(original.recipients.count, 1)
        let name = original.recipients[0].storage.name

        let msg = try MsgFile(data: try setSize(data, stream: [name, "__properties_version1.0"], to: 4))
        XCTAssertEqual(original.recipients.count - 1, msg.recipients.count)
        XCTAssertFalse(msg.recipients.contains { $0.storage.name == name })
        XCTAssertEqual(original.attachments.count, msg.attachments.count)
        XCTAssertEqual(original.subject, msg.subject)

        let problems = msg.check().problems
        XCTAssertTrue(problems.contains(FileCheck.Problem(.partialRecord(stream: "__properties_version1.0", size: 4), at: .storage(name))),
                      "\(problems)")
    }

    func testDamagedValueIsUnreadableAlone() throws {
        // Empty the subject's stream: its entry still gives the old size, which check() reports, and the other
        // properties still read.
        let data = try getData(name: "EmailWithAttachments")
        let original = try MsgFile(data: data)
        let subject = try XCTUnwrap(original.property(.tagSubject))
        XCTAssertEqual(.string, subject.type)

        let msg = try MsgFile(data: try setSize(data, stream: [try XCTUnwrap(subject.streamName)], to: 0))
        XCTAssertEqual("", msg.subject)
        XCTAssertEqual(original.messageSize, msg.messageSize)
        XCTAssertEqual(original.body, msg.body)
        let problems = msg.check().problems
        XCTAssertTrue(problems.contains(FileCheck.Problem(.emptyString, at: .message, property: 0x0037)), "\(problems)")
        XCTAssertTrue(problems.contains { $0.property == 0x0037 && $0.kind == .wrongValueSize(expected: 2, actual: Int(subject.entryValue & 0xFFFF_FFFF)) },
                      "\(problems)")
    }
}

// MARK: - Patching streams in a compound file

/// Where each byte of a stream is in the file, and where its directory entry keeps its size.
private func locate(_ data: Data, stream path: [String]) throws -> (offsets: (Int) -> Int, size: Int, sizeOffset: Int) {
    let file = try CompoundFile(data: data)
    var storage = file.rootStorage
    for name in path {
        storage = try XCTUnwrap(storage[name], "No \(name)")
    }
    let chain = try storage.sectorChain()
    let mini = storage.usesMiniStream
    let sectorSize = file.sectorSize
    let unitSize = mini ? 64 : sectorSize
    let miniStream = file.miniStreamSectorLocations
    let offsets: (Int) -> Int = { position in
        let unit = Int(chain[position / unitSize])
        if mini {
            let miniPosition = unit * 64 + position % unitSize
            return (Int(miniStream[miniPosition / sectorSize]) + 1) * sectorSize + miniPosition % sectorSize
        }
        return (unit + 1) * sectorSize + position % unitSize
    }
    let perSector = sectorSize / 128
    let id = Int(storage.entryID)
    let directorySector = Int(file.directorySectorLocations[id / perSector])
    return (offsets, Int(storage.count), (directorySector + 1) * sectorSize + (id % perSector) * 128 + 120)
}

/// The file with `bytes` written at `offset` within a stream.
func patch(_ data: Data, stream path: [String], at offset: Int, bytes: [UInt8]) throws -> Data {
    let location = try locate(data, stream: path)
    var result = data
    for (k, byte) in bytes.enumerated() {
        result[location.offsets(offset + k)] = byte
    }
    return result
}

/// The file with a stream's size in its directory entry changed. The size must stay on the same side of the mini
/// stream cutoff, so the stream's sectors stay where they are.
func setSize(_ data: Data, stream path: [String], to size: UInt32) throws -> Data {
    let location = try locate(data, stream: path)
    XCTAssertEqual(location.size < 4096, size < 4096)
    var result = data
    for k in 0..<4 {
        result[location.sizeOffset + k] = UInt8(truncatingIfNeeded: size >> (8 * UInt32(k)))
    }
    return result
}
