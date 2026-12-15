//
//  MessageProperty.swift
//
//
//  Created by Hugh Bellamy on 13/12/2026.
//

import CompoundFileReader
import Foundation
import MAPI
import WindowsDataTypes

/// One property of a message, recipient, attachment or embedded message: an entry of the object's property stream
/// ([MS-OXMSG] 2.4.2).
///
/// Creating one reads nothing: `value()` and `rawData()` read the property's value when called.
public struct MessageProperty: CustomStringConvertible, Sendable {
    /// The property tag: the property ID in the high 16 bits and the property type in the low 16 bits.
    public let tag: UInt32

    /// The entry's Flags field.
    public let flags: Flags

    /// The entry's 8-byte Value field. For a fixed-length type it holds the value in its low bytes. For any other type its low
    /// 4 bytes are the Size of the value ([MS-OXMSG] 2.4.2.2) and its high 4 bytes are reserved.
    public let entryValue: UInt64

    /// For a named property (ID 0x8000 or more), its name from the named property mapping, if the mapping has it.
    public let namedProperty: NamedProperty?

    /// The position of the entry in the property stream, counting from 0.
    public let index: Int

    internal let stream: PropertyStream

    internal init(entry: PropertyEntry, index: Int, stream: PropertyStream, namedProperty: NamedProperty?) {
        self.tag = entry.tag
        self.flags = Flags(rawValue: entry.flags)
        self.entryValue = entry.value
        self.index = index
        self.stream = stream
        self.namedProperty = namedProperty
    }

    /// The property ID.
    public var id: UInt16 { UInt16(truncatingIfNeeded: tag >> 16) }

    /// The property type, or `.unknown` if the tag names a type [MS-OXCDATA] does not define (see `rawType`).
    public var type: PropertyType { PropertyType(rawValue: rawType) ?? .unknown }

    /// The property type as stored.
    public var rawType: UInt16 { UInt16(truncatingIfNeeded: tag) }

    /// The ID's name in [MS-OXPROPS], for an ID below 0x8000 that MAPI knows.
    public var propertyId: PropertyId? { PropertyId(rawValue: id) }

    /// Whether the value is stored in the entry itself rather than in a stream of its own.
    public var isFixedLength: Bool { PropertyStream.isFixedLength(type) }

    /// The name of the stream (or, for PtypObject, the storage) holding the value, for a property whose value is not in its
    /// entry. For a variable-length multiple-valued property this is the length stream, and each value is in a stream with
    /// this name followed by "-" and the value's index in 8 hexadecimal digits.
    public var streamName: String? {
        isFixedLength ? nil : PropertyStream.streamName(tag: tag)
    }

    /// The property's value. Returns nil for a property of type PtypUnspecified, PtypNull or an unknown type.
    ///
    /// Throws if the value's stream is missing or cannot be read.
    public func value() throws -> Value? {
        return try stream.value(of: self)
    }

    /// The bytes the value is stored as: for a fixed-length type, the bytes of the entry's Value field that the type uses;
    /// otherwise the contents of its stream (for a variable-length multiple-valued property, the length stream).
    public func rawData() throws -> Data {
        return try stream.rawData(of: self)
    }

    /// Opens the stream holding the value, to read it in pieces rather than loading it whole: for example to hash or copy a
    /// large attachment. Returns nil for a fixed-length property, whose value is in its entry (see `rawData()`). For a
    /// variable-length multiple-valued property this is the length stream.
    ///
    /// Throws if the stream is missing, is a storage (as for PtypObject), or its sector chain is damaged.
    public func openStream() throws -> CompoundFileStream? {
        return try stream.openStream(of: self)
    }

    public var description: String {
        let name: String
        if let namedProperty = namedProperty {
            name = "\(namedProperty)"
        } else if let propertyId = propertyId {
            name = "\(propertyId)"
        } else {
            name = "0x" + String(id, radix: 16, uppercase: true)
        }

        return "\(name) (\(type), tag 0x\(String(tag, radix: 16, uppercase: true)))"
    }

