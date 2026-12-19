//
//  NamedPropertyMapping.swift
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

/// [MS-OXMSG] 2.2.3 Named Property Mapping Storage
/// The mapping from the property IDs of named properties (0x8000 and above) to their names, read from the storage named
/// "__nameid_version1.0" at the top level of the .msg file. It applies to the message and all of its objects, embedded messages included.
///
/// [MS-OXMSG] 2.2.3.1 Property ID to Property Name Mapping
/// The streams specified in the following sections MUST be present inside the named property mapping storage.
public struct NamedPropertyMapping: Sendable {
    internal static let storageName = MsgFile.EntryNames.namedPropertyMapping

    /// One entry of the entry stream ([MS-OXMSG] 2.2.3.1.2).
    public struct Entry: Hashable, Sendable {
        /// The position of the entry in the entry stream, counting from 0.
        public let index: Int

        /// Property Index (2 bytes): Sequentially increasing, zero-based index. This MUST be 0 for the first named property, 1 for the
        /// second, and so on.
        public let propertyIndex: UInt16

        /// GUID Index (15 bits): 1 for PS_MAPI, 2 for PS_PUBLIC_STRINGS, and 3 or more for the GUID at that index minus 3 in the GUID stream.
        public let guidIndex: UInt16

        /// Name Identifier/String Offset (4 bytes): the LID of a numerical named property, or the offset of a string named property's
        /// name in the string stream.
        public let nameIdentifierOrStringOffset: UInt32

        /// The property's name.
        public let property: NamedProperty

        /// The property ID the entry names: 0x8000 plus its property index.
        public var id: UInt16 { 0x8000 + propertyIndex }
    }

    /// The entries that could be read, in the order of the entry stream.
    public let entries: [Entry]

    /// The positions in the entry stream of entries that could not be read: a GUID index or string offset outside its stream, an
    /// undefined GUID index of 0, or a property index too large for a property ID. They are not in `entries`.
    public let unreadableEntries: [Int]

    private let names: [UInt16: NamedProperty]
    private let ids: [NamedProperty: UInt16]
    /// For a name more than one entry gives, the IDs after the first, in entry stream order. Empty in a file that follows the spec.
    private let laterIDs: [NamedProperty: [UInt16]]

