//
//  PropertyStream.swift
//
//
//  Created by Hugh Bellamy on 21/07/2020.
//
//

import CompoundFileReader
import DataStream
import Foundation
import MAPI
import WindowsDataTypes

/// [MS-OXMSG] 2.4 Property Stream
/// The property stream MUST have the name "__properties_version1.0" and MUST consist of a header followed by an array of 16-byte entries.
/// With the exception of Named Property Mapping storage, which is specified in section 2.2.3, every storage type specified by the .msg File Format MUST have a
/// property stream in it.
/// Every property of an object MUST have an entry in the property stream for that object. Fixed length properties also have their values stored as a part of the entry,
/// whereas the values of variable length properties and multiple-valued properties are stored in separate streams.
///
/// Reading the stream reads only its entries: each value is read from its own stream when asked for.
internal final class PropertyStream: Sendable {
    internal enum Kind: Sendable {
        case topLevelMessage
        case embeddedMessage
        case recipientOrAttachment
    }

    internal static let name = MsgFile.EntryNames.propertyStream

    /// The storage of the object the stream belongs to.
    internal let storage: CompoundFileStorage

    /// The header, for a message's property stream.
    internal let header: MessageHeader?

    /// The entries, in the order of the stream.
    internal let entries: [PropertyEntry]

    /// The position in `entries` of the first entry for each property ID.
    private let positions: [UInt16: Int]

    internal let namedProperties: NamedPropertyMapping?

    /// The code page of this object's PtypString8 values: its own code page if it names one, and otherwise the code page of the
    /// message it belongs to.
    internal let string8CodePage: UInt32

    /// `inheritedCodePage` is the PtypString8 code page of the message this object belongs to, used when the object names no
    /// code page of its own.
    internal init(storage: CompoundFileStorage, kind: Kind, namedProperties: NamedPropertyMapping?, inheritedCodePage: UInt32) throws {
        guard let propertiesEntry = storage[PropertyStream.name] else {
            throw MsgReadError.missingStream(name: PropertyStream.name)
        }

        self.storage = storage
        self.namedProperties = namedProperties

        var dataStream = try propertiesEntry.readDataStream()

        /// [MS-OXMSG] 2.4.1 Header
        /// The header of the property stream differs depending on which storage this property stream belongs to.
        switch kind {
        case .topLevelMessage:
            self.header = try MessageHeader(dataStream: &dataStream, topLevel: true)
        case .embeddedMessage:
            self.header = try MessageHeader(dataStream: &dataStream, topLevel: false)
        case .recipientOrAttachment:
            /// [MS-OXMSG] 2.4.1.3 Attachment Object Storage or Recipient Object Storage
            /// Reserved (8 bytes): This field MUST be set to 0 when writing a .msg file and MUST be ignored when reading a .msg file.
            guard dataStream.count >= 8 else {
                throw MsgReadError.corrupted
            }

            dataStream.position = 8
            self.header = nil
        }

        /// [MS-OXMSG] 2.4.2 Data
        /// The data inside the property stream MUST be an array of 16-byte entries. The number of properties,
        /// each represented by one entry, can be determined by first measuring the size of the property stream,
        /// then subtracting the size of the header from it, and then dividing the result by the size of one entry.
        /// The structure of each entry, representing one property, depends on whether the property is a fixed
        /// length property or not.
        let count = dataStream.remainingCount / 16
        var entries = [PropertyEntry]()
        var positions = [UInt16: Int]()
        entries.reserveCapacity(count)
        positions.reserveCapacity(count)
        for position in 0..<count {
            let entry = try PropertyEntry(dataStream: &dataStream)
            entries.append(entry)
            if positions[entry.id] == nil {
                positions[entry.id] = position
            }
        }

        self.entries = entries
        self.positions = positions
        self.string8CodePage = PropertyStream.ownString8CodePage(entries: entries, positions: positions) ?? inheritedCodePage
    }

    /// The code page named by an object's own code page properties, if any and if it can decode PtypString8 values.
    /// [MS-OXCMSG] 2.2.1.4 PidTagMessageCodepage is the code page of the object's non-Unicode string properties. PidTagInternetCodepage
    /// ([MS-OXCMSG] 2.2.1.56.7) is the code page of the message body, used here only when PidTagMessageCodepage is absent.
    private static func ownString8CodePage(entries: [PropertyEntry], positions: [UInt16: Int]) -> UInt32? {
        for id in [PropertyId.tagMessageCodepage.rawValue, PropertyId.tagInternetCodepage.rawValue] {
            if let position = positions[id], entries[position].type == .integer32 {
                let codePage = UInt32(truncatingIfNeeded: entries[position].value)
                if String8.isSupported(codePage: codePage) {
                    return codePage
                }
            }
        }

        return nil
    }

