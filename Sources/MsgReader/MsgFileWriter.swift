//
//  MsgFileWriter.swift
//
//
//  Created by Hugh Bellamy on 19/12/2026.
//

import CompoundFileReader
import DataStream
import Foundation
import MAPI
import WindowsDataTypes

/// Writes .msg files ([MS-OXMSG]).
///
/// A writer holds a message's properties, recipients and attachments. Set them, then call `data()` or `write(to:)`:
///
/// ```swift
/// var message = MsgFileWriter()
/// message[.tagMessageClass] = .string("IPM.Note")
/// message[.tagSubject] = .string("Lunch on Friday")
///
/// var recipient = MsgFileWriter.Properties()
/// recipient[.tagDisplayName] = .string("Sam Lee")
/// recipient[.tagRecipientType] = .integer32(1)
/// message.recipients.append(recipient)
///
/// try message.write(to: url)
/// ```
///
/// An attachment that is a message holds a `MsgFileWriter` as its PidTagAttachDataObject value, with
/// `Value.embeddedMessage(_:)`. `MsgFileWriter(copying:)` copies a message read with `MsgFile`, so it can be changed and
/// written again.
///
/// What the writer decides:
///
/// - Each message's strings are written as one kind, as [MS-OXMSG] 2.1.3 requires. A message is Unicode if it, its
///   recipients or its attachments have a PtypString or PtypMultipleString value, or if its PidTagStoreSupportMask has
///   STORE_UNICODE_OK. A Unicode message's PtypString8 values are decoded with their code page and written as PtypString,
///   and STORE_UNICODE_OK is added to its PidTagStoreSupportMask, which is added if it's missing. Any other message's
///   PtypString8 values are written as they are.
/// - Named properties get IDs from 0x8000 up, in the order of their names, and the named property mapping lists them.
/// - An empty string is written as a single NUL character, because Outlook won't open a file with an empty string stream.
/// - Properties are written in the order of their IDs, and the same message always gives the same bytes.
public struct MsgFileWriter: Sendable {
    /// The message's properties.
    public var properties: Properties

    /// The recipients' properties, in order. Each is written to the storage "__recip_version1.0_#" followed by its position
    /// in 8 hexadecimal digits.
    public var recipients: [Properties]

    /// The attachments' properties, in order. Each is written to the storage "__attach_version1.0_#" followed by its position
    /// in 8 hexadecimal digits.
    public var attachments: [Properties]

    /// A message with these properties, recipients and attachments.
    public init(properties: Properties = Properties(), recipients: [Properties] = [], attachments: [Properties] = []) {
        self.properties = properties
        self.recipients = recipients
        self.attachments = attachments
    }

    /// The value of one of the message's properties, or nil if it has none. Setting nil removes the property.
    public subscript(_ id: PropertyId) -> Value? {
        get { return properties[id] }
        set { properties[id] = newValue }
    }

    /// The value of one of the message's named properties, or nil if it has none. Setting nil removes the property.
    public subscript(_ name: NamedProperty) -> Value? {
        get { return properties[name] }
        set { properties[name] = newValue }
    }

    /// The .msg file.
    ///
    /// - Parameter version: The compound file version: version 3, with 512-byte sectors, is the one Outlook writes.
    /// - Throws: `MsgFileWriterError` if the message can't be written as a .msg file, or `CompoundFileWriterError` if the
    ///   compound file can't hold it, such as a stream over 2 GB in a version 3 file.
    public func data(version: CompoundFileWriter.Version = .version3) throws -> Data {
        let names = try NameTable(message: self)
        var root = try storage(names: names, topLevel: true)
        root[NamedPropertyMapping.storageName] = .storage(names.storage())
        return try CompoundFileWriter(version: version, root: root).data()
    }

    /// Writes the .msg file to `url`, replacing any file there. See `data(version:)`.
    public func write(to url: URL, version: CompoundFileWriter.Version = .version3) throws {
        try data(version: version).write(to: url, options: .atomic)
    }
}

// MARK: - Properties

extension MsgFileWriter {
    /// The properties of a message, recipient or attachment, each with its value and flags.
    public struct Properties: Sendable {
        /// What a property is known by.
        public enum Key: Hashable, Sendable {
            /// A property with an ID below 0x8000, such as PidTagSubject (0x0037).
            case id(UInt16)
            /// A named property. The writer gives it an ID of 0x8000 or more.
            case name(NamedProperty)
        }

