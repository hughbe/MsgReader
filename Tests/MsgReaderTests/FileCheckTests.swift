//
//  FileCheckTests.swift
//
//
//  Created by Hugh Bellamy on 14/12/2026.
//

import CompoundFileReader
import Foundation
import MAPI
@testable import MsgReader
import XCTest

/// `FileCheck` on the .msg files Outlook 97 wrote, which must check clean, on other writers' files, and on Outlook 97's
/// files damaged one field at a time, each of which must give exactly the problems the damage makes.
final class FileCheckTests: XCTestCase {
    private static let properties = PropertyStream.name
    private static let nameid = NamedPropertyMapping.storageName

    private func problems(_ data: Data) throws -> [FileCheck.Problem] {
        return try FileCheck(data: data).problems
    }

    /// The offset of a property's entry in its property stream.
    private func entryOffset(_ property: MessageProperty, headerSize: Int) -> Int {
        return headerSize + property.index * 16
    }

    private func bytes(_ value: UInt32) -> [UInt8] {
        return withUnsafeBytes(of: value.littleEndian, Array.init)
    }

    // MARK: - Clean and real files

    func testOutlook97FilesCheckClean() throws {
        // Bundle's urls(forResourcesWithExtension:subdirectory:) returns [NSURL] on Linux, so list the folder instead.
        let resources = try XCTUnwrap(Bundle.module.resourceURL)
        let names = try FileManager.default.contentsOfDirectory(atPath: resources.path)
            .filter { $0.hasSuffix(".msg") && $0.contains(".00200") }
            .map { String($0.dropLast(".msg".count)) }
        XCTAssertEqual(27, names.count)
        for name in names {
            let msg = try MsgFile(data: try getData(name: name))
            XCTAssertEqual([], msg.check().problems.map(\.description), name)
            XCTAssertTrue(msg.check().isValid, name)
        }
    }

    func testOtherWritersFiles() throws {
        // jotlmsg numbers attachments in lowercase hex.
        XCTAssertTrue(try problems(try getData(name: "many-attachments")).contains(
            FileCheck.Problem(.wrongStorageName("__attach_version1.0_#0000000a", expected: "__attach_version1.0_#0000000A"), at: .message)
        ))

        // A Next Attachment ID in a message without attachments, and empty strings stored as empty streams, which Outlook
        // 2003 to 2010 can't open.
        let event = try problems(try getData(name: "event"))
        XCTAssertTrue(event.contains(FileCheck.Problem(.wrongHeaderValue(field: "Next Attachment ID", stored: 1, expected: 0), at: .message)))
        XCTAssertTrue(event.contains { $0.kind == .emptyString })

        // A property stream 4 bytes past its last whole entry, and directory entries left behind.
        let email = try problems(try getData(name: "EmailWithAttachments"))
        XCTAssertTrue(email.contains(FileCheck.Problem(.partialRecord(stream: Self.properties, size: 580), at: .message)))
        XCTAssertTrue(email.contains { problem in
            if case .compoundFile(.unallocatedEntryNotEmpty) = problem.kind { return problem.location == .compoundFile }
            return false
        }, "\(email)")

        // An embedded message's PidTagAttachDataObject entry with 0x80000000 in its Reserved field.
        XCTAssertTrue(try problems(try getData(name: "MsgViewer_test")).contains { problem in
            problem.kind == .wrongEntryValue(field: "Reserved", stored: 0x8000_0001, expected: 0x01) && problem.property == 0x3701
        })
    }

    func testDescription() throws {
        let problem = FileCheck.Problem(.wrongValueSize(expected: 13, actual: 7), at: .storage("__recip_version1.0_#00000000"), property: 0x3001)
        XCTAssertEqual("storage __recip_version1.0_#00000000, property 0x3001: the value is 7 bytes, but its entry says 13 ([MS-OXMSG] 2.4.2.2, 2.1.4.2.1)",
                       problem.description)
        XCTAssertEqual("message: \\u{5}SummaryInformation isn't one [MS-OXMSG] defines here ([MS-OXMSG] 2.2.1, 2.2.2, 2.3)",
                       FileCheck.Problem(.unexpectedEntry("\u{05}SummaryInformation"), at: .message).description)
        XCTAssertEqual("the entry's Size is 0x00000007, not 0xFFFFFFFF",
                       FileCheck.Kind.wrongEntryValue(field: "Size", stored: 7, expected: 0xFFFF_FFFF).description)
        XCTAssertEqual("isn't in name-to-ID bucket 3, but in bucket 5",
                       FileCheck.Kind.namedPropertyMap(.notInHashTable(bucket: 3, foundIn: 5)).description)
        XCTAssertNil(FileCheck.Problem(.unreadable("x"), at: .message).section)
    }

