//
//  FileCheck.swift
//
//
//  Created by Hugh Bellamy on 14/12/2026.
//

import CompoundFileReader
import DataStream
import Foundation
import MAPI
import WindowsDataTypes

/// Everything wrong with a .msg file, found by reading all of it, for people writing or testing code that writes .msg files.
///
/// Opening a file reads only what's used, and reads past damage where it can. A check reads every storage, stream and property,
/// and lists every way the file breaks [MS-OXMSG], with where it is: the compound file's own problems ([MS-CFB]), the storages
/// and streams each object must and mustn't have, the property streams' headers and entries, every value and its stream, and
/// the named property mapping, including its name-to-ID streams. It's the counterpart of PstReader's `FileCheck`, and reports
/// problems the same way.
///
/// A check never throws for damage, however bad: it lists it. Only a file that isn't a compound file at all throws.
public struct FileCheck: Sendable {
    /// Where a problem is.
    public enum Location: Hashable, CustomStringConvertible, Sendable {
        /// The compound file's own structures: its header, sector chains and directory ([MS-CFB]).
        case compoundFile
        /// The message: the storage at the top of the file.
        case message
        /// A storage under the message, by its path from the top, with "/" between names, such as
        /// "__attach_version1.0_#00000000/__substg1.0_3701000D" for an embedded message.
        case storage(String)

        public var description: String {
            switch self {
            case .compoundFile:
                return "compound file"
            case .message:
                return "message"
            case let .storage(path):
                return "storage \(FileCheck.shown(path))"
            }
        }
    }

    /// What's wrong.
    public enum Kind: Hashable, Sendable {
        /// The compound file breaks [MS-CFB], as `CompoundFile.validate()` reports.
        case compoundFile(CompoundFileWarning)
        /// A structure can't be read, and why.
        case unreadable(String)
        /// A stream or storage [MS-OXMSG] requires isn't there, or is a stream where it must be a storage, or the reverse.
        case missing(String)
        /// A stream or storage [MS-OXMSG] doesn't define here.
        case unexpectedEntry(String)
        /// A value stream ("__substg1.0_...") no property entry refers to: left over from a deleted or changed property, or
        /// added by other software.
        case unreferencedStream(String)
        /// A recipient or attachment storage isn't named for its place: the first is "#00000000", the second "#00000001",
        /// and so on ([MS-OXMSG] 2.2.1, 2.2.2).
        case wrongStorageName(String, expected: String)
        /// More recipient or attachment storages than the 2048 [MS-OXMSG] allows.
        case tooManyStorages(Int)
        /// A property stream header field holds the wrong value.
        case wrongHeaderValue(field: String, stored: UInt64, expected: UInt64)
        /// A field [MS-OXMSG] says to write as 0 isn't 0.
        case notZero(field: String, value: UInt64)
        /// A stream isn't a whole number of its records, such as a property stream that ends partway through an entry.
        case partialRecord(stream: String, size: Int)
        /// A property entry repeats the ID of an earlier one. `index` is its position in the property stream. Readers use the
        /// first.
        case duplicateProperty(index: Int)
        /// A named property ID (0x8000 or more) the named property mapping doesn't name.
        case unmappedNamedProperty
        /// A property type [MS-OXCDATA] doesn't define.
        case invalidPropertyType(UInt16)
        /// A size that doesn't match its value: an entry's Size, which for a string counts its terminating NUL, or a length
        /// stream's entry, against the value's stream.
        case wrongValueSize(expected: Int, actual: Int)
        /// A string value with no characters ([MS-OXMSG] 2.4.2.2).
        case emptyString
        /// A value of a multiple-valued string property that doesn't end with a NUL character ([MS-OXMSG] 2.1.4.2.2).
        case unterminatedString(index: Int)
        /// A string property whose type isn't the one the message's PidTagStoreSupportMask gives: PtypString for a Unicode
        /// message and PtypString8 otherwise ([MS-OXMSG] 2.1.3).
        case wrongPropertyType(expected: UInt16, actual: UInt16)
        /// An entry field holds the wrong value, such as an embedded message's Size, which must be 0xFFFFFFFF.
        case wrongEntryValue(field: String, stored: UInt32, expected: UInt32)
        /// The named property mapping breaks [MS-OXMSG] 2.2.3.
        case namedPropertyMap(NamedPropertyProblem)
    }