        fileprivate struct Entry: Sendable {
            var value: Value
            var flags: MessageProperty.Flags
        }

        /// The flags a property is given when it's set without any: readable and writable, as Outlook writes most
        /// properties.
        public static let defaultFlags: MessageProperty.Flags = [.readable, .writable]

        fileprivate var entries: [Key: Entry] = [:]

        /// No properties.
        public init() {
        }

        /// The value of a property, or nil if there's none. Setting a value keeps the property's flags, or gives a new
        /// property `defaultFlags`. Setting nil removes the property.
        ///
        /// An ID of 0x8000 or more is a named property's, and can't be set by ID: set it by its name instead.
        public subscript(_ key: Key) -> Value? {
            get {
                return entries[key]?.value
            }
            set {
                guard let value = newValue else {
                    entries[key] = nil
                    return
                }
                setValue(value, for: key, flags: entries[key]?.flags ?? Properties.defaultFlags)
            }
        }

        /// The value of a property, or nil if there's none. See `subscript(_:)` for keys.
        public subscript(_ id: PropertyId) -> Value? {
            get { return self[.id(id.rawValue)] }
            set { self[.id(id.rawValue)] = newValue }
        }

        /// The value of a named property, or nil if there's none. See `subscript(_:)` for keys.
        public subscript(_ name: NamedProperty) -> Value? {
            get { return self[.name(name)] }
            set { self[.name(name)] = newValue }
        }

        /// Sets a property's value and flags ([MS-OXMSG] 2.4.2.1).
        public mutating func setValue(_ value: Value, for key: Key, flags: MessageProperty.Flags) {
            if case let .id(id) = key {
                precondition(id < 0x8000, "IDs from 0x8000 are named properties' IDs: set a named property by its name")
            }
            entries[key] = Entry(value: value, flags: flags)
        }

        /// A property's flags, or nil if there's no such property.
        public func flags(for key: Key) -> MessageProperty.Flags? {
            return entries[key]?.flags
        }

        /// The keys of every property: IDs in order, then names in the order their IDs are given.
        public var keys: [Key] {
            return entries.keys.sorted(by: Key.isOrdered)
        }

        /// The number of properties.
        public var count: Int {
            return entries.count
        }

        /// Whether there are no properties.
        public var isEmpty: Bool {
            return entries.isEmpty
        }
    }
}

extension MsgFileWriter.Properties.Key {
    fileprivate static func isOrdered(_ a: Self, _ b: Self) -> Bool {
        switch (a, b) {
        case let (.id(a), .id(b)):
            return a < b
        case (.id, .name):
            return true
        case (.name, .id):
            return false
        case let (.name(a), .name(b)):
            return NameTable.isOrdered(a, b)
        }
    }
}

// MARK: - Values

extension MsgFileWriter {
    /// A property value, by property type ([MS-OXCDATA] 2.11.1). The cases are those of `MessageProperty.Value`, except that a
    /// PtypObject value is `object(_:)` or `embeddedMessage(_:)`, and `raw(type:data:)` holds any value as its bytes.
    public enum Value: Sendable {
        case integer16(Int16)
        case integer32(Int32)
        case floating32(Float)
        case floating64(Double)
        /// PtypCurrency: a signed integer, scaled by 10,000 (so 12345 is 1.2345).
        case currency(Int64)
        /// PtypFloatingTime: days since midnight, 30 December 1899, as in an OLE Automation date.
        case floatingTime(Double)
        case errorCode(UInt32)
        case boolean(Bool)
        case integer64(Int64)
        /// PtypString8: 8-bit text, written as its bytes. In a Unicode message it's decoded and written as PtypString.
        case string8(String8)
        /// PtypString: UTF-16 text.
        case string(String)
        /// PtypTime, written as a FILETIME, to the nearest 100 nanoseconds.
        case time(Date)
        case guid(GUID)
        case binary(Data)
        case multipleInteger16([Int16])
        case multipleInteger32([Int32])
        case multipleFloating32([Float])
        case multipleFloating64([Double])
        case multipleCurrency([Int64])
        case multipleFloatingTime([Double])
        case multipleInteger64([Int64])
        case multipleString8([String8])
        case multipleString([String])
        case multipleTime([Date])
        case multipleGuid([GUID])
        case multipleBinary([Data])
        /// PtypObject: a stream or storage, written as it is, such as the data of an attachment whose PidTagAttachMethod is
        /// afStorage ([MS-OXMSG] 2.2.2.2).
        case object(CompoundFileWriter.Entry)
        /// PtypObject: a message, written in the layout of a .msg file. An attachment whose PidTagAttachMethod is
        /// afEmbeddedMessage holds it as PidTagAttachDataObject ([MS-OXMSG] 2.2.2.1).
        indirect case embeddedMessage(MsgFileWriter)
        /// A value of any property type, as its bytes: up to 8 bytes, which go in the entry, for a fixed-length type, and
        /// otherwise the contents of its stream. For types the other cases don't cover, such as PtypServerId,
        /// PtypRestriction, PtypRuleAction and types [MS-OXCDATA] doesn't define. It can't hold a variable length
        /// multiple-valued property or a PtypObject, which take more than one stream.
        case raw(type: UInt16, data: Data)