    /// [MS-OXMSG] 2.4.2.1 Flags: context for the property. Any bitwise combination of the flags is valid.
    public struct Flags: OptionSet, Hashable, Sendable {
        public let rawValue: UInt32

        public init(rawValue: UInt32) {
            self.rawValue = rawValue
        }

        /// If this flag is set for a property, that property MUST NOT be deleted from the .msg file (irrespective of which storage it is
        /// contained in) and implementations MUST return an error if any attempt is made to do so. This flag is set in circumstances where
        /// the implementation depends on that property always being present in the .msg file once it is written there.
        public static let mandatory = Flags(rawValue: 0x00000001)

        /// If this flag is not set on a property, that property MUST NOT be read from the .msg file and implementations MUST return an error
        /// if any attempt is made to read it. This flag is set on all properties unless there is an implementation-specific reason to prevent
        /// a property from being read from the .msg file.
        public static let readable = Flags(rawValue: 0x00000002)

        /// If this flag is not set on a property, that property MUST NOT be modified or deleted and implementations MUST return an error if
        /// any attempt is made to do so. This flag is set in circumstances where the implementation depends on the properties being writable.
        public static let writable = Flags(rawValue: 0x00000004)
    }

    /// A property value, by property type ([MS-OXCDATA] 2.11.1). Integers are signed, as MS-OXCDATA defines them; `rawData()`
    /// gives their bytes.
    public enum Value: Sendable {
        case integer16(Int16)
        case integer32(Int32)
        case floating32(Float)
        case floating64(Double)
        /// PtypCurrency: a signed integer, scaled by 10,000 (so 12345 is 1.2345).
        case currency(Int64)
        /// PtypFloatingTime: days since midnight, 30 December 1899, as in an OLE Automation date. `date` converts it.
        case floatingTime(Double)
        case errorCode(UInt32)
        case boolean(Bool)
        /// PtypObject: the storage (or stream) holding the object, such as an embedded message.
        case object(CompoundFileStorage)
        case integer64(Int64)
        /// PtypString8: 8-bit text, decoded with the object's code page (`MessageObject.string8CodePage`).
        case string8(String8)
        /// PtypString: UTF-16 text.
        case string(String)
        case time(Date)
        case guid(GUID)
        case serverId(ServerId)
        case restriction(Restriction)
        /// PtypRuleAction: one RuleAction structure, which holds the count of its action blocks ([MS-OXORULE] 2.2.5).
        case ruleAction(RuleAction)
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

        /// The value as the Swift type MAPI's typed accessors (such as `subject` or `messageDeliveryTime`) expect.
        public var anyValue: Any? {
            switch self {
            case let .integer16(value): return value
            case let .integer32(value): return value
            case let .floating32(value): return value
            case let .floating64(value): return value
            case let .currency(value): return Double(value) / 10000
            case let .floatingTime(value): return Date(floatingTime: value)
            case let .errorCode(value): return value
            case let .boolean(value): return value
            case let .object(storage): return storage.isStream ? try? storage.readData() : nil
            case let .integer64(value): return value
            case let .string8(value): return value.string
            case let .string(value): return value
            case let .time(value): return value
            case let .guid(value): return value
            case let .serverId(value): return value
            case let .restriction(value): return value
            case let .ruleAction(value): return value
            case let .binary(value): return value
            case let .multipleInteger16(value): return value
            case let .multipleInteger32(value): return value
            case let .multipleFloating32(value): return value
            case let .multipleFloating64(value): return value
            case let .multipleCurrency(value): return value.map { Double($0) / 10000 }
            case let .multipleFloatingTime(value): return value.compactMap { Date(floatingTime: $0) }
            case let .multipleInteger64(value): return value
            case let .multipleString8(value): return value.map(\.string)
            case let .multipleString(value): return value
            case let .multipleTime(value): return value
            case let .multipleGuid(value): return value
            case let .multipleBinary(value): return value
            }
        }

        /// The value as a date, for PtypTime and PtypFloatingTime.
        public var date: Date? {
            switch self {
            case let .time(value): return value
            case let .floatingTime(value): return Date(floatingTime: value)
            default: return nil
            }
        }
    }
}
