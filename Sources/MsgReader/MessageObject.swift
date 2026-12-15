//
//  MessageObject.swift
//
//
//  Created by Hugh Bellamy on 21/09/2020.
//

import CompoundFileReader
import Foundation
import MAPI

/// An object in a .msg file with properties of its own: the message (`MsgFile`), a `Recipient`, an `Attachment` or an
/// `EmbeddedMessage`.
///
/// MAPI's typed accessors (such as `subject`, `displayName` or `attachDataBinary`) read one property each. `properties` lists every
/// property, including ones MAPI has no accessor for, with its tag, flags and raw bytes.
public protocol MessageObject: MessageStorage, Sendable {
    /// The storage holding the object in the compound file.
    var storage: CompoundFileStorage { get }

    /// Every property, in the order of the object's property stream ([MS-OXMSG] 2.4). Reads no values.
    var properties: [MessageProperty] { get }

    /// The property with this ID. If the property stream has more than one entry with the ID, the first.
    func property(id: UInt16) -> MessageProperty?

    /// The named property with this name, if the message's named property mapping has it. If the mapping gives the name more than
    /// one ID, the property with the first of them that the object has.
    func property(name: NamedProperty) -> MessageProperty?

    /// The code page of the object's PtypString8 values: the code page in its PidTagMessageCodepage property, or else its
    /// PidTagInternetCodepage property, or else that of the message it belongs to, or else Windows-1252 (1252). A code page
    /// that can't decode PtypString8 values, such as UTF-16 or one CodePages doesn't support, is passed over.
    var string8CodePage: UInt32 { get }
}

public extension MessageObject {
    /// The property with this ID.
    func property(_ id: PropertyId) -> MessageProperty? {
        return property(id: id.rawValue)
    }
}

internal protocol MessageObjectInternal: MessageObject {
    var propertyStream: PropertyStream { get }
}

extension MessageObjectInternal {
    public var storage: CompoundFileStorage {
        return propertyStream.storage
    }

    public var properties: [MessageProperty] {
        return propertyStream.properties
    }

    public func property(id: UInt16) -> MessageProperty? {
        return propertyStream.property(id: id)
    }

    public func property(name: NamedProperty) -> MessageProperty? {
        return propertyStream.namedProperties?.firstID(of: name) { propertyStream.property(id: $0) }
    }

    public var string8CodePage: UInt32 {
        return propertyStream.string8CodePage
    }

    public func getProperty<T>(id: UInt16) -> T? {
        return propertyStream.getValue(id: id, as: T.self)
    }

    public func getProperty<T>(name: NamedProperty) -> T? {
        return propertyStream.namedProperties?.firstID(of: name) { propertyStream.property(id: $0) != nil ? $0 : nil }
            .flatMap { getProperty(id: $0) }
    }

    internal var propertiesDescription: String {
        return propertiesString(properties: propertyStream.anyValues,
                                namedProperties: propertyStream.namedProperties?.namesByPropertyIndex)
    }
}

/// [MS-OXMSG] 2.2.1 Recipient Object Storage and 2.2.2 Attachment Object Storage
/// The recipients and attachments of a message, from the storages named "__recip_version1.0_#XXXXXXXX" and
/// "__attach_version1.0_#XXXXXXXX" in its storage. They are in the order of their PidTagRowid and PidTagAttachNumber properties,
/// then of their storage names. A storage whose property stream cannot be read is left out: `MsgFile.check()` reports it.
internal func readRecipientsAndAttachments(of storage: CompoundFileStorage, namedProperties: NamedPropertyMapping?,
                                           codePage: UInt32) -> (recipients: [Recipient], attachments: [Attachment]) {
    var recipients = [Recipient]()
    var attachments = [Attachment]()
    for child in storage.orderedChildren where child.isStorage {
        if child.name.hasPrefix(Recipient.storagePrefix) {
            if let recipient = try? Recipient(storage: child, namedProperties: namedProperties, codePage: codePage) {
                recipients.append(recipient)
            }
        } else if child.name.hasPrefix(Attachment.storagePrefix) {
            if let attachment = try? Attachment(storage: child, namedProperties: namedProperties, codePage: codePage) {
                attachments.append(attachment)
            }
        }
    }

    // Sorting the positions keeps storage order among equal keys.
    let recipientKeys = recipients.map { $0.rowid ?? 0 }
    let attachmentKeys = attachments.map { $0.attachNumber ?? 0 }
    let recipientOrder = recipients.indices.sorted { (recipientKeys[$0], $0) < (recipientKeys[$1], $1) }
    let attachmentOrder = attachments.indices.sorted { (attachmentKeys[$0], $0) < (attachmentKeys[$1], $1) }
    return (recipientOrder.map { recipients[$0] }, attachmentOrder.map { attachments[$0] })
}