        /// The property type the value is written with ([MS-OXCDATA] 2.11.1).
        public var type: UInt16 {
            let type: PropertyType
            switch self {
            case .integer16: type = .integer16
            case .integer32: type = .integer32
            case .floating32: type = .floating32
            case .floating64: type = .floating64
            case .currency: type = .currency
            case .floatingTime: type = .floatingTime
            case .errorCode: type = .errorCode
            case .boolean: type = .boolean
            case .integer64: type = .integer64
            case .string8: type = .string8
            case .string: type = .string
            case .time: type = .time
            case .guid: type = .guid
            case .binary: type = .binary
            case .multipleInteger16: type = .multipleInteger16
            case .multipleInteger32: type = .multipleInteger32
            case .multipleFloating32: type = .multipleFloating32
            case .multipleFloating64: type = .multipleFloating64
            case .multipleCurrency: type = .multipleCurrency
            case .multipleFloatingTime: type = .multipleFloatingTime
            case .multipleInteger64: type = .multipleInteger64
            case .multipleString8: type = .multipleString8
            case .multipleString: type = .multipleString
            case .multipleTime: type = .multipleTime
            case .multipleGuid: type = .multipleGuid
            case .multipleBinary: type = .multipleBinary
            case .object, .embeddedMessage: type = .objectOrEmbeddedTable
            case let .raw(rawType, _): return rawType
            }
            return type.rawValue
        }
    }
}

/// Why a message can't be written as a .msg file.
public enum MsgFileWriterError: Error, Hashable, Sendable, CustomStringConvertible {
    /// A message has more than the 2,048 recipients [MS-OXMSG] 2.2.1 allows.
    case tooManyRecipients(Int)
    /// A message has more than the 2,048 attachments [MS-OXMSG] 2.2.2 allows.
    case tooManyAttachments(Int)
    /// The message and its embedded messages have more than the 32,767 named properties that IDs 0x8000 to 0xFFFE can
    /// number.
    case tooManyNamedProperties(Int)
    /// A `Value.raw(type:data:)` that can't be written: its type needs more than one stream or a storage, or it's a
    /// fixed-length type with more than 8 bytes. `tag` is the property's tag.
    case invalidRawValue(tag: UInt32)

    public var description: String {
        switch self {
        case let .tooManyRecipients(count):
            return "The message has \(count) recipients, and a .msg file can hold at most 2,048"
        case let .tooManyAttachments(count):
            return "The message has \(count) attachments, and a .msg file can hold at most 2,048"
        case let .tooManyNamedProperties(count):
            return "The message has \(count) named properties, and a .msg file can number at most 32,767"
        case let .invalidRawValue(tag):
            return "The raw value of property 0x\(PropertyStream.hex(tag)) can't be written: its type needs more than one stream, or it's longer than 8 bytes"
        }
    }
}

// MARK: - Writing

/// [MS-OXMSG] 2.1.1.1 PidTagStoreSupportMask's flag for a message whose strings are Unicode.
private let storeUnicodeOK: UInt32 = 0x0004_0000

/// The most recipient or attachment storages a message can have ([MS-OXMSG] 2.2.1, 2.2.2).
private let maximumStorages = 2048

extension MsgFileWriter {
    /// The class ID Outlook gives the root storage of a .msg file: CLSID_MailMessage.
    private static let rootClassID = GUID(0x0002_0D0B, 0x0000, 0x0000, 0xC000, 0x0000_0000_0046)