    func testEntryNames() {
        XCTAssertEqual("__properties_version1.0", MsgFile.EntryNames.propertyStream)
        XCTAssertEqual("__nameid_version1.0", MsgFile.EntryNames.namedPropertyMapping)
        XCTAssertEqual("__recip_version1.0_", MsgFile.EntryNames.recipientPrefix)
        XCTAssertEqual("__attach_version1.0_", MsgFile.EntryNames.attachmentPrefix)
        XCTAssertEqual("__substg1.0_3701000D", MsgFile.EntryNames.embeddedMessage)
    }

    // MARK: - Headers and property streams

    func testHeader() throws {
        let data = try getData(name: "recipients.00200024")
        XCTAssertEqual([], try problems(data))

        // Reserved, then Recipient Count, then Next Attachment ID in a message with no attachments.
        XCTAssertEqual([FileCheck.Problem(.notZero(field: "Reserved", value: 7), at: .message)],
                       try problems(try patch(data, stream: [Self.properties], at: 0, bytes: [7])))
        XCTAssertEqual([FileCheck.Problem(.notZero(field: "Reserved", value: 0x0900), at: .message)],
                       try problems(try patch(data, stream: [Self.properties], at: 25, bytes: [9])))
        XCTAssertEqual([FileCheck.Problem(.wrongHeaderValue(field: "Recipient Count", stored: 5, expected: 4), at: .message)],
                       try problems(try patch(data, stream: [Self.properties], at: 16, bytes: bytes(5))))
        XCTAssertEqual([FileCheck.Problem(.wrongHeaderValue(field: "Next Attachment ID", stored: 1, expected: 0), at: .message)],
                       try problems(try patch(data, stream: [Self.properties], at: 12, bytes: bytes(1))))
    }

    func testPropertyEntries() throws {
        let data = try getData(name: "recipients.00200024")
        let msg = try MsgFile(data: data)
        let subject = try XCTUnwrap(msg.property(.tagSubject))
        let flags = try XCTUnwrap(msg.property(.tagMessageFlags))
        XCTAssertEqual(.string8, subject.type)
        XCTAssertEqual(.integer32, flags.type)

        // The subject's entry made a second entry for PidTagMessageFlags. It comes first, so the original is the duplicate. It
        // keeps the subject's Size and Reserved fields, so the 4 bytes after its value aren't 0, and the subject's stream is
        // no property's.
        XCTAssertLessThan(subject.index, flags.index)
        let duplicate = try patch(data, stream: [Self.properties], at: entryOffset(subject, headerSize: 32), bytes: bytes(flags.tag))
        XCTAssertEqual([
            FileCheck.Problem(.notZero(field: "Value Reserved", value: subject.entryValue >> 32), at: .message, property: 0x0E07),
            FileCheck.Problem(.duplicateProperty(index: flags.index), at: .message, property: 0x0E07),
            FileCheck.Problem(.unreferencedStream("__substg1.0_0037001E"), at: .message),
        ], try problems(duplicate))

        // A type MS-OXCDATA doesn't define.
        let invalid = try patch(data, stream: [Self.properties], at: entryOffset(flags, headerSize: 32), bytes: [0x99, 0x00])
        XCTAssertEqual([FileCheck.Problem(.invalidPropertyType(0x0099), at: .message, property: 0x0E07)], try problems(invalid))

        // The bytes after a 4-byte value.
        let padded = try patch(data, stream: [Self.properties], at: entryOffset(flags, headerSize: 32) + 12, bytes: [1])
        XCTAssertEqual([FileCheck.Problem(.notZero(field: "Value Reserved", value: 1), at: .message, property: 0x0E07)], try problems(padded))

        // A string's Size. Outlook 97 counts the NUL it stores in the stream, so the spec's Size, 1 more, is right too.
        let stream = try XCTUnwrap(try CompoundFile(data: data).rootStorage["__substg1.0_0037001E"])
        let size = Int(stream.count)
        let spec = try patch(data, stream: [Self.properties], at: entryOffset(subject, headerSize: 32) + 8, bytes: bytes(UInt32(size + 1)))
        XCTAssertEqual([], try problems(spec))
        let wrong = try patch(data, stream: [Self.properties], at: entryOffset(subject, headerSize: 32) + 8, bytes: bytes(UInt32(size + 5)))
        XCTAssertEqual([FileCheck.Problem(.wrongValueSize(expected: size + 1, actual: size + 5), at: .message, property: 0x0037)],
                       try problems(wrong))

        // A recipient's property stream is checked too.
        let recipient = try XCTUnwrap(msg.recipients.first)
        let displayName = try XCTUnwrap(recipient.properties.first { $0.id == 0x3001 })
        let recipientPath = recipient.storage.name
        let wrongRecipient = try patch(data, stream: [recipientPath, Self.properties], at: entryOffset(displayName, headerSize: 8) + 8,
                                       bytes: bytes(1000))
        XCTAssertEqual(1, try problems(wrongRecipient).count)
        XCTAssertEqual(FileCheck.Location.storage(recipientPath), try problems(wrongRecipient).first?.location)
        XCTAssertEqual(0x3001, try problems(wrongRecipient).first?.property)
    }