    internal var properties: [MessageProperty] {
        return entries.indices.map(property(at:))
    }

    internal func property(at position: Int) -> MessageProperty {
        let entry = entries[position]
        let name = entry.id >= 0x8000 ? namedProperties?.property(id: entry.id) : nil
        return MessageProperty(entry: entry, index: position, stream: self, namedProperty: name)
    }

    internal func property(id: UInt16) -> MessageProperty? {
        guard let position = positions[id] else {
            return nil
        }

        return property(at: position)
    }

    /// Whether a property type's value is stored in its entry rather than in a stream of its own.
    internal static func isFixedLength(_ type: PropertyType) -> Bool {
        switch type {
        case .integer16, .integer32, .floating32, .floating64, .currency, .floatingTime, .errorCode, .boolean, .integer64, .time,
             .unspecified, .null, .unknown:
            return true
        default:
            return false
        }
    }

    /// Whether a property type is variable length and multiple-valued, with a length stream and one stream for each value.
    internal static func isVariableLengthMultiValued(_ type: PropertyType) -> Bool {
        return type == .multipleString8 || type == .multipleString || type == .multipleBinary
    }

    /// The size of a fixed-length type's value, from [MS-OXCDATA] 2.11.1.
    private static func fixedSize(_ type: PropertyType) -> Int {
        switch type {
        case .integer16: return 2
        case .integer32, .floating32, .errorCode: return 4
        case .boolean: return 1
        default: return 8
        }
    }

    /// [MS-OXMSG] 2.1.3 Variable Length Properties
    /// The name of the stream where the value of a particular variable length property is stored is
    /// determined by its property tag. The stream name is created by prefixing a string containing the
    /// hexadecimal representation of the property tag with the string "__substg1.0_". For example, if the
    /// property is PidTagSubject ([MS-OXPROPS] section 2.1027), the name of the stream is
    /// "__substg1.0_0037001F", where "0037001F" is the hexadecimal representation of the property tag for
    /// PidTagSubject.
    internal static func streamName(tag: UInt32) -> String {
        return "__substg1.0_" + hex(tag)
    }

    /// Eight upper-case hexadecimal digits.
    internal static func hex(_ value: UInt32) -> String {
        let digits = Array("0123456789ABCDEF".utf8)
        var bytes = [UInt8](repeating: 0, count: 8)
        for index in 0..<8 {
            bytes[7 - index] = digits[Int((value >> (4 * UInt32(index))) & 0xF)]
        }

        return String(decoding: bytes, as: UTF8.self)
    }

    private func streamData(_ name: String) throws -> Data {
        guard let entry = storage[name] else {
            throw MsgReadError.missingStream(name: name)
        }
        guard entry.isStream else {
            throw MsgReadError.notAStream(name: name)
        }

        return try entry.readData()
    }

    internal func openStream(of property: MessageProperty) throws -> CompoundFileStream? {
        guard !property.isFixedLength else {
            return nil
        }

        let name = PropertyStream.streamName(tag: property.tag)
        guard let entry = storage[name] else {
            throw MsgReadError.missingStream(name: name)
        }
        guard entry.isStream else {
            throw MsgReadError.notAStream(name: name)
        }

        return try entry.openStream()
    }

    internal func rawData(of property: MessageProperty) throws -> Data {
        if property.isFixedLength {
            let size = PropertyStream.fixedSize(property.type)
            return Data((0..<size).map { UInt8(truncatingIfNeeded: property.entryValue >> (8 * UInt64($0))) })
        }

        return try streamData(PropertyStream.streamName(tag: property.tag))
    }