    /// Whether the message's strings are written as PtypString ([MS-OXMSG] 2.1.3).
    private var isUnicode: Bool {
        if case let .integer32(mask)? = properties[.tagStoreSupportMask], UInt32(bitPattern: mask) & storeUnicodeOK != 0 {
            return true
        }
        return properties.hasUnicodeStrings || recipients.contains { $0.hasUnicodeStrings } || attachments.contains { $0.hasUnicodeStrings }
    }

    fileprivate func collectNames(into names: inout Set<NamedProperty>) {
        properties.collectNames(into: &names)
        for object in recipients {
            object.collectNames(into: &names)
        }
        for object in attachments {
            object.collectNames(into: &names)
        }
    }

    /// The storage holding the message: its property stream and value streams, and its recipient and attachment storages.
    fileprivate func storage(names: NameTable, topLevel: Bool) throws -> CompoundFileWriter.Storage {
        guard recipients.count <= maximumStorages else {
            throw MsgFileWriterError.tooManyRecipients(recipients.count)
        }
        guard attachments.count <= maximumStorages else {
            throw MsgFileWriterError.tooManyAttachments(attachments.count)
        }

        let unicode = isUnicode
        var messageProperties = properties
        if unicode {
            var mask: UInt32 = 0
            if case let .integer32(value)? = messageProperties[.tagStoreSupportMask] {
                mask = UInt32(bitPattern: value)
            }
            messageProperties[.tagStoreSupportMask] = .integer32(Int32(bitPattern: mask | storeUnicodeOK))
        }

        var storage = CompoundFileWriter.Storage(clsid: topLevel ? MsgFileWriter.rootClassID : GUID.null)

        /// [MS-OXMSG] 2.4.1.1 and 2.4.1.2 The header: 8 reserved bytes, Next Recipient ID, Next Attachment ID, Recipient
        /// Count and Attachment Count, then, for the top-level message only, 8 more reserved bytes.
        var header = OutputDataStream(capacity: 32)
        header.write(repeating: 0, count: 8)
        header.write(UInt32(recipients.count), endianess: .littleEndian)
        header.write(UInt32(attachments.count), endianess: .littleEndian)
        header.write(UInt32(recipients.count), endianess: .littleEndian)
        header.write(UInt32(attachments.count), endianess: .littleEndian)
        if topLevel {
            header.write(repeating: 0, count: 8)
        }
        try messageProperties.write(header: header, unicode: unicode, names: names, to: &storage)

        /// [MS-OXMSG] 2.4.1.3 A recipient's or attachment's header is 8 reserved bytes.
        var objectHeader = OutputDataStream(capacity: 8)
        objectHeader.write(repeating: 0, count: 8)
        for (index, recipient) in recipients.enumerated() {
            var child = CompoundFileWriter.Storage()
            try recipient.write(header: objectHeader, unicode: unicode, names: names, to: &child)
            storage[MsgFile.EntryNames.recipientPrefix + "#" + PropertyStream.hex(UInt32(index))] = .storage(child)
        }
        for (index, attachment) in attachments.enumerated() {
            var child = CompoundFileWriter.Storage()
            try attachment.write(header: objectHeader, unicode: unicode, names: names, to: &child)
            storage[MsgFile.EntryNames.attachmentPrefix + "#" + PropertyStream.hex(UInt32(index))] = .storage(child)
        }

        return storage
    }
}

extension MsgFileWriter.Properties {
    fileprivate var hasUnicodeStrings: Bool {
        return entries.values.contains { entry in
            switch entry.value {
            case .string, .multipleString:
                return true
            default:
                return false
            }
        }
    }

    fileprivate func collectNames(into names: inout Set<NamedProperty>) {
        for (key, entry) in entries {
            if case let .name(name) = key {
                names.insert(name)
            }
            if case let .embeddedMessage(message) = entry.value {
                message.collectNames(into: &names)
            }
        }
    }

