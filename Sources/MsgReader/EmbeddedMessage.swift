//
//  EmbeddedMesssage.swift
//  
//
//  Created by Hugh Bellamy on 23/10/2020.
//

import CompoundFileReader
import Foundation
import MAPI

/// [MS-OXMSG] 2.2.2.1 Embedded Message Object Storage
/// A message attached to another message, read from the storage named "__substg1.0_3701000D" in its Attachment object storage.
public struct EmbeddedMessage: MessageObjectInternal, CustomStringConvertible, Sendable {
    internal let propertyStream: PropertyStream

    /// [MS-OXMSG] 2.4.1.2 The header of the embedded message's property stream.
    public let header: MessageHeader

    /// The recipients whose storages can be read, in the order of their PidTagRowid properties.
    public let recipients: [Recipient]

    /// The attachments whose storages can be read, in the order of their PidTagAttachNumber properties.
    public let attachments: [Attachment]

    /// Reads the embedded message. `codePage` is the PtypString8 code page of the attachment it belongs to, used unless the embedded
    /// message names a code page of its own.
    internal init(storage: CompoundFileStorage, namedProperties: NamedPropertyMapping?, codePage: UInt32) throws {
        let propertyStream = try PropertyStream(storage: storage, kind: .embeddedMessage, namedProperties: namedProperties,
                                                inheritedCodePage: codePage)
        self.propertyStream = propertyStream
        self.header = propertyStream.header!
        (self.recipients, self.attachments) = readRecipientsAndAttachments(of: storage, namedProperties: namedProperties,
                                                                            codePage: propertyStream.string8CodePage)
    }

    
    public var description: String {
        return propertiesDescription
    }
}