    /// [MS-OXMSG] 2.1.4.1 Fixed Length Multiple-Valued Properties
    /// A fixed length multiple-valued property, within the context of this document, is defined as a property
    /// that can have multiple values, where each value is of the same fixed length type. The following table
    /// is an exhaustive list of fixed length multiple-valued property types and the corresponding value
    /// types. All of the property types and value types in the following table are specified in [MS-OXCDATA]
    /// section 2.11.1.
    /// Property type Value type
    /// PtypMultipleInteger16 PtypInteger16
    /// PtypMultipleInteger32 PtypInteger32
    /// PtypMultipleFloating32 PtypFloating32
    /// PtypMultipleFloating64 PtypFloating64
    /// PtypMultipleCurrency PtypCurrency
    /// PtypMultipleFloatingTime PtypFloatingTime
    /// PtypMultipleTime PtypTime
    /// PtypMultipleGuid PtypGuid
    /// PtypMultipleInteger64 PtypInteger64
    /// The array of values of a fixed length multiple-valued property is stored in one stream. The name of that stream is determined by
    /// the property's property tag. The stream name is created by prefixing a string containing the hexadecimal representation of the
    /// property tag with the string "__substg1.0_".
    /// For example, if the property is PidTagScheduleInfoMonthsBusy ([MS-OXPROPS] section 2.976), the name of the stream is
    /// "__substg1.0_68531003", where "68531003" is the hexadecimal representation of the property tag for PidTagScheduleInfoMonthsBusy.
    /// The values associated with the fixed length multiple-valued property are stored in the stream contiguously like an array.
    private func readFixedLengthMultiValuedProperty<V>(_ tag: UInt32, size: Int, read: (inout DataStream) throws -> V) throws -> [V] {
        var dataStream = DataStream(try streamData(PropertyStream.streamName(tag: tag)))
        let count = dataStream.count / size
        var elements: [V] = []
        elements.reserveCapacity(count)
        for _ in 0..<count {
            elements.append(try read(&dataStream))
        }

        return elements
    }

    /// [MS-OXMSG] 2.1.4.2 Variable Length Multiple-Valued Properties
    /// A variable length multiple-valued property, within the context of this document, is defined as a
    /// property that can have multiple values, where each value is of the same type but can have different
    /// lengths. The following table is an exhaustive list of variable length multiple-valued property types
    /// and the corresponding value types. All of the property types and value types in the following table are
    /// specified in [MS-OXCDATA] section 2.11.1.
    /// Property type Value type
    /// PtypMultipleBinary PtypBinary
    /// PtypMultipleString8 PtypString8
    /// PtypMultipleString PtypString
    /// For each variable length multiple-valued property, if there are N values, there MUST be N + 1
    /// streams: N streams to store each individual value and one stream to store the lengths of all the
    /// individual values.
    ///
    /// Each value is passed to `decode` cut to the length the length stream gives it, or whole if its stream is shorter.
    private func readVariableLengthMultiValuedProperty<V>(_ tag: UInt32, decode: (Data) -> V) throws -> [V] {
        /// [MS-OXMSG] 2.1.4.2.1 Length Stream
        /// The name of the stream that stores the lengths of all values is derived by prefixing a string containing
        /// the hexadecimal representation of the property tag with the string "__substg1.0_". For example, if the
        /// property is PidTagScheduleInfoDelegateNames ([MS-OXPROPS] section 2.963), the stream's
        /// name is "__substg1.0_6844101F", where "6844101F" is the hexadecimal representation of the
        /// property tag for PidTagScheduleInfoDelegateNames.
        /// The number of entries in the length stream (1) MUST be equal to the number of values of the
        /// multiple-valued property. The entries in the length stream are stored contiguously. The first entry in
        /// the length stream specifies the size of the first value of the multiple-valued property; the second entry
        /// specifies the size of the second value, and so on. The format of length stream entries depends on the
        /// property's type. The following sections specify the format of one entry in the length stream.
        /// [MS-OXMSG] 2.1.4.2.1.1 Length for PtypMultipleBinary: Length (4 bytes), then Reserved (4 bytes), which MUST be ignored.
        /// [MS-OXMSG] 2.1.4.2.1.2 Length for PtypMultipleString8 or PtypMultipleString: Length (4 bytes), including the NULL
        /// terminating character.
        let name = PropertyStream.streamName(tag: tag)
        let lengthSize = PropertyType(rawValue: UInt16(truncatingIfNeeded: tag)) == .multipleBinary ? 8 : 4
        var lengthStream = DataStream(try streamData(name))
        let count = lengthStream.count / lengthSize

        /// [MS-OXMSG] 2.1.4.2.2 Value Streams
        /// Each value of the property MUST be stored in an individual stream. The name of the stream is constructed as follows:
        /// 1. Concatenate a string containing the hexadecimal representation of the property tag to the string "__substg1.0_".
        /// 2. Concatenate the character "-" to the result of step 1.
        /// 3. Concatenate a string containing the hexadecimal representation of the index of the value within that property,
        /// to the result of step 2. The index used MUST match the index of the value's length, which is stored in the length stream.
        /// The indexes are zero-based.
        /// For example, the first value of the property PidTagScheduleInfoDelegateNames ([MS-OXPROPS]
        /// section 2.963) is stored in a stream with name "__substg1.0_6844101F-00000000", where
        /// "6844101F" is the hexadecimal representation of the property tag and "00000000" represents the
        /// index of the first value. The second value of the property is stored in a stream with name
        /// "__substg1.0_6844101F-00000001", and so on.
        /// In case of multiple-valued properties of type PtypMultipleString and PtypMultipleString8 ([MSOXCDATA] section 2.11.1),
        /// all values of the property MUST end with the NULL terminating character.
        var values = [V]()
        values.reserveCapacity(count)
        for index in 0..<count {
            let length: UInt32 = try lengthStream.read(endianess: .littleEndian)
            lengthStream.position += lengthSize - 4

            let data = try streamData("\(name)-\(PropertyStream.hex(UInt32(index)))")
            values.append(decode(data.prefix(Int(clamping: length))))
        }

        return values
    }