    /// [MS-OXMSG] 2.4 Writes the property stream, `header` followed by a 16-byte entry for each property, and each value's
    /// streams, to `storage`.
    fileprivate func write(header: OutputDataStream, unicode: Bool, names: NameTable, to storage: inout CompoundFileWriter.Storage) throws {
        let sorted = entries.map { (id: names.id(of: $0.key), entry: $0.value) }.sorted { $0.id < $1.id }

        var stream = header
        stream.reserveCapacity(header.count + sorted.count * 16)
        for (id, entry) in sorted {
            let value = unicode ? entry.value.unicode : entry.value
            let tag = UInt32(id) << 16 | UInt32(value.type)

            /// [MS-OXMSG] 2.4.2.1 Property Tag (4 bytes), Flags (4 bytes) and Value (8 bytes).
            stream.write(tag, endianess: .littleEndian)
            stream.write(entry.flags.rawValue, endianess: .littleEndian)
            stream.write(try value.write(tag: tag, names: names, to: &storage), endianess: .littleEndian)
        }

        storage.addStream(PropertyStream.name, data: stream.takeData())
    }
}

extension MsgFileWriter.Value {
    /// The value as it's written in a Unicode message, with its 8-bit strings decoded.
    fileprivate var unicode: Self {
        switch self {
        case let .string8(value):
            return .string(value.string)
        case let .multipleString8(values):
            return .multipleString(values.map(\.string))
        default:
            return self
        }
    }

    /// Writes the value's streams, or its storage, to `storage`, and returns its entry's 8-byte Value field: the value of a
    /// fixed-length property ([MS-OXMSG] 2.4.2.1.1), or the Size and Reserved fields of any other ([MS-OXMSG] 2.4.2.2).
    fileprivate func write(tag: UInt32, names: NameTable, to storage: inout CompoundFileWriter.Storage) throws -> UInt64 {
        let name = PropertyStream.streamName(tag: tag)

        /// [MS-OXMSG] 2.1.3 A variable length value is stored in a stream named for its tag.
        func stream(_ data: Data, size: Int? = nil) -> UInt64 {
            storage.addStream(name, data: data)
            return UInt64(UInt32(truncatingIfNeeded: size ?? data.count))
        }

        /// [MS-OXMSG] 2.1.4.1 A fixed length multiple-valued property's values, one after another in one stream.
        func values(_ count: Int, size: Int, _ write: (inout OutputDataStream) -> Void) -> UInt64 {
            var data = OutputDataStream(capacity: count * size)
            write(&data)
            return stream(data.takeData())
        }

        /// [MS-OXMSG] 2.1.4.2 A variable length multiple-valued property: a length stream, with the length of each value,
        /// and a stream for each value, named for the tag followed by "-" and the value's index.
        func variableLengthValues(_ values: [Data], lengthSize: Int) -> UInt64 {
            var lengths = OutputDataStream(capacity: values.count * lengthSize)
            for (index, value) in values.enumerated() {
                lengths.write(UInt32(truncatingIfNeeded: value.count), endianess: .littleEndian)
                if lengthSize == 8 {
                    lengths.write(UInt32(0), endianess: .littleEndian)
                }
                storage.addStream(name + "-" + PropertyStream.hex(UInt32(index)), data: value)
            }
            return stream(lengths.takeData())
        }

        switch self {
        case let .integer16(value):
            return UInt64(UInt16(bitPattern: value))
        case let .integer32(value):
            return UInt64(UInt32(bitPattern: value))
        case let .floating32(value):
            return UInt64(value.bitPattern)
        case let .floating64(value):
            return value.bitPattern
        case let .currency(value):
            return UInt64(bitPattern: value)
        case let .floatingTime(value):
            return value.bitPattern
        case let .errorCode(value):
            return UInt64(value)
        case let .boolean(value):
            return value ? 1 : 0
        case let .integer64(value):
            return UInt64(bitPattern: value)
        case let .time(value):
            let time = FILETIME(value)
            return UInt64(time.dwHighDateTime) << 32 | UInt64(time.dwLowDateTime)
        case let .string8(value):
            /// [MS-OXMSG] 2.4.2.2 Size is 1 plus the size of the stream, which holds the string without its terminating NUL.
            /// <2> Outlook won't open a file with an empty string stream, so an empty string is written as a NUL.
            let bytes = value.bytes.isEmpty ? Data([0]) : value.bytes
            return stream(bytes, size: bytes.count + 1)
        case let .string(value):
            /// [MS-OXMSG] 2.4.2.2 Size is 2 plus the size of the stream, which holds the string without its terminating NUL.
            let bytes = MsgFileWriter.utf16(value, terminated: value.isEmpty)
            return stream(bytes, size: bytes.count + 2)
        case let .guid(value):
            var data = OutputDataStream(capacity: 16)
            value.write(to: &data)
            return stream(data.takeData())
        case let .binary(value):
            return stream(value)
        case let .multipleInteger16(array):
            return values(array.count, size: 2) { $0.write(array, endianess: .littleEndian) }
        case let .multipleInteger32(array):
            return values(array.count, size: 4) { $0.write(array, endianess: .littleEndian) }
        case let .multipleFloating32(array):
            return values(array.count, size: 4) { $0.write(array.map(\.bitPattern), endianess: .littleEndian) }
        case let .multipleFloating64(array):
            return values(array.count, size: 8) { $0.write(array.map(\.bitPattern), endianess: .littleEndian) }
        case let .multipleCurrency(array):
            return values(array.count, size: 8) { $0.write(array, endianess: .littleEndian) }
        case let .multipleFloatingTime(array):
            return values(array.count, size: 8) { $0.write(array.map(\.bitPattern), endianess: .littleEndian) }
        case let .multipleInteger64(array):
            return values(array.count, size: 8) { $0.write(array, endianess: .littleEndian) }
        case let .multipleTime(array):
            return values(array.count, size: 8) { data in
                for date in array {
                    FILETIME(date).write(to: &data)
                }
            }
        case let .multipleGuid(array):
            return values(array.count, size: 16) { data in
                for guid in array {
                    guid.write(to: &data)
                }
            }
        case let .multipleString8(array):
            /// [MS-OXMSG] 2.1.4.2.2 Each value ends with its terminating NUL, which its length counts.
            return variableLengthValues(array.map { $0.bytes + [0] }, lengthSize: 4)
        case let .multipleString(array):
            return variableLengthValues(array.map { MsgFileWriter.utf16($0, terminated: true) }, lengthSize: 4)
        case let .multipleBinary(array):
            return variableLengthValues(array, lengthSize: 8)
        case let .object(entry):
            /// [MS-OXMSG] 2.4.2.2 A storage's Size is 0xFFFFFFFF, and Reserved is 0x04 for a custom attachment storage.
            storage[name] = entry
            switch entry {
            case .storage:
                return 0x0000_0004_FFFF_FFFF
            case let .stream(data):
                return UInt64(UInt32(truncatingIfNeeded: data.count))
            }
        case let .embeddedMessage(message):
            /// [MS-OXMSG] 2.4.2.2 An embedded message's Size is 0xFFFFFFFF, and Reserved is 0x01.
            storage[name] = .storage(try message.storage(names: names, topLevel: false))
            return 0x0000_0001_FFFF_FFFF
        case let .raw(rawType, data):
            let type = PropertyType(rawValue: rawType) ?? .unknown
            if PropertyStream.isFixedLength(type) {
                guard data.count <= 8 else {
                    throw MsgFileWriterError.invalidRawValue(tag: tag)
                }
                return data.reversed().reduce(0) { $0 << 8 | UInt64($1) }
            }
            guard !PropertyStream.isVariableLengthMultiValued(type) && type != .objectOrEmbeddedTable else {
                throw MsgFileWriterError.invalidRawValue(tag: tag)
            }
            return stream(data, size: data.count + (type == .string ? 2 : type == .string8 ? 1 : 0))
        }
    }
}