    /// How the named property mapping ([MS-OXMSG] 2.2.3) breaks its rules. The cases mirror PstReader's, for MS-PST's
    /// Name-to-ID Map.
    public enum NamedPropertyProblem: Hashable, Sendable {
        /// An entry's GUID index is 0, or 3 or more and past the GUID stream's end ([MS-OXMSG] 2.2.3.1.2.1).
        case guidNotInStream(guidIndex: UInt16)
        /// A string name's offset, or its length, runs past the string stream's end ([MS-OXMSG] 2.2.3.1.3).
        case stringNotInStream(offset: UInt32)
        /// A string name's offset isn't on a 4-byte boundary ([MS-OXMSG] 2.2.3.1.3).
        case stringNotAligned(offset: UInt32)
        /// A string name's length is odd, so it isn't UTF-16 ([MS-OXMSG] 2.2.3.1.3).
        case oddStringLength(offset: UInt32, length: UInt32)
        /// The GUID stream, entry stream or a name-to-ID stream isn't a whole number of records.
        case partialRecord(stream: String, size: Int)
        /// An entry's Property Index isn't its position in the entry stream ([MS-OXMSG] 2.2.3.1.2.1).
        case propertyIndexNotPosition(propertyIndex: UInt16)
        /// Another entry, with this ID, has the same name ([MS-OXMSG] 2.2.3.1.2).
        case duplicateName(of: UInt16)
        /// An entry's record isn't in the name-to-ID stream its name hashes to ([MS-OXMSG] 2.2.3.2). Streams are numbered
        /// 0 to 30, for "__substg1.0_10000102" to "__substg1.0_101E0102". `foundIn` is the stream it's in instead, if any.
        case notInHashTable(bucket: Int, foundIn: Int?)
        /// A name-to-ID record isn't any entry's record: its name identifier or CRC, or its Index and Kind Information,
        /// doesn't match the entry it should be ([MS-OXMSG] 2.2.3.2.4).
        case hashRecordWithoutEntry(bucket: Int, nameIdentifierOrCrc: UInt32, indexAndKind: UInt32)
    }

    /// One way a file breaks [MS-OXMSG].
    public struct Problem: Hashable, CustomStringConvertible, Sendable {
        /// What's wrong.
        public let kind: Kind
        /// Where it is.
        public let location: Location
        /// The property it's in, if it's in one. For the named property mapping, the ID of the entry it's in.
        public let property: UInt16?

        public init(_ kind: Kind, at location: Location, property: UInt16? = nil) {
            self.kind = kind
            self.location = location
            self.property = property
        }

        /// The section of [MS-OXMSG] that gives the rule, if there's one.
        public var section: String? {
            switch kind {
            case .compoundFile, .unreadable:
                return nil
            case let .missing(name):
                if name == PropertyStream.name {
                    return "2.4"
                } else if name == NamedPropertyMapping.storageName {
                    return "2.3"
                } else if NamedPropertyMapping.idToNameStreams.contains(name) {
                    return "2.2.3.1"
                } else if name.contains("-") {
                    return "2.1.4.2.2"
                } else {
                    return "2.1.3, 2.1.4"
                }
            case let .unexpectedEntry(name):
                return name == NamedPropertyMapping.storageName ? "2.2.2.1" : "2.2.1, 2.2.2, 2.3"
            case .unreferencedStream:
                return "2.1.3, 2.1.4"
            case .wrongStorageName, .tooManyStorages:
                return "2.2.1, 2.2.2"
            case .wrongHeaderValue:
                return "2.4.1.1, 2.4.1.2"
            case let .notZero(field, _):
                switch field {
                case "Reserved":
                    return "2.4.1"
                case "Value Reserved":
                    return "2.4.2.1.1"
                default:
                    return "2.1.4.2.1.1"
                }
            case let .partialRecord(stream, _):
                return stream == PropertyStream.name ? "2.4.2" : "2.1.4.1, 2.1.4.2.1"
            case .duplicateProperty:
                return "2.4"
            case .unmappedNamedProperty:
                return "2.2.3.1.2"
            case .invalidPropertyType:
                return "2.4.2.1"
            case .wrongValueSize:
                return "2.4.2.2, 2.1.4.2.1"
            case .emptyString, .wrongEntryValue:
                return "2.4.2.2"
            case .unterminatedString:
                return "2.1.4.2.2"
            case .wrongPropertyType:
                return "2.1.3"
            case let .namedPropertyMap(problem):
                switch problem {
                case .guidNotInStream, .propertyIndexNotPosition:
                    return "2.2.3.1.2.1"
                case .stringNotInStream, .stringNotAligned, .oddStringLength:
                    return "2.2.3.1.3"
                case .partialRecord:
                    return "2.2.3.1.1, 2.2.3.1.2, 2.2.3.2.4"
                case .duplicateName:
                    return "2.2.3.1.2"
                case .notInHashTable, .hashRecordWithoutEntry:
                    return "2.2.3.2"
                }
            }
        }

        public var description: String {
            var s = location.description
            if let property = property {
                s += ", property 0x" + PropertyStream.hex(UInt32(property)).suffix(4)
            }
            s += ": \(kind)"
            if let section = section {
                s += " ([MS-OXMSG] \(section))"
            }
            return s
        }
    }

    /// Every problem found, each once, in the order the check found them.
    public let problems: [Problem]

    /// Whether the check found nothing wrong.
    public var isValid: Bool {
        return problems.isEmpty
    }

    /// Checks the file at `url`. Throws only if it isn't a compound file.
    public init(contentsOf url: URL) throws {
        try self.init(compoundFile: CompoundFile(contentsOf: url))
    }

    /// Checks a file. Throws only if it isn't a compound file.
    public init(data: Data) throws {
        try self.init(compoundFile: CompoundFile(data: data))
    }

    /// Checks the message at the top of a compound file.
    public init(compoundFile: CompoundFile) {
        self.init(storage: compoundFile.rootStorage)
    }