    internal func value(of property: MessageProperty) throws -> MessageProperty.Value? {
        /// [MS-OXMSG] 2.1.3 Variable Length Properties
        /// A variable length property, within the context of this document, is defined as one where each instance
        /// of the property can have a value of a different size. Such properties are specified along with their
        /// lengths or have alternate mechanisms (such as terminating null characters) for determining their size.
        /// Following is an exhaustive list of property types that are either variable length or stored in a stream
        /// like variable length property types. These property types are specified in [MS-OXCDATA] section 2.11.1.
        ///  PtypString
        ///  PtypBinary
        ///  PtypString8
        ///  PtypGuid
        ///  PtypObject
        /// Each variable length property has an entry in the property stream. However, the entry contains only
        /// the property tag, a flag providing more information about the property, the size, and a reserved
        /// field. The entry does not contain the variable length property's value. Since the value can be variable
        /// in length, it is stored in an individual stream by itself. Properties of type PtypGuid do not have
        /// variable length values (they are always 16 bytes long). However, like variable length properties, they
        /// are stored in a stream by themselves in the .msg file because the values have a large size. Therefore,
        /// they are grouped along with variable length properties.
        /// If the PidTagStoreSupportMask property (section 2.1.1.1) is present and has the
        /// STORE_UNICODE_OK (bitmask 0x00040000) flag set, all string properties in the .msg file MUST be
        /// present in Unicode format. If the PidTagStoreSupportMask is not available in the property stream
        /// or if the STORE_UNICODE_OK flag is not set, the .msg file is considered to be non-Unicode and all
        /// string properties in the file MUST be in non-Unicode format.
        /// All string properties for a Message object MUST be either Unicode or non-Unicode. The .msg File
        /// Format does not allow the presence of both simultaneously.
        let value = property.entryValue
        let tag = property.tag
        func stream() throws -> Data {
            return try streamData(PropertyStream.streamName(tag: tag))
        }

        switch property.type {
        case .unspecified, .null, .unknown:
            return nil
        case .integer16:
            return .integer16(Int16(truncatingIfNeeded: value))
        case .integer32:
            return .integer32(Int32(truncatingIfNeeded: value))
        case .floating32:
            return .floating32(Float(bitPattern: UInt32(truncatingIfNeeded: value)))
        case .floating64:
            return .floating64(Double(bitPattern: value))
        case .currency:
            /// [MS-OXCDATA] 2.11.1 PtypCurrency: a 64-bit signed integer, scaled by 10,000.
            return .currency(Int64(bitPattern: value))
        case .floatingTime:
            return .floatingTime(Double(bitPattern: value))
        case .errorCode:
            return .errorCode(UInt32(truncatingIfNeeded: value))
        case .boolean:
            /// [MS-OXCDATA] 2.11.1 PtypBoolean: 1 byte, restricted to 1 or 0.
            return .boolean(UInt8(truncatingIfNeeded: value) != 0)
        case .integer64:
            return .integer64(Int64(bitPattern: value))
        case .time:
            let time = FILETIME(dwLowDateTime: UInt32(truncatingIfNeeded: value), dwHighDateTime: UInt32(truncatingIfNeeded: value >> 32))
            return .time(time.date)
        case .string8:
            return .string8(String8(bytes: try stream(), codePage: string8CodePage))
        case .string:
            return .string(String(ptypString: try stream()))
        case .binary:
            return .binary(try stream())
        case .guid:
            var dataStream = DataStream(try stream())
            return .guid(try GUID(dataStream: &dataStream))
        case .objectOrEmbeddedTable:
            /// [MS-OXMSG] 2.2.2.1 and 2.2.2.2: an embedded message or custom attachment is a storage.
            let name = PropertyStream.streamName(tag: tag)
            guard let object = storage[name] else {
                throw MsgReadError.missingStream(name: name)
            }

            return .object(object)
        case .serverId:
            var dataStream = DataStream(try stream())
            let _: UInt16 = try dataStream.read(endianess: .littleEndian)
            return .serverId(try ServerId(dataStream: &dataStream))
        case .restriction:
            var dataStream = DataStream(try stream())
            return .restriction(try Restriction(dataStream: &dataStream, standard: true))
        case .ruleAction:
            var dataStream = DataStream(try stream())
            return .ruleAction(try RuleAction(dataStream: &dataStream, standard: true))
        case .multipleInteger16:
            return .multipleInteger16(try readFixedLengthMultiValuedProperty(tag, size: 2) { try $0.read(endianess: .littleEndian) })
        case .multipleInteger32:
            return .multipleInteger32(try readFixedLengthMultiValuedProperty(tag, size: 4) { try $0.read(endianess: .littleEndian) })
        case .multipleFloating32:
            return .multipleFloating32(try readFixedLengthMultiValuedProperty(tag, size: 4) { try $0.readFloat(endianess: .littleEndian) })
        case .multipleFloating64:
            return .multipleFloating64(try readFixedLengthMultiValuedProperty(tag, size: 8) { try $0.readDouble(endianess: .littleEndian) })
        case .multipleCurrency:
            return .multipleCurrency(try readFixedLengthMultiValuedProperty(tag, size: 8) { try $0.read(endianess: .littleEndian) })
        case .multipleFloatingTime:
            return .multipleFloatingTime(try readFixedLengthMultiValuedProperty(tag, size: 8) { try $0.readDouble(endianess: .littleEndian) })
        case .multipleInteger64:
            return .multipleInteger64(try readFixedLengthMultiValuedProperty(tag, size: 8) { try $0.read(endianess: .littleEndian) })
        case .multipleTime:
            return .multipleTime(try readFixedLengthMultiValuedProperty(tag, size: 8) { try FILETIME(dataStream: &$0).date })
        case .multipleGuid:
            return .multipleGuid(try readFixedLengthMultiValuedProperty(tag, size: 16) { try GUID(dataStream: &$0) })
        case .multipleString8:
            let codePage = string8CodePage
            return .multipleString8(try readVariableLengthMultiValuedProperty(tag) { String8(bytes: $0, codePage: codePage) })
        case .multipleString:
            return .multipleString(try readVariableLengthMultiValuedProperty(tag) { String(ptypString: $0) })
        case .multipleBinary:
            return .multipleBinary(try readVariableLengthMultiValuedProperty(tag) { Data($0) })
        }
    }