extension MsgFileWriter {
    /// A string in UTF-16LE, followed by a NUL character if `terminated`.
    fileprivate static func utf16(_ string: String, terminated: Bool) -> Data {
        var units = Array(string.utf16)
        if terminated {
            units.append(0)
        }
        var data = OutputDataStream(capacity: units.count * 2)
        data.write(units, endianess: .littleEndian)
        return data.takeData()
    }
}

// MARK: - Named property mapping

/// The IDs the writer gives the named properties of a message and its embedded messages, and the named property mapping that
/// lists them ([MS-OXMSG] 2.2.3).
private struct NameTable {
    let names: [NamedProperty]
    private let ids: [NamedProperty: UInt16]

    init(message: MsgFileWriter) throws {
        var names = Set<NamedProperty>()
        message.collectNames(into: &names)
        guard names.count <= 0x7FFF else {
            throw MsgFileWriterError.tooManyNamedProperties(names.count)
        }

        self.names = names.sorted(by: NameTable.isOrdered)
        var ids = [NamedProperty: UInt16]()
        ids.reserveCapacity(names.count)
        for (index, name) in self.names.enumerated() {
            ids[name] = UInt16(0x8000 + index)
        }
        self.ids = ids
    }

    /// The order names get their IDs in: by GUID, then numerical names by number before string names by name.
    static func isOrdered(_ a: NamedProperty, _ b: NamedProperty) -> Bool {
        if a.guid != b.guid {
            if (a.guid.data1, a.guid.data2, a.guid.data3) != (b.guid.data1, b.guid.data2, b.guid.data3) {
                return (a.guid.data1, a.guid.data2, a.guid.data3) < (b.guid.data1, b.guid.data2, b.guid.data3)
            }
            return a.guid.data4.lexicographicallyPrecedes(b.guid.data4)
        }
        switch (a.lid, b.lid) {
        case let (a?, b?):
            return a < b
        case (.some, .none):
            return true
        case (.none, .some):
            return false
        case (.none, .none):
            return (a.name ?? "") < (b.name ?? "")
        }
    }