    func testEmptyString() throws {
        let data = try getData(name: "recipients.00200024")
        let subject = try XCTUnwrap(try MsgFile(data: data).property(.tagSubject))
        let empty = try setSize(try patch(data, stream: [Self.properties], at: entryOffset(subject, headerSize: 32) + 8, bytes: bytes(1)),
                                stream: ["__substg1.0_0037001E"], to: 0)
        XCTAssertEqual([FileCheck.Problem(.emptyString, at: .message, property: 0x0037)], try problems(empty))
    }

    func testUnicodeState() throws {
        // A Unicode message whose PidTagStoreSupportMask loses STORE_UNICODE_OK: each of its strings, and its recipients' and
        // attachments', is then the wrong type.
        let data = try getData(name: "SimpleMessage")
        let msg = try MsgFile(data: data)
        let mask = try XCTUnwrap(msg.properties.first { $0.id == 0x340D })
        XCTAssertNotEqual(0, mask.entryValue & 0x0004_0000)
        let before = try problems(data)
        XCTAssertFalse(before.contains { if case .wrongPropertyType = $0.kind { return true } else { return false } })

        let cleared = UInt32(truncatingIfNeeded: mask.entryValue) & ~0x0004_0000
        let after = try problems(try patch(data, stream: [Self.properties], at: entryOffset(mask, headerSize: 32) + 8, bytes: bytes(cleared)))
        let wrongTypes = after.filter { if case .wrongPropertyType = $0.kind { return true } else { return false } }
        let strings = msg.properties.filter { $0.type == .string }
        XCTAssertGreaterThan(strings.count, 3)
        for string in strings {
            XCTAssertTrue(wrongTypes.contains(FileCheck.Problem(.wrongPropertyType(expected: 0x001E, actual: 0x001F), at: .message, property: string.id)))
        }
        XCTAssertTrue(wrongTypes.contains { $0.location != .message }, "recipients' strings are checked too")
        XCTAssertEqual(Set(before), Set(after.filter { !wrongTypes.contains($0) }))
    }

    // MARK: - Multiple-valued properties

    func testMultipleValuedProperties() throws {
        let data = try getData(name: "property_types.00200024")
        XCTAssertEqual([], try problems(data))

        // A length that isn't its value stream's size, and a value without its NUL.
        let strings = "__substg1.0_7C10101E"
        let value0 = try XCTUnwrap(try CompoundFile(data: data).rootStorage[strings + "-00000000"])
        let wrongLength = try patch(data, stream: [strings], at: 0, bytes: bytes(UInt32(value0.count + 3)))
        XCTAssertEqual([FileCheck.Problem(.wrongValueSize(expected: Int(value0.count), actual: Int(value0.count) + 3), at: .message, property: 0x7C10)],
                       try problems(wrongLength))
        let unterminated = try patch(data, stream: [strings + "-00000000"], at: Int(value0.count) - 1, bytes: [0x41])
        XCTAssertEqual([FileCheck.Problem(.unterminatedString(index: 0), at: .message, property: 0x7C10)], try problems(unterminated))

        // A binary length's Reserved field.
        let binaries = "__substg1.0_7C131102"
        XCTAssertEqual([FileCheck.Problem(.notZero(field: "Length Reserved", value: 2), at: .message, property: 0x7C13)],
                       try problems(try patch(data, stream: [binaries], at: 4, bytes: [2])))

        // A fixed length stream that ends partway through a value, so its entry's Size is wrong too.
        let integers = "__substg1.0_7C0D1003"
        let count = Int(try XCTUnwrap(try CompoundFile(data: data).rootStorage[integers]).count)
        XCTAssertEqual([
            FileCheck.Problem(.wrongValueSize(expected: count - 1, actual: count), at: .message, property: 0x7C0D),
            FileCheck.Problem(.partialRecord(stream: integers, size: count - 1), at: .message, property: 0x7C0D),
        ], try problems(try setSize(data, stream: [integers], to: UInt32(count - 1))))
    }