    /// Checks the message in a storage, and the compound file it's in.
    public init(storage: CompoundFileStorage) {
        let checker = Checker(storage)
        checker.run()
        self.problems = checker.problems
    }

    /// A stream or storage name with its control characters shown, such as the 0x05 that starts "\u{05}SummaryInformation".
    static func shown(_ name: String) -> String {
        var result = ""
        for scalar in name.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F {
                result += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}

public extension MsgFile {
    /// Checks the whole file: see `FileCheck`.
    func check() -> FileCheck {
        return FileCheck(storage: propertyStream.storage)
    }
}

extension FileCheck.Kind: CustomStringConvertible {
    /// What's wrong, in words: "the value is 7 bytes, but its entry says 13".
    public var description: String {
        func hex(_ value: UInt64, digits: Int) -> String {
            let text = String(value, radix: 16, uppercase: true)
            return "0x" + String(repeating: "0", count: max(0, digits - text.count)) + text
        }

        switch self {
        case let .compoundFile(warning):
            return warning.description
        case let .unreadable(reason):
            return "can't be read: \(reason)"
        case let .missing(name):
            return "\(FileCheck.shown(name)) is missing, or is a stream where it must be a storage or the reverse"
        case let .unexpectedEntry(name):
            return "\(FileCheck.shown(name)) isn't one [MS-OXMSG] defines here"
        case let .unreferencedStream(name):
            return "\(FileCheck.shown(name)) has no property entry: it may be left from a deleted or changed property"
        case let .wrongStorageName(name, expected):
            return "\(FileCheck.shown(name)) should be named \(FileCheck.shown(expected))"
        case let .tooManyStorages(count):
            return "\(count) recipient or attachment storages, more than the 2048 allowed"
        case let .wrongHeaderValue(field, stored, expected):
            return "the property stream header's \(field) is \(stored), not \(expected)"
        case let .notZero(field, value):
            return "\(field) should be 0 but is \(hex(value, digits: 1))"
        case let .partialRecord(stream, size):
            return "\(FileCheck.shown(stream)) is \(size) bytes, which isn't a whole number of its records"
        case let .duplicateProperty(index):
            return "entry \(index) repeats the ID of an earlier entry, which readers use instead"
        case .unmappedNamedProperty:
            return "a named property ID the named property mapping doesn't name"
        case let .invalidPropertyType(type):
            return "property type \(hex(UInt64(type), digits: 4)) isn't one [MS-OXCDATA] defines"
        case let .wrongValueSize(expected, actual):
            return "the value is \(actual) bytes, but its entry says \(expected)"
        case .emptyString:
            return "an empty string, which should be left out"
        case let .unterminatedString(index):
            return "value \(index) doesn't end with a NUL character"
        case let .wrongPropertyType(expected, actual):
            return "stored as type \(hex(UInt64(actual), digits: 4)), but the message's string type is \(hex(UInt64(expected), digits: 4))"
        case let .wrongEntryValue(field, stored, expected):
            return "the entry's \(field) is \(hex(UInt64(stored), digits: 8)), not \(hex(UInt64(expected), digits: 8))"
        case let .namedPropertyMap(problem):
            return problem.description
        }
    }
}

extension FileCheck.NamedPropertyProblem: CustomStringConvertible {
    /// What's wrong with the named property mapping, in words.
    public var description: String {
        switch self {
        case let .guidNotInStream(guidIndex):
            return "refers to GUID \(guidIndex), which isn't in the GUID stream"
        case let .stringNotInStream(offset):
            return "refers to a name at offset \(offset), which isn't in the string stream"
        case let .stringNotAligned(offset):
            return "the name at offset \(offset) doesn't start on a 4-byte boundary"
        case let .oddStringLength(offset, length):
            return "the name at offset \(offset) is \(length) bytes, an odd length for UTF-16"
        case let .partialRecord(stream, size):
            return "\(FileCheck.shown(stream)) is \(size) bytes, which isn't a whole number of its records"
        case let .propertyIndexNotPosition(propertyIndex):
            return "property index \(propertyIndex) isn't the entry's position"
        case let .duplicateName(id):
            return "names the same property as 0x\(String(id, radix: 16, uppercase: true))"
        case let .notInHashTable(bucket, foundIn):
            return "isn't in name-to-ID bucket \(bucket)" + (foundIn.map { ", but in bucket \($0)" } ?? "")
        case let .hashRecordWithoutEntry(bucket, _, _):
            return "name-to-ID bucket \(bucket) has a record for a name with no entry"
        }
    }
}

extension NamedPropertyMapping {
    static let guidStreamName = "__substg1.0_00020102"
    static let entryStreamName = "__substg1.0_00030102"
    static let stringStreamName = "__substg1.0_00040102"
    static let idToNameStreams: Set<String> = [guidStreamName, entryStreamName, stringStreamName]

    /// [MS-OXMSG] 2.2.3.2.3 The name of name-to-ID stream `bucket` (0 to 30): "__substg1.0_10000102" to "__substg1.0_101E0102".
    static func nameToIdStreamName(bucket: Int) -> String {
        return "__substg1.0_" + PropertyStream.hex(UInt32(0x1000 + bucket) << 16 | 0x0102)
    }
}

private final class Checker {
    private let top: CompoundFileStorage
    private(set) var problems = [FileCheck.Problem]()
    private var seen = Set<FileCheck.Problem>()
    private var mapping: NamedPropertyMapping?

    /// The kinds of object whose properties a property stream holds.
    private enum ObjectKind {
        case message(topLevel: Bool)
        case recipient
        case attachment
    }

    init(_ top: CompoundFileStorage) {
        self.top = top
    }

    private func add(_ kind: FileCheck.Kind, at location: FileCheck.Location, property: UInt16? = nil) {
        let problem = FileCheck.Problem(kind, at: location, property: property)
        if seen.insert(problem).inserted {
            problems.append(problem)
        }
    }

    private static func location(_ path: String) -> FileCheck.Location {
        return path.isEmpty ? .message : .storage(path)
    }

    private static func join(_ path: String, _ name: String) -> String {
        return path.isEmpty ? name : path + "/" + name
    }

    func run() {
        for warning in top.file.validate() {
            add(.compoundFile(warning), at: .compoundFile)
        }

        checkNamedPropertyMapping()
        checkMessage(top, path: "", topLevel: true)
    }

    // MARK: - Objects

    /// [MS-OXMSG] 2.3, 2.2.2.1 A message: its property stream, its properties, and its recipient and attachment storages.
    private func checkMessage(_ storage: CompoundFileStorage, path: String, topLevel: Bool) {
        let location = Checker.location(path)
        guard let stream = readPropertyStream(storage, path: path, kind: topLevel ? .topLevelMessage : .embeddedMessage) else {
            return
        }

        let unicode = Checker.isUnicode(stream)
        var references = checkProperties(stream, path: path, kind: .message(topLevel: topLevel), unicode: unicode)

        var storages: [String: [(index: UInt32?, storage: CompoundFileStorage)]] = [:]
        for child in storage.orderedChildren {
            for prefix in [Recipient.storagePrefix, Attachment.storagePrefix] where child.name.hasPrefix(prefix) && child.isStorage {
                references.names.insert(child.name)
                let suffix = child.name.dropFirst(prefix.count)
                let index = suffix.hasPrefix("#") && suffix.count == 9 ? UInt32(suffix.dropFirst(), radix: 16) : nil
                storages[prefix, default: []].append((index, child))
            }
        }

        var counts = [String: Int]()
        for prefix in [Recipient.storagePrefix, Attachment.storagePrefix] {
            let children = (storages[prefix] ?? []).sorted { ($0.index ?? .max, $0.storage.name) < ($1.index ?? .max, $1.storage.name) }
            counts[prefix] = children.count
            if children.count > 2048 {
                add(.tooManyStorages(children.count), at: location)
            }

            for (position, child) in children.enumerated() {
                let expected = prefix + "#" + PropertyStream.hex(UInt32(position))
                if child.storage.name != expected {
                    add(.wrongStorageName(child.storage.name, expected: expected), at: location)
                }

                let childPath = Checker.join(path, child.storage.name)
                if prefix == Recipient.storagePrefix {
                    checkRecipient(child.storage, path: childPath, unicode: unicode)
                } else {
                    checkAttachment(child.storage, path: childPath, unicode: unicode)
                }
            }
        }

        if let header = stream.header {
            let recipients = counts[Recipient.storagePrefix] ?? 0
            let attachments = counts[Attachment.storagePrefix] ?? 0
            if Int(header.recipientCount) != recipients {
                add(.wrongHeaderValue(field: "Recipient Count", stored: UInt64(header.recipientCount), expected: UInt64(recipients)), at: location)
            }
            if Int(header.attachmentCount) != attachments {
                add(.wrongHeaderValue(field: "Attachment Count", stored: UInt64(header.attachmentCount), expected: UInt64(attachments)), at: location)
            }
            if topLevel && recipients == 0 && header.nextRecipientID != 0 {
                add(.wrongHeaderValue(field: "Next Recipient ID", stored: UInt64(header.nextRecipientID), expected: 0), at: location)
            }
            if topLevel && attachments == 0 && header.nextAttachmentID != 0 {
                add(.wrongHeaderValue(field: "Next Attachment ID", stored: UInt64(header.nextAttachmentID), expected: 0), at: location)
            }
        }

        checkChildren(of: storage, path: path, kind: .message(topLevel: topLevel), references: references)
    }

    /// [MS-OXMSG] 2.2.1 A recipient: its property stream and its properties.
    private func checkRecipient(_ storage: CompoundFileStorage, path: String, unicode: Bool) {
        guard let stream = readPropertyStream(storage, path: path, kind: .recipientOrAttachment) else {
            return
        }

        let references = checkProperties(stream, path: path, kind: .recipient, unicode: unicode)
        checkChildren(of: storage, path: path, kind: .recipient, references: references)
    }

    /// [MS-OXMSG] 2.2.2 An attachment: its property stream and properties, and the message it holds if it's an embedded
    /// message (2.2.2.1). A custom attachment storage's contents are its application's (2.2.2.2), so they aren't checked.
    private func checkAttachment(_ storage: CompoundFileStorage, path: String, unicode: Bool) {
        guard let stream = readPropertyStream(storage, path: path, kind: .recipientOrAttachment) else {
            return
        }

        let references = checkProperties(stream, path: path, kind: .attachment, unicode: unicode)
        checkChildren(of: storage, path: path, kind: .attachment, references: references)

        if stream.getValue(id: PropertyId.tagAttachMethod.rawValue, as: Int32.self) == AttachMethod.embeddedMessage.rawValue {
            if let embedded = storage[Attachment.objectStorageName], embedded.isStorage {
                checkMessage(embedded, path: Checker.join(path, Attachment.objectStorageName), topLevel: false)
            } else {
                add(.missing(Attachment.objectStorageName), at: Checker.location(path), property: 0x3701)
            }
        }
    }

    /// [MS-OXMSG] 2.4 Reads an object's property stream, and checks its header and that it holds whole entries.
    private func readPropertyStream(_ storage: CompoundFileStorage, path: String, kind: PropertyStream.Kind) -> PropertyStream? {
        let location = Checker.location(path)
        guard let entry = storage[PropertyStream.name], entry.isStream else {
            add(.missing(PropertyStream.name), at: location)
            return nil
        }

        let data: Data
        do {
            data = try entry.readData()
        } catch {
            add(.unreadable("\(PropertyStream.name): \(error)"), at: location)
            return nil
        }

        let headerSize: Int
        switch kind {
        case .topLevelMessage:
            headerSize = MessageHeader.size(topLevel: true)
        case .embeddedMessage:
            headerSize = MessageHeader.size(topLevel: false)
        case .recipientOrAttachment:
            headerSize = 8
        }
        guard data.count >= headerSize else {
            add(.partialRecord(stream: PropertyStream.name, size: data.count), at: location)
            return nil
        }

        /// [MS-OXMSG] 2.4.1 Reserved (8 bytes): This field MUST be set to zero when writing a .msg file. The top level's header
        /// ends with 8 more.
        func reserved(at offset: Int) -> UInt64 {
            return data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self) }.littleEndian
        }
        if reserved(at: 0) != 0 {
            add(.notZero(field: "Reserved", value: reserved(at: 0)), at: location)
        }
        if case .topLevelMessage = kind, reserved(at: 24) != 0 {
            add(.notZero(field: "Reserved", value: reserved(at: 24)), at: location)
        }

        /// [MS-OXMSG] 2.4.2 The data inside the property stream MUST be an array of 16-byte entries.
        if (data.count - headerSize) % 16 != 0 {
            add(.partialRecord(stream: PropertyStream.name, size: data.count - headerSize), at: location)
        }

        do {
            return try PropertyStream(storage: storage, kind: kind, namedProperties: mapping, inheritedCodePage: String8.defaultCodePage)
        } catch {
            add(.unreadable("\(PropertyStream.name): \(error)"), at: location)
            return nil
        }
    }