    /// Reads the mapping from the named property mapping storage. Throws if one of its three streams is missing or cannot be read.
    public init(storage: CompoundFileStorage) throws {
        func stream(_ name: String) throws -> DataStream {
            guard let entry = storage[name] else {
                throw MsgReadError.missingStream(name: name)
            }

            return try entry.readDataStream()
        }

        /// [MS-OXMSG] 2.2.3.1.1 GUID Stream
        /// The GUID stream MUST be named "__substg1.0_00020102". It MUST store the property set GUID part of the property name
        /// of all named properties in the Message object or any of its subobjects, except for those named properties that have
        /// PS_MAPI or PS_PUBLIC_STRINGS, as described in [MSOXPROPS] section 1.3.2, as their property set GUID.
        /// The GUIDs are stored in the stream consecutively like an array. If there are multiple named properties
        /// that have the same property set GUID, then the GUID is stored only once and all the named
        /// properties will refer to it by its index.
        var guidDataStream = try stream("__substg1.0_00020102")
        func getGuid(index: Int) throws -> GUID {
            guard index >= 0 && index < guidDataStream.count / 16 else {
                throw MsgReadError.corrupted
            }

            guidDataStream.position = index * 16
            return try GUID(dataStream: &guidDataStream)
        }

        /// [MS-OXMSG] 2.2.3.1.3 String Stream
        /// The string stream MUST be named "__substg1.0_00040102". It MUST consist of one entry for each
        /// string named property, and all entries MUST be arranged consecutively, like in an array.
        /// As specified in section 2.2.3.1.2, the offset, in bytes, to use for a particular property is stored in the
        /// corresponding entry in the entry stream. That is a byte offset into the string stream from where the
        /// entry for the property can be read. The strings MUST NOT be null-terminated. Implementers can add a
        /// terminating null character to the string after they read it from the stream, if one is required by the
        /// implementer's programming language.
        var stringDataStream = try stream("__substg1.0_00040102")
        func getString(offset: UInt32) throws -> String {
            guard Int(clamping: offset) <= stringDataStream.count - 4 else {
                throw MsgReadError.corrupted
            }

            stringDataStream.position = Int(offset)

            /// Name Length (4 bytes): The length of the following Name field in bytes.
            let nameLength: UInt32 = try stringDataStream.read(endianess: .littleEndian)
            guard Int(clamping: nameLength) <= stringDataStream.remainingCount else {
                throw MsgReadError.corrupted
            }

            /// Name (variable): A Unicode string that is the name of the property. A new entry MUST always start
            /// on a 4 byte boundary; therefore, if the size of the Name field is not an exact multiple of 4, and
            /// another Name field entry occurs after it, null characters MUST be appended to the stream after it
            /// until the 4-byte boundary is reached. The Name Length field for the next entry will then start at
            /// the beginning of the next 4-byte boundary.
            return String(ptypString: Data(try stringDataStream.readBytes(count: Int(nameLength))))
        }

        /// [MS-OXMSG] 2.2.3.1.2 Entry Stream
        /// The entry stream MUST be named "__substg1.0_00030102" and consist of 8-byte entries, one for
        /// each named property being stored. The properties are assigned unique numeric IDs (distinct from
        /// any property ID assignment) starting from a base of 0x8000. The IDs MUST be numbered
        /// consecutively, like an array. In this stream, there MUST be exactly one entry for each named property
        /// of the Message object or any of its subobjects. The index of the entry for a particular ID is calculated
        /// by subtracting 0x8000 from it. For example, if the ID is 0x8005, the index for the corresponding 8-
        /// byte entry would be 0x8005 – 0x8000 = 5. The index can then be multiplied by 8 to get the actual
        /// byte offset into the stream from where to start reading the corresponding storage.
        var entryDataStream = try stream("__substg1.0_00030102")
        let count = entryDataStream.count / 8
        var entries = [Entry]()
        var unreadableEntries = [Int]()
        var names = [UInt16: NamedProperty]()
        var ids = [NamedProperty: UInt16]()
        var laterIDs = [NamedProperty: [UInt16]]()
        entries.reserveCapacity(count)
        names.reserveCapacity(count)
        ids.reserveCapacity(count)
        for index in 0..<count {
            /// Name Identifier/String Offset (4 bytes): If this property is a numerical named property (as
            /// specified by the Property Kind subfield of the Index and Kind Information field), this value is
            /// the LID part of the PropertyName structure, as specified in [MS-OXCDATA] section 2.6.1. If this
            /// property is a string named property, this value is the offset in bytes into the strings stream
            /// where the value of the Name field of the PropertyName structure is located.
            let nameIdentifierOrStringOffset: UInt32 = try entryDataStream.read(endianess: .littleEndian)

            /// [MS-OXMSG] 2.2.3.1.2.1 Index and Kind Information
            /// GUID Index (15 bits): Index into the GUID stream.
            /// Property Kind (1 bit): Bit indicating the type of the property; zero (0) if numerical named property
            /// and 1 if string named property.
            let indexAndKind: UInt16 = try entryDataStream.read(endianess: .littleEndian)
            let guidIndex = indexAndKind >> 1
            let isStringNamed = indexAndKind & 1 == 1

            /// Property Index (2 bytes): Sequentially increasing, zero-based index. This MUST be 0 for the first
            /// named property, 1 for the second, and so on.
            let propertyIndex: UInt16 = try entryDataStream.read(endianess: .littleEndian)

            let guid: GUID
            switch guidIndex {
            case 1:
                /// Always use the PS_MAPI property set, as specified in [MS-OXPROPS] section 1.3.2. No GUID is stored in the GUID stream.
                guid = CommonlyUsedPropertySet.mapi.guid
            case 2:
                /// Always use the PS_PUBLIC_STRINGS property set, as specified in [MS-OXPROPS] section 1.3.2. No GUID is stored in the GUID stream.
                guid = CommonlyUsedPropertySet.publicStrings.guid
            default:
                /// Use Value minus 3 as the index of the GUID into the GUID stream. For example, if the GUID index is 5,
                /// the third GUID (5 minus 3, resulting in a zero-based index of 2) is used as the GUID for the name
                /// property being derived. A GUID index of 0 has no meaning.
                guard let found = try? getGuid(index: Int(guidIndex) - 3) else {
                    unreadableEntries.append(index)
                    continue
                }

                guid = found
            }

            let property: NamedProperty
            if isStringNamed {
                guard let name = try? getString(offset: nameIdentifierOrStringOffset) else {
                    unreadableEntries.append(index)
                    continue
                }

                property = NamedProperty(guid: guid, name: name)
            } else {
                property = NamedProperty(guid: guid, lid: nameIdentifierOrStringOffset)
            }

            guard propertyIndex < 0x8000 else {
                unreadableEntries.append(index)
                continue
            }

            let entry = Entry(index: index, propertyIndex: propertyIndex, guidIndex: guidIndex,
                              nameIdentifierOrStringOffset: nameIdentifierOrStringOffset, property: property)
            entries.append(entry)
            if names[entry.id] == nil {
                names[entry.id] = property
            }
            if ids[property] == nil {
                ids[property] = entry.id
            } else {
                laterIDs[property, default: []].append(entry.id)
            }
        }

        self.entries = entries
        self.unreadableEntries = unreadableEntries
        self.names = names
        self.ids = ids
        self.laterIDs = laterIDs
    }