    func id(of key: MsgFileWriter.Properties.Key) -> UInt16 {
        switch key {
        case let .id(id):
            return id
        case let .name(name):
            return ids[name]!
        }
    }

    /// [MS-OXMSG] 2.2.3 The named property mapping storage: the GUID, entry and string streams, and a name-to-ID stream for
    /// each hash bucket that has a record.
    func storage() -> CompoundFileWriter.Storage {
        var guids = OutputDataStream()
        var guidIndexes = [GUID: UInt16]()
        var entries = OutputDataStream(capacity: names.count * 8)
        var strings = OutputDataStream()
        var buckets = [OutputDataStream](repeating: OutputDataStream(), count: NamedPropertyMapping.bucketCount)

        for (index, name) in names.enumerated() {
            /// [MS-OXMSG] 2.2.3.1.2.1 GUID Index: 1 for PS_MAPI, 2 for PS_PUBLIC_STRINGS, and otherwise 3 plus the GUID's
            /// position in the GUID stream.
            let guidIndex: UInt16
            if name.guid == CommonlyUsedPropertySet.mapi.guid {
                guidIndex = 1
            } else if name.guid == CommonlyUsedPropertySet.publicStrings.guid {
                guidIndex = 2
            } else if let existing = guidIndexes[name.guid] {
                guidIndex = existing
            } else {
                guidIndex = UInt16(3 + guidIndexes.count)
                guidIndexes[name.guid] = guidIndex
                name.guid.write(to: &guids)
            }

            let nameIdentifierOrOffset: UInt32
            let hashed: UInt32
            let isString = name.kind == .stringNamed
            if isString {
                /// [MS-OXMSG] 2.2.3.1.3 Each string starts on a 4-byte boundary, with its length in bytes and then its UTF-16LE
                /// characters.
                if strings.count > 0 {
                    strings.writeZeros(toMultipleOf: 4)
                }
                let string = name.name ?? ""
                let units = Array(string.utf16)
                nameIdentifierOrOffset = UInt32(strings.count)
                strings.write(UInt32(units.count * 2), endianess: .littleEndian)
                strings.write(units, endianess: .littleEndian)
                hashed = NamedPropertyMapping.crc32(stringName: string, guid: name.guid)
            } else {
                nameIdentifierOrOffset = name.lid ?? 0
                hashed = nameIdentifierOrOffset
            }

            /// [MS-OXMSG] 2.2.3.1.2.1 Index and Kind Information: the Property Index in the high 16 bits, then the GUID Index
            /// in 15 bits and the Property Kind, 1 for a string name, in the lowest bit.
            let indexAndKind = UInt32(index) << 16 | UInt32(guidIndex) << 1 | (isString ? 1 : 0)
            entries.write(nameIdentifierOrOffset, endianess: .littleEndian)
            entries.write(indexAndKind, endianess: .littleEndian)

            let bucket = NamedPropertyMapping.bucket(hashed: hashed, guidIndex: guidIndex, isString: isString)
            buckets[bucket].write(hashed, endianess: .littleEndian)
            buckets[bucket].write(indexAndKind, endianess: .littleEndian)
        }

        var storage = CompoundFileWriter.Storage()
        storage.addStream(NamedPropertyMapping.guidStreamName, data: guids.takeData())
        storage.addStream(NamedPropertyMapping.entryStreamName, data: entries.takeData())
        storage.addStream(NamedPropertyMapping.stringStreamName, data: strings.takeData())
        for bucket in buckets.indices where buckets[bucket].count > 0 {
            storage.addStream(NamedPropertyMapping.nameToIdStreamName(bucket: bucket), data: buckets[bucket].takeData())
        }
        return storage
    }
}