    /// [MS-OXMSG] 2.1.1.1 Whether a message's strings are Unicode: its PidTagStoreSupportMask has STORE_UNICODE_OK.
    private static func isUnicode(_ stream: PropertyStream) -> Bool {
        let mask = stream.getValue(id: PropertyId.tagStoreSupportMask.rawValue, as: Int32.self) ?? 0
        return UInt32(bitPattern: mask) & 0x0004_0000 != 0
    }

    // MARK: - Properties

    /// The names of the streams and storages an object's properties refer to.
    private struct References {
        var names = Set<String>()
    }

    private func checkProperties(_ stream: PropertyStream, path: String, kind: ObjectKind, unicode: Bool) -> References {
        let location = Checker.location(path)
        var references = References()
        var seenIDs = Set<UInt16>()
        for position in stream.entries.indices {
            let property = stream.property(at: position)
            let id = property.id
            func report(_ kind: FileCheck.Kind) {
                add(kind, at: location, property: id)
            }

            guard seenIDs.insert(id).inserted else {
                report(.duplicateProperty(index: position))
                continue
            }
            if id >= 0x8000 && property.namedProperty == nil {
                report(.unmappedNamedProperty)
            }

            let rawType = property.rawType
            guard let type = PropertyType(rawValue: rawType), type != .unknown else {
                report(.invalidPropertyType(rawType))
                continue
            }

            /// [MS-OXMSG] 2.1.3 All string properties for a Message object MUST be either Unicode or non-Unicode.
            switch type {
            case .string, .string8:
                let expected = unicode ? PropertyType.string : .string8
                if type != expected {
                    report(.wrongPropertyType(expected: expected.rawValue, actual: rawType))
                }
            case .multipleString, .multipleString8:
                let expected = unicode ? PropertyType.multipleString : .multipleString8
                if type != expected {
                    report(.wrongPropertyType(expected: expected.rawValue, actual: rawType))
                }
            default:
                break
            }

            if PropertyStream.isFixedLength(type) {
                checkFixedLengthValue(property, type: type, report: report)
            } else {
                checkStreamValue(property, type: type, in: stream, kind: kind, references: &references, report: report)
            }
        }

        return references
    }