    /// The name of the named property with this property ID (0x8000 or more).
    public func property(id: UInt16) -> NamedProperty? {
        return names[id]
    }

    /// The property ID of a named property in this file. If more than one entry gives the name, the first entry's ID: see `ids(of:)`.
    public func id(of property: NamedProperty) -> UInt16? {
        return ids[property]
    }

    /// Every property ID the mapping gives a named property, in entry stream order. [MS-OXMSG] 2.2.3.1.2 allows one, but some
    /// writers give a name more than one ID, and use different ones in different objects.
    public func ids(of property: NamedProperty) -> [UInt16] {
        guard let first = ids[property] else {
            return []
        }

        return [first] + (laterIDs[property] ?? [])
    }

    /// Calls `body` with each ID of a named property, in entry stream order, until it returns a value.
    internal func firstID<T>(of property: NamedProperty, where body: (UInt16) -> T?) -> T? {
        guard let first = ids[property] else {
            return nil
        }
        if let result = body(first) {
            return result
        }
        for id in laterIDs[property] ?? [] {
            if let result = body(id) {
                return result
            }
        }

        return nil
    }

    /// Names keyed by property index (the ID minus 0x8000), as MAPI's `propertiesString` takes them.
    internal var namesByPropertyIndex: [UInt16: NamedProperty] {
        var result = [UInt16: NamedProperty]()
        result.reserveCapacity(names.count)
        for (id, property) in names {
            result[id - 0x8000] = property
        }

        return result
    }
}

extension NamedPropertyMapping {
    static let guidStreamName = "__substg1.0_00020102"
    static let entryStreamName = "__substg1.0_00030102"
    static let stringStreamName = "__substg1.0_00040102"
    static let idToNameStreams: Set<String> = [guidStreamName, entryStreamName, stringStreamName]

    /// [MS-OXMSG] 2.2.3.2 The number of name-to-ID streams, which are hash buckets.
    static let bucketCount = 0x1F

    /// [MS-OXMSG] 2.2.3.2.3 The name of name-to-ID stream `bucket` (0 to 30): "__substg1.0_10000102" to "__substg1.0_101E0102".
    static func nameToIdStreamName(bucket: Int) -> String {
        return "__substg1.0_" + PropertyStream.hex(UInt32(0x1000 + bucket) << 16 | 0x0102)
    }

    /// [MS-OXMSG] 2.2.3.2.2.1 The name-to-ID stream a name's record is in: (ID XOR (GUID index << 1 | kind)) MOD 0x1F, where
    /// ID is a numerical name's number or a string name's CRC-32.
    static func bucket(hashed: UInt32, guidIndex: UInt16, isString: Bool) -> Int {
        return Int((hashed ^ (UInt32(guidIndex) << 1 | (isString ? 1 : 0))) % UInt32(bucketCount))
    }

    /// [MS-OXMSG] 2.2.3.2.2.1 The CRC-32 a string name is hashed by, of its UTF-16LE characters.
    ///
    /// <1> If the string named property belongs to the PS_INTERNET_HEADERS property set, then Outlook will convert the
    /// Unicode property name to lower case before computing the equivalent CRC-32 for it.
    static func crc32(stringName: String, guid: GUID) -> UInt32 {
        let name = guid == CommonlyUsedPropertySet.internetHeaders.guid ? stringName.lowercased() : stringName
        var crc: UInt32 = 0
        for unit in name.utf16 {
            crc = crcTable[Int((crc ^ UInt32(unit & 0xFF)) & 0xFF)] ^ (crc >> 8)
            crc = crcTable[Int((crc ^ UInt32(unit >> 8)) & 0xFF)] ^ (crc >> 8)
        }
        return crc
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
}