// MARK: - Copying

extension MsgFileWriter {
    /// Copies a message read from a .msg file, with its recipients, attachments and embedded messages, so it can be changed
    /// and written again.
    ///
    /// Each property keeps its value and flags. A value is copied as the bytes it's stored as where `Value` has no case for
    /// its type, as for PtypServerId, and for PtypTime and PtypMultipleTime, because a `Date` can't hold every FILETIME
    /// exactly. A named property the file's named property mapping doesn't name is left out, because there's no name to
    /// give it an ID by, and so is any property whose ID repeats an earlier one's, as readers use the first.
    ///
    /// - Throws: An error if a value, an embedded message or a storage can't be read.
    public init<M: Message>(copying message: M) throws {
        self.init(properties: try Properties(copying: message, embeddedMessage: nil),
                  recipients: try message.recipients.map { try Properties(copying: $0, embeddedMessage: nil) },
                  attachments: try message.attachments.map { try Properties(copying: $0, embeddedMessage: try $0.readEmbeddedMessage()) })
    }
}

extension MsgFileWriter.Properties {
    /// The properties of a message, recipient or attachment read from a .msg file. `embeddedMessage` is the attachment's
    /// embedded message, if it is one.
    fileprivate init<O: MessageObject>(copying object: O, embeddedMessage: EmbeddedMessage?) throws {
        self.init()
        for property in object.properties {
            let key: Key
            if property.id < 0x8000 {
                key = .id(property.id)
            } else if let name = property.namedProperty {
                key = .name(name)
            } else {
                continue
            }
            guard entries[key] == nil else {
                continue
            }

            let value = try MsgFileWriter.Value(copying: property, embeddedMessage: embeddedMessage)
            entries[key] = Entry(value: value, flags: property.flags)
        }
    }
}

extension MsgFileWriter.Value {
    fileprivate init(copying property: MessageProperty, embeddedMessage: EmbeddedMessage?) throws {
        guard let value = try property.value() else {
            self = .raw(type: property.rawType, data: try property.rawData())
            return
        }

        switch value {
        case let .integer16(value): self = .integer16(value)
        case let .integer32(value): self = .integer32(value)
        case let .floating32(value): self = .floating32(value)
        case let .floating64(value): self = .floating64(value)
        case let .currency(value): self = .currency(value)
        case let .floatingTime(value): self = .floatingTime(value)
        case let .errorCode(value): self = .errorCode(value)
        case let .boolean(value): self = .boolean(value)
        case let .integer64(value): self = .integer64(value)
        case let .string8(value): self = .string8(value)
        case let .string(value): self = .string(value)
        case .time, .multipleTime:
            // As stored: a Date can't hold every 100-nanosecond FILETIME exactly.
            self = .raw(type: property.rawType, data: try property.rawData())
        case let .guid(value): self = .guid(value)
        case let .binary(value): self = .binary(value)
        case let .multipleInteger16(value): self = .multipleInteger16(value)
        case let .multipleInteger32(value): self = .multipleInteger32(value)
        case let .multipleFloating32(value): self = .multipleFloating32(value)
        case let .multipleFloating64(value): self = .multipleFloating64(value)
        case let .multipleCurrency(value): self = .multipleCurrency(value)
        case let .multipleFloatingTime(value): self = .multipleFloatingTime(value)
        case let .multipleInteger64(value): self = .multipleInteger64(value)
        case let .multipleString8(value): self = .multipleString8(value)
        case let .multipleString(value): self = .multipleString(value)
        case let .multipleGuid(value): self = .multipleGuid(value)
        case let .multipleBinary(value): self = .multipleBinary(value)
        case .serverId, .restriction, .ruleAction:
            self = .raw(type: property.rawType, data: try property.rawData())
        case let .object(storage):
            if property.id == PropertyId.tagAttachDataBinary.rawValue, let embeddedMessage = embeddedMessage {
                self = .embeddedMessage(try MsgFileWriter(copying: embeddedMessage))
            } else if storage.isStream {
                self = .object(.stream(try storage.readData()))
            } else {
                self = .object(.storage(try CompoundFileWriter.Storage(copying: storage)))
            }
        }
    }
}