    /// [MS-OXMSG] 2.4.2.1.1 A fixed length value, in its entry: the bytes after it MUST be 0.
    private func checkFixedLengthValue(_ property: MessageProperty, type: PropertyType, report: (FileCheck.Kind) -> Void) {
        let size: Int
        switch type {
        case .integer16:
            size = 2
        case .integer32, .floating32, .errorCode:
            size = 4
        case .boolean:
            size = 1
        default:
            size = 8
        }
        if size < 8 && property.entryValue >> (8 * UInt64(size)) != 0 {
            report(.notZero(field: "Value Reserved", value: property.entryValue >> (8 * UInt64(size))))
        }
    }

    /// [MS-OXMSG] 2.1.3, 2.1.4, 2.4.2.2 A value in its own stream or streams, and the Size its entry gives.
    private func checkStreamValue(_ property: MessageProperty, type: PropertyType, in stream: PropertyStream, kind: ObjectKind,
                                  references: inout References, report: (FileCheck.Kind) -> Void) {
        let name = PropertyStream.streamName(tag: property.tag)
        references.names.insert(name)
        let size = UInt32(truncatingIfNeeded: property.entryValue)
        let reserved = UInt32(truncatingIfNeeded: property.entryValue >> 32)

        if type == .objectOrEmbeddedTable {
            /// [MS-OXMSG] 2.4.2.2 If the message contains an embedded message attachment or a storage attachment, this field
            /// MUST be set to 0xFFFFFFFF. ... This field MUST be set to 0x01 if the message contains an embedded message attachment
            /// and to 0x04 if the message contains a storage attachment.
            if case .attachment = kind, property.id == 0x3701,
               let method = stream.getValue(id: PropertyId.tagAttachMethod.rawValue, as: Int32.self),
               method == AttachMethod.embeddedMessage.rawValue || method == AttachMethod.storage.rawValue {
                if size != 0xFFFF_FFFF {
                    report(.wrongEntryValue(field: "Size", stored: size, expected: 0xFFFF_FFFF))
                }
                let expected: UInt32 = method == AttachMethod.embeddedMessage.rawValue ? 0x01 : 0x04
                if reserved != expected {
                    report(.wrongEntryValue(field: "Reserved", stored: reserved, expected: expected))
                }
            }
            if stream.storage[name] == nil {
                report(.missing(name))
            }
            return
        }

        guard let valueStream = stream.storage[name], valueStream.isStream else {
            report(.missing(name))
            return
        }
        let streamSize = Int(clamping: valueStream.count)

        if PropertyStream.isVariableLengthMultiValued(type) {
            checkVariableLengthMultipleValues(property, type: type, lengthStream: valueStream, in: stream, references: &references,
                                              report: report)
            if Int(size) != streamSize {
                report(.wrongValueSize(expected: streamSize, actual: Int(size)))
            }
            return
        }

        /// [MS-OXMSG] 2.4.2.2 PtypString: Size MUST be equal to 2 plus the size of the stream. ... The string being stored MUST
        /// have at least one character. PtypString8: 1 plus the size of the stream.
        switch type {
        case .string, .string8:
            /// <2> Office Outlook 2003, Office Outlook 2007 and Outlook 2010 will not open a .msg file with zero-length property
            /// streams of type PtypString or PtypString8.
            if streamSize == 0 {
                report(.emptyString)
            }

            /// Outlook 97 stores an 8-bit string with its terminating NUL in the stream, and gives the stream's size, so its
            /// files' Sizes are 1 less than the spec's.
            let storesTerminator = type == .string8 && Int(size) == streamSize && (try? valueStream.readData())?.last == 0
            let expected = streamSize + (type == .string ? 2 : 1)
            if Int(size) != expected && !storesTerminator {
                report(.wrongValueSize(expected: expected, actual: Int(size)))
            }
        default:
            if Int(size) != streamSize {
                report(.wrongValueSize(expected: streamSize, actual: Int(size)))
            }
            if let elementSize = Checker.fixedElementSize(type), streamSize % elementSize != 0 {
                report(.partialRecord(stream: name, size: streamSize))
            }
        }

        do {
            _ = try property.value()
        } catch {
            report(.unreadable("\(error)"))
        }
    }