    // MARK: - Named property mapping

    func testNamedPropertyMapping() throws {
        let data = try getData(name: "named_properties.00200024")
        XCTAssertEqual([], try problems(data))
        let mapping = try XCTUnwrap(try MsgFile(data: data).namedPropertyMapping)
        XCTAssertEqual(3, mapping.entries.count)
        let stringEntry = try XCTUnwrap(mapping.entries.first { $0.property.name != nil })
        let numericEntry = try XCTUnwrap(mapping.entries.first { $0.property.name == nil })
        let location = FileCheck.Location.storage(Self.nameid)
        let entries = [Self.nameid, "__substg1.0_00030102"]
        func mapProblems(_ damaged: Data) throws -> [FileCheck.NamedPropertyProblem] {
            // The message's property with the damaged entry's ID may be unmapped too.
            return try problems(damaged).compactMap { problem in
                guard case let .namedPropertyMap(mapProblem) = problem.kind else {
                    return nil
                }
                XCTAssertEqual(location, problem.location)
                return mapProblem
            }
        }

        // A Property Index that isn't its entry's position: its record in the name-to-ID streams, which holds the same Index
        // and Kind Information, is then no longer the entry's.
        let moved = try problems(try patch(data, stream: entries, at: numericEntry.index * 8 + 6, bytes: [9]))
        XCTAssertTrue(moved.contains(FileCheck.Problem(.namedPropertyMap(.propertyIndexNotPosition(propertyIndex: 9)), at: location,
                                                       property: numericEntry.id)), "\(moved)")
        XCTAssertTrue(moved.contains { if case .namedPropertyMap(.hashRecordWithoutEntry) = $0.kind { return true } else { return false } })

        // A GUID index past the GUID stream.
        let guid = try mapProblems(try patch(data, stream: entries, at: numericEntry.index * 8 + 4, bytes: [0xFE, 0x00]))
        XCTAssertTrue(guid.contains(.guidNotInStream(guidIndex: 0x7F)), "\(guid)")

        // A string offset 2 bytes on: unaligned, and its length is then read from the wrong bytes.
        let offset = stringEntry.nameIdentifierOrStringOffset + 2
        let unaligned = try mapProblems(try patch(data, stream: entries, at: stringEntry.index * 8, bytes: bytes(offset)))
        XCTAssertTrue(unaligned.contains(.stringNotAligned(offset: offset)) || unaligned.contains(.stringNotInStream(offset: offset)), "\(unaligned)")

        // The same name twice.
        let twice = try patch(data, stream: entries, at: stringEntry.index * 8, bytes: bytes(numericEntry.nameIdentifierOrStringOffset)
                              + [UInt8(numericEntry.guidIndex << 1 & 0xFF), UInt8(numericEntry.guidIndex >> 7)])
        let duplicate = try mapProblems(twice)
        XCTAssertTrue(duplicate.contains(.duplicateName(of: min(numericEntry.id, stringEntry.id))), "\(duplicate)")

        // Each name-to-ID record changed in turn: its entry isn't found in its stream, and the record is no entry's.
        let storage = try XCTUnwrap(try CompoundFile(data: data).rootStorage[Self.nameid])
        let hashStreams = storage.orderedChildren.filter { $0.name.hasPrefix("__substg1.0_10") }
        XCTAssertEqual(3, hashStreams.reduce(0) { $0 + Int($1.count) / 8 })
        for stream in hashStreams {
            let bucket = Int(UInt32(stream.name.dropFirst("__substg1.0_".count).prefix(4), radix: 16)! - 0x1000)
            let damaged = try mapProblems(try patch(data, stream: [Self.nameid, stream.name], at: 0, bytes: [0xAA]))
            XCTAssertEqual(2, damaged.count, "\(damaged)")
            XCTAssertTrue(damaged.contains(.notInHashTable(bucket: bucket, foundIn: nil)), "\(damaged)")
            XCTAssertTrue(damaged.contains { if case .hashRecordWithoutEntry(bucket, _, _) = $0 { return true } else { return false } })
        }
    }

    func testMissingNamedPropertyStream() throws {
        // Without its entry stream, the mapping can't be read at all.
        let data = try getData(name: "named_properties.00200024")
        let damaged = try problems(try setSize(data, stream: [Self.nameid, "__substg1.0_00030102"], to: 4))
        XCTAssertTrue(damaged.contains(FileCheck.Problem(.namedPropertyMap(.partialRecord(stream: "__substg1.0_00030102", size: 4)),
                                                         at: .storage(Self.nameid))), "\(damaged)")
    }
}