    /// A property's value as `type`, for MAPI's typed accessors. Writers do not always use the type [MS-OXPROPS] gives a property:
    /// PidTagBodyHtml is defined as PtypString, but is stored as PtypBinary, PtypString8 or PtypString, while MAPI reads it as bytes.
    /// So text is converted to bytes when bytes are asked for. Nothing else is converted: several accessors can read one property ID
    /// as different types (PidTagMessageSize and PidTagMessageSizeExtended share 0x0E08), and only the one for the stored type
    /// returns a value.
    internal func getValue<V>(id: UInt16, as type: V.Type) -> V? {
        guard let property = property(id: id), let typedValue = try? value(of: property), let value = typedValue.anyValue else {
            return nil
        }
        if let value = value as? V {
            return value
        }

        if V.self == Data.self {
            // A PtypString8's bytes are already in the message's code page, as a PtypBinary's would be. A PtypString has no
            // code page, so it is given as UTF-8.
            switch typedValue {
            case let .string8(string8): return string8.bytes as? V
            case let .string(string): return Data(string.utf8) as? V
            default: break
            }
        }

        return nil
    }

    /// Every property's value as MAPI's typed accessors expect it, keyed by property ID, for `description`.
    internal var anyValues: [UInt16: Any?] {
        var result = [UInt16: Any?]()
        result.reserveCapacity(positions.count)
        for (id, position) in positions {
            result[id] = try? value(of: property(at: position))?.anyValue
        }

        return result
    }
}
