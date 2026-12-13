//
//  MsgFile.swift
//
//
//  Created by Hugh Bellamy on 21/07/2020.
//
//

import CompoundFileReader
import DataStream
import Foundation
import MAPI

/// A .msg file ([MS-OXMSG]): a message, with its recipients and attachments.
///
/// Opening one reads the property streams of the message and of each recipient and attachment, and the named property mapping. It
/// reads no property values: each typed accessor (such as `subject`) and each `MessageProperty.value()` reads its own value when
/// called. Embedded messages are read when asked for.
///
/// A file that is damaged but readable opens: recipients and attachments that cannot be read are left out, and a value that cannot
/// be read makes its accessor return nil. `validate()` reports what is wrong.
public struct MsgFile: MessageObjectInternal, CustomStringConvertible {
    internal let propertyStream: PropertyStream

    /// [MS-OXMSG] 2.4.1.1 The header of the message's property stream.
    public let header: MessageHeader

    /// [MS-OXMSG] 2.2.3 The named property mapping, or nil if the file has none or it cannot be read.
    public let namedPropertyMapping: NamedPropertyMapping?

    /// The recipients whose storages can be read, in the order of their PidTagRowid properties.
    public let recipients: [Recipient]

    /// The attachments whose storages can be read, in the order of their PidTagAttachNumber properties.
    public let attachments: [Attachment]

    /// Reads a .msg file from its bytes.
    public init(data: Data) throws {
        try self.init(compoundFile: CompoundFile(data: data))
    }

    /// Reads a .msg file. With `memoryMapped`, the file is mapped into memory rather than read into it: see
    /// `CompoundFile.init(contentsOf:memoryMapped:)`.
    public init(contentsOf url: URL, memoryMapped: Bool = true) throws {
        try self.init(compoundFile: CompoundFile(contentsOf: url, memoryMapped: memoryMapped))
    }

    /// Reads the message at the root of a compound file.
    public init(compoundFile: CompoundFile) throws {
        try self.init(storage: compoundFile.rootStorage)
    }

    /// Reads a message stored in the layout of a .msg file, in any storage of a compound file.
    public init(storage: CompoundFileStorage) throws {
        let namedPropertyMapping = storage[NamedPropertyMapping.storageName].flatMap { try? NamedPropertyMapping(storage: $0) }
        let propertyStream = try PropertyStream(storage: storage, kind: .topLevelMessage, namedProperties: namedPropertyMapping)
        propertyStream.string8Encoding = propertyStream.ownString8Encoding ?? CodePage.defaultEncoding

        self.propertyStream = propertyStream
        self.header = propertyStream.header!
        self.namedPropertyMapping = namedPropertyMapping
        (self.recipients, self.attachments) = readRecipientsAndAttachments(of: storage, namedProperties: namedPropertyMapping,
                                                                            encoding: propertyStream.string8Encoding)
    }

    /// Checks the message, its recipients and attachments, and its embedded messages against [MS-OXMSG], and returns what does
    /// not match, such as a storage that cannot be read, a value whose stream is missing or a different size than its entry
    /// says, or a stream no property refers to. Reads every property value, so it takes longer than opening the file.
    public func validate() -> [MsgIssue] {
        var validator = MsgValidator()
        validator.validate(message: propertyStream, path: "", topLevel: true, namedPropertyMapping: namedPropertyMapping)
        return validator.issues
    }

    public var description: String {
        var s = propertiesDescription

        for recipient in recipients {
            s += "\(recipient)\n"
        }
        for attachment in attachments {
            s += "\(attachment)\n"
        }

        return s
    }
}