    /// [MS-OXMSG] 2.1.4.1 The size of one value of a fixed length multiple-valued property.
    private static func fixedElementSize(_ type: PropertyType) -> Int? {
        switch type {
        case .multipleInteger16:
            return 2
        case .multipleInteger32, .multipleFloating32:
            return 4
        case .multipleFloating64, .multipleCurrency, .multipleFloatingTime, .multipleTime, .multipleInteger64:
            return 8
        case .multipleGuid:
            return 16
        default:
            return nil
        }
    }

    /// [MS-OXMSG] 2.1.4.2 A variable length multiple-valued property: its length stream, and a value stream for each length.
    private func checkVariableLengthMultipleValues(_ property: MessageProperty, type: PropertyType, lengthStream: CompoundFileStorage,
                                                   in stream: PropertyStream, references: inout References, report: (FileCheck.Kind) -> Void) {
        let name = lengthStream.name
        let lengthSize = type == .multipleBinary ? 8 : 4
        guard let lengths = try? lengthStream.readData() else {
            report(.unreadable("\(name): the length stream can't be read"))
            return
        }
        if lengths.count % lengthSize != 0 {
            report(.partialRecord(stream: name, size: lengths.count))
        }

        for index in 0..<(lengths.count / lengthSize) {
            let length = lengths.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: index * lengthSize, as: UInt32.self) }.littleEndian
            if lengthSize == 8 {
                /// [MS-OXMSG] 2.1.4.2.1.1 Reserved (4 bytes): This field MUST be set to 0 when writing a .msg file.
                let reserved = lengths.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: index * 8 + 4, as: UInt32.self) }.littleEndian
                if reserved != 0 {
                    report(.notZero(field: "Length Reserved", value: UInt64(reserved)))
                }
            }

            /// [MS-OXMSG] 2.1.4.2.2 Each value of the property MUST be stored in an individual stream.
            let valueName = name + "-" + PropertyStream.hex(UInt32(index))
            references.names.insert(valueName)
            guard let valueStream = stream.storage[valueName], valueStream.isStream else {
                report(.missing(valueName))
                continue
            }
            if UInt64(length) != valueStream.count {
                report(.wrongValueSize(expected: Int(clamping: valueStream.count), actual: Int(length)))
            }

            /// In case of multiple-valued properties of type PtypMultipleString and PtypMultipleString8, all values of the property
            /// MUST end with the NULL terminating character.
            if type != .multipleBinary {
                let unit = type == .multipleString ? 2 : 1
                let value = (try? valueStream.readData()) ?? Data()
                if value.count < unit || !value.suffix(unit).allSatisfy({ $0 == 0 }) {
                    report(.unterminatedString(index: index))
                }
            }
        }
    }

    /// Reports an object's streams and storages that no property refers to and that MS-OXMSG doesn't define for it.
    private func checkChildren(of storage: CompoundFileStorage, path: String, kind: ObjectKind, references: References) {
        let location = Checker.location(path)
        for child in storage.orderedChildren {
            let name = child.name
            if name == PropertyStream.name || references.names.contains(name) {
                continue
            }
            if case let .message(topLevel) = kind, topLevel, name == NamedPropertyMapping.storageName, child.isStorage {
                continue
            }
            if name.hasPrefix("__substg1.0_") {
                add(.unreferencedStream(name), at: location)
            } else {
                add(.unexpectedEntry(name), at: location)
            }
        }
    }

    // MARK: - Named property mapping

    /// [MS-OXMSG] 2.2.3 The named property mapping storage, read from its streams' bytes, so that each rule is checked as it's
    /// stored rather than as a reader makes sense of it.
    private func checkNamedPropertyMapping() {
        let name = NamedPropertyMapping.storageName
        guard let storage = top[name], storage.isStorage else {
            add(.missing(name), at: .message)
            return
        }

        let location = FileCheck.Location.storage(name)
        do {
            mapping = try NamedPropertyMapping(storage: storage)
        } catch {
            add(.unreadable("\(error)"), at: location)
        }

        func streamData(_ streamName: String) -> Data? {
            guard let stream = storage[streamName], stream.isStream else {
                add(.missing(streamName), at: location)
                return nil
            }
            do {
                return try stream.readData()
            } catch {
                add(.unreadable("\(streamName): \(error)"), at: location)
                return nil
            }
        }

        guard let guids = streamData(NamedPropertyMapping.guidStreamName),
              let entries = streamData(NamedPropertyMapping.entryStreamName),
              let strings = streamData(NamedPropertyMapping.stringStreamName) else {
            return
        }
        func mapProblem(_ problem: FileCheck.NamedPropertyProblem, property: UInt16? = nil) {
            add(.namedPropertyMap(problem), at: location, property: property)
        }
        if guids.count % 16 != 0 {
            mapProblem(.partialRecord(stream: NamedPropertyMapping.guidStreamName, size: guids.count))
        }
        if entries.count % 8 != 0 {
            mapProblem(.partialRecord(stream: NamedPropertyMapping.entryStreamName, size: entries.count))
        }

        func uint32(_ data: Data, _ offset: Int) -> UInt32 {
            return data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }.littleEndian
        }

        /// [MS-OXMSG] 2.2.3.2 Every name-to-ID record, by stream: its name identifier or CRC, and its Index and Kind Information.
        let bucketCount = 0x1F
        var buckets = [[UInt64]](repeating: [], count: bucketCount)
        for bucket in 0..<bucketCount {
            let streamName = NamedPropertyMapping.nameToIdStreamName(bucket: bucket)
            guard let stream = storage[streamName], stream.isStream, let data = try? stream.readData() else {
                continue
            }
            if data.count % 8 != 0 {
                mapProblem(.partialRecord(stream: streamName, size: data.count))
            }
            for offset in stride(from: 0, to: data.count / 8 * 8, by: 8) {
                buckets[bucket].append(UInt64(uint32(data, offset)) | UInt64(uint32(data, offset + 4)) << 32)
            }
        }

        struct Name: Hashable {
            let guid: GUID
            let lid: UInt32?
            let string: String?
        }
        var firstIDs = [Name: UInt16]()
        var expectedRecords = [Set<UInt64>](repeating: [], count: bucketCount)
        for index in 0..<(entries.count / 8) {
            let id = UInt16(truncatingIfNeeded: 0x8000 + index)
            let nameIdentifierOrOffset = uint32(entries, index * 8)
            let indexAndKind = uint32(entries, index * 8 + 4)
            let guidIndex = UInt16(truncatingIfNeeded: indexAndKind) >> 1
            let isString = indexAndKind & 1 == 1
            let propertyIndex = UInt16(truncatingIfNeeded: indexAndKind >> 16)

            if Int(propertyIndex) != index {
                mapProblem(.propertyIndexNotPosition(propertyIndex: propertyIndex), property: id)
            }

            let guid: GUID
            switch guidIndex {
            case 1:
                guid = CommonlyUsedPropertySet.mapi.guid
            case 2:
                guid = CommonlyUsedPropertySet.publicStrings.guid
            default:
                guard guidIndex >= 3, Int(guidIndex - 3) < guids.count / 16 else {
                    mapProblem(.guidNotInStream(guidIndex: guidIndex), property: id)
                    continue
                }
                var dataStream = DataStream(guids)
                dataStream.position = Int(guidIndex - 3) * 16
                guard let read = try? GUID(dataStream: &dataStream) else {
                    continue
                }
                guid = read
            }

            let nameKey: Name
            let hashed: UInt32
            if isString {
                let offset = nameIdentifierOrOffset
                guard Int(clamping: offset) <= strings.count - 4 else {
                    mapProblem(.stringNotInStream(offset: offset), property: id)
                    continue
                }
                if offset % 4 != 0 {
                    mapProblem(.stringNotAligned(offset: offset), property: id)
                }
                let length = uint32(strings, Int(offset))
                guard Int(clamping: length) <= strings.count - Int(offset) - 4 else {
                    mapProblem(.stringNotInStream(offset: offset), property: id)
                    continue
                }
                if length % 2 != 0 {
                    mapProblem(.oddStringLength(offset: offset, length: length), property: id)
                }
                let start = strings.startIndex + Int(offset) + 4
                let units = stride(from: start, to: start + Int(length) / 2 * 2, by: 2).map { UInt16(strings[$0]) | UInt16(strings[$0 + 1]) << 8 }
                let string = String(decoding: units, as: UTF16.self)
                nameKey = Name(guid: guid, lid: nil, string: string)

                /// <1> If the string named property belongs to the PS_INTERNET_HEADERS property set, then Outlook will convert the
                /// Unicode property name to lower case before computing the equivalent CRC-32 for it.
                let hashedName = guid == CommonlyUsedPropertySet.internetHeaders.guid ? string.lowercased() : string
                var utf16 = Data()
                for unit in hashedName.utf16 {
                    utf16.append(UInt8(unit & 0xFF))
                    utf16.append(UInt8(unit >> 8))
                }
                hashed = Checker.crc32(utf16)
            } else {
                nameKey = Name(guid: guid, lid: nameIdentifierOrOffset, string: nil)
                hashed = nameIdentifierOrOffset
            }

            if let first = firstIDs[nameKey] {
                mapProblem(.duplicateName(of: first), property: id)
            } else {
                firstIDs[nameKey] = id
            }

            /// [MS-OXMSG] 2.2.3.2.2.1 Stream ID = 0x1000 + ((ID XOR (GUID index << 1 | kind))) MOD 0x1F
            let bucket = Int((hashed ^ (UInt32(guidIndex) << 1 | (isString ? 1 : 0))) % UInt32(bucketCount))
            let record = UInt64(hashed) | UInt64(indexAndKind) << 32
            expectedRecords[bucket].insert(record)
            if !buckets[bucket].contains(record) {
                mapProblem(.notInHashTable(bucket: bucket, foundIn: buckets.firstIndex { $0.contains(record) }), property: id)
            }
        }

        for bucket in 0..<bucketCount {
            for record in buckets[bucket] where !expectedRecords.contains(where: { $0.contains(record) }) {
                mapProblem(.hashRecordWithoutEntry(bucket: bucket, nameIdentifierOrCrc: UInt32(truncatingIfNeeded: record),
                                                   indexAndKind: UInt32(truncatingIfNeeded: record >> 32)))
            }
        }

        let expectedStreams = NamedPropertyMapping.idToNameStreams.union((0..<bucketCount).map(NamedPropertyMapping.nameToIdStreamName))
        for child in storage.orderedChildren where !expectedStreams.contains(child.name) || !child.isStream {
            add(.unexpectedEntry(child.name), at: location)
        }
    }

    /// The CRC-32 of [MS-OXMSG] 2.2.3.2.2.1: the reflected polynomial 0xEDB88320, from 0 and without a final inversion, as
    /// [MS-PST] 5.3 and [MS-OXRTFCP] compute it.
    private static let crcTable: [UInt32] = (0..<256).map { byte in
        var crc = UInt32(byte)
        for _ in 0..<8 {
            crc = (crc >> 1) ^ (crc & 1 != 0 ? 0xEDB8_8320 : 0)
        }
        return crc
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc
    }
}
