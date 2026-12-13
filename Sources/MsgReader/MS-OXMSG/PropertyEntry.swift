//
//  PropertyEntry.swift
//
//
//  Created by Hugh Bellamy on 21/07/2020.
//
//

import DataStream
import Foundation
import MAPI

/// [MS-OXMSG] 2.4.2 Data
/// The data inside the property stream MUST be an array of 16-byte entries. The number of properties, each represented by one entry,
/// can be determined by first measuring the size of the property stream, then subtracting the size of the header from it, and then dividing
/// the result by the size of one entry.
/// The structure of each entry, representing one property, depends on whether the property is a fixed length property or not.
internal struct PropertyEntry: Sendable {
    /// Property Tag (4 bytes): The property tag of the property: its type in the low 16 bits and its ID in the high 16 bits.
    let tag: UInt32

    /// Flags (4 bytes): Flags giving context to the property. Possible values for this field are given in the following table. Any bitwise
    /// combination of the flags is valid.
    let flags: UInt32

    /// Value (8 bytes): For a fixed length property, this field contains a Fixed Length Property Value structure, as specified in section
    /// 2.4.2.1.1.
    /// [MS-OXMSG] 2.4.2.1.1 Fixed Length Property Value
    /// Data (variable): The value of the property. The size of this field depends upon the property type, which is specified in the
    /// Property Tag field, as specified in section 2.4.2.1. The size required for each property type is specified in [MS-OXCDATA]
    /// section 2.11.1.
    /// Reserved (variable): This field MUST be ignored when reading a .msg file. The size of the Reserved field is the difference
    /// between 8 bytes and the size of the Data field; if the size of the Reserved field is greater than 0, this field MUST be set to
    /// 0 when writing a .msg file.
    /// [MS-OXMSG] 2.4.2.2 Variable Length Property or Multiple-Valued Property Entry
    /// For any other property, the field holds Size (4 bytes), the size of the value, followed by Reserved (4 bytes).
    let value: UInt64

    init(dataStream: inout DataStream) throws {
        self.tag = try dataStream.read(endianess: .littleEndian)
        self.flags = try dataStream.read(endianess: .littleEndian)
        self.value = try dataStream.read(endianess: .littleEndian)
    }

    var id: UInt16 { UInt16(truncatingIfNeeded: tag >> 16) }

    var type: PropertyType { PropertyType(rawValue: UInt16(truncatingIfNeeded: tag)) ?? .unknown }
}
