//
//  MsgIssue.swift
//
//
//  Created by Hugh Bellamy on 13/12/2026.
//

import Foundation

/// Something in a .msg file that does not match [MS-OXMSG], found by `MsgFile.validate()`.
public struct MsgIssue: CustomStringConvertible, Sendable {
    /// The object the issue is in: the path of its storage from the message's storage, with "/" between names, such as
    /// "__attach_version1.0_#00000000/__substg1.0_3701000D" for an embedded message. Empty for the message itself.
    public let path: String

    public let kind: Kind

    public enum Kind: Sendable {
        /// A recipient, attachment or embedded message storage whose property stream cannot be read. `recipients`, `attachments`
        /// and `embeddedMessage` leave it out.
        case unreadableObject(name: String, error: Error)

        /// The message header's Recipient Count differs from the number of recipient storages.
        case recipientCountMismatch(header: UInt32, storages: Int)

        /// The message header's Attachment Count differs from the number of attachment storages.
        case attachmentCountMismatch(header: UInt32, storages: Int)

        /// A property stream entry with the same property ID as an earlier one. `index` is its position in the stream. Only the
        /// first entry with an ID is used.
        case duplicateProperty(tag: UInt32, index: Int)

        /// A property whose value cannot be read: its stream is missing or damaged, or its contents do not parse.
        case unreadableValue(tag: UInt32, error: Error)

        /// A property whose entry gives its value a different size than its stream has. A string's size may include its terminating
        /// NUL character, so it may be one byte (PtypString8) or two (PtypString) larger than its stream.
        case sizeMismatch(tag: UInt32, entrySize: UInt32, streamSize: UInt64)

        /// A named property (ID 0x8000 or more) the named property mapping does not name.
        case unmappedNamedProperty(tag: UInt32)

        /// A value stream ("__substg1.0_...") no property entry refers to: left over from a deleted or changed property, or added
        /// by other software.
        case unreferencedStream(name: String)

        /// A stream or storage [MS-OXMSG] does not define for this object.
        case unexpectedEntry(name: String)

        /// The named property mapping storage is there but one of its streams is missing or cannot be read.
        case unreadableNamedPropertyMapping(error: Error)

        /// An entry of the named property mapping that cannot be read. `index` is its position in the entry stream.
        case unreadableNamedPropertyEntry(index: Int)

        /// An entry of the named property mapping that gives the same name as an earlier entry, `firstIndex`, but another ID.
        /// [MS-OXMSG] 2.2.3.1.2 allows one entry for each named property.
        case duplicateNamedPropertyEntry(index: Int, firstIndex: Int)
    }

    public var description: String {
        let place = path.isEmpty ? "message" : shown(path)
        func tagString(_ tag: UInt32) -> String {
            return "0x" + PropertyStream.hex(tag)
        }

        switch kind {
        case let .unreadableObject(name, error):
            return "\(place): \(shown(name)) cannot be read: \(error)"
        case let .recipientCountMismatch(header, storages):
            return "\(place): the header counts \(header) recipients, but there are \(storages) recipient storages"
        case let .attachmentCountMismatch(header, storages):
            return "\(place): the header counts \(header) attachments, but there are \(storages) attachment storages"
        case let .duplicateProperty(tag, index):
            return "\(place): property entry \(index) (\(tagString(tag))) repeats the ID of an earlier entry"
        case let .unreadableValue(tag, error):
            return "\(place): the value of property \(tagString(tag)) cannot be read: \(error)"
        case let .sizeMismatch(tag, entrySize, streamSize):
            return "\(place): property \(tagString(tag)) has size \(entrySize) in its entry, but its stream has \(streamSize) bytes"
        case let .unmappedNamedProperty(tag):
            return "\(place): named property \(tagString(tag)) is not in the named property mapping"
        case let .unreferencedStream(name):
            return "\(place): no property refers to stream \(shown(name))"
        case let .unexpectedEntry(name):
            return "\(place): unexpected stream or storage \(shown(name))"
        case let .unreadableNamedPropertyMapping(error):
            return "\(place): the named property mapping cannot be read: \(error)"
        case let .unreadableNamedPropertyEntry(index):
            return "\(place): named property mapping entry \(index) cannot be read"
        case let .duplicateNamedPropertyEntry(index, firstIndex):
            return "\(place): named property mapping entry \(index) repeats the name of entry \(firstIndex)"
        }
    }
}

/// A stream or storage name with its control characters shown, such as the 0x05 that starts "\u{05}SummaryInformation".
private func shown(_ name: String) -> String {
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
