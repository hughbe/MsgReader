//
//  MessageHeader.swift
//
//
//  Created by Hugh Bellamy on 21/07/2020.
//

import DataStream
import Foundation

/// [MS-OXMSG] 2.4.1 Header
/// The header of the property stream of a message: [MS-OXMSG] 2.4.1.1 for the top level of the .msg file, and 2.4.1.2 for an
/// embedded message. Recipient and attachment property streams have an 8-byte header of reserved bytes only (2.4.1.3).
public struct MessageHeader: Hashable, Sendable {
    /// Next Recipient ID (4 bytes): The ID to use for naming the next Recipient object storage if one is created inside the .msg.
    /// The naming convention to be used is specified in section 2.2.1. If no Recipient object storages are contained in the .msg file,
    /// this field MUST be set to 0.
    public let nextRecipientID: UInt32

    /// Next Attachment ID (4 bytes): The ID to use for naming the next Attachment object storage if one is created inside the .msg file.
    /// The naming convention to be used is specified in section 2.2.2. If no Attachment object storages are contained in the .msg file,
    /// this field MUST be set to 0.
    public let nextAttachmentID: UInt32

    /// Recipient Count (4 bytes): The number of Recipient objects.
    public let recipientCount: UInt32

    /// Attachment Count (4 bytes): The number of Attachment objects.
    public let attachmentCount: UInt32

    /// Reads the header. `topLevel` is true for the message at the top of the file, whose header has 8 more reserved bytes than
    /// an embedded message's.
    internal init(dataStream: inout DataStream, topLevel: Bool) throws {
        guard dataStream.remainingCount >= MessageHeader.size(topLevel: topLevel) else {
            throw MsgReadError.corrupted
        }

        /// Reserved (8 bytes): This field MUST be set to zero when writing a .msg file and MUST be ignored when reading a .msg file.
        dataStream.position += 8

        self.nextRecipientID = try dataStream.read(endianess: .littleEndian)
        self.nextAttachmentID = try dataStream.read(endianess: .littleEndian)
        self.recipientCount = try dataStream.read(endianess: .littleEndian)
        self.attachmentCount = try dataStream.read(endianess: .littleEndian)

        /// Reserved (8 bytes), top level only: This field MUST be set to 0 when writing a .msg file and MUST be ignored when reading
        /// a .msg file.
        if topLevel {
            dataStream.position += 8
        }
    }

    /// The size of the header: 32 bytes at the top level and 24 in an embedded message.
    internal static func size(topLevel: Bool) -> Int {
        return topLevel ? 32 : 24
    }
}
