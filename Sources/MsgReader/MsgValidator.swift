//
//  MsgValidator.swift
//
//
//  Created by Hugh Bellamy on 13/12/2026.
//

import CompoundFileReader
import Foundation
import MAPI

/// Checks a message and everything in it for `MsgFile.validate()`.
internal struct MsgValidator: Sendable {
    private enum ObjectKind: Sendable {
        case message(topLevel: Bool)
        case recipient
        case attachment
    }

    private(set) var issues = [MsgIssue]()

    private mutating func add(_ path: String, _ kind: MsgIssue.Kind) {
        issues.append(MsgIssue(path: path, kind: kind))
    }

    private static func join(_ path: String, _ name: String) -> String {
        return path.isEmpty ? name : path + "/" + name
    }

    mutating func validate(message stream: PropertyStream, path: String, topLevel: Bool, namedPropertyMapping: NamedPropertyMapping?) {
        let storage = stream.storage

        if topLevel, let mappingStorage = storage[NamedPropertyMapping.storageName] {
            if let mapping = namedPropertyMapping {
                for index in mapping.unreadableEntries {
                    add(path, .unreadableNamedPropertyEntry(index: index))
                }

                var firstIndexes = [NamedProperty: Int]()
                for entry in mapping.entries {
                    if let firstIndex = firstIndexes[entry.property] {
                        add(path, .duplicateNamedPropertyEntry(index: entry.index, firstIndex: firstIndex))
                    } else {
                        firstIndexes[entry.property] = entry.index
                    }
                }
            } else {
                do {
                    _ = try NamedPropertyMapping(storage: mappingStorage)
                } catch {
                    add(path, .unreadableNamedPropertyMapping(error: error))
                }
            }
        }

        let references = validateProperties(stream, path: path)
        validateChildren(of: stream, path: path, kind: .message(topLevel: topLevel), references: references)

        var recipientStorages = 0
        var attachmentStorages = 0
        for child in storage.orderedChildren where child.isStorage {
            let childPath = MsgValidator.join(path, child.name)
            if child.name.hasPrefix(Recipient.storagePrefix) {
                recipientStorages += 1
                do {
                    let recipient = try PropertyStream(storage: child, kind: .recipientOrAttachment, namedProperties: stream.namedProperties,
                                                       inheritedEncoding: stream.string8Encoding)
                    let references = validateProperties(recipient, path: childPath)
                    validateChildren(of: recipient, path: childPath, kind: .recipient, references: references)
                } catch {
                    add(path, .unreadableObject(name: child.name, error: error))
                }
            } else if child.name.hasPrefix(Attachment.storagePrefix) {
                attachmentStorages += 1
                do {
                    let attachment = try PropertyStream(storage: child, kind: .recipientOrAttachment, namedProperties: stream.namedProperties,
                                                        inheritedEncoding: stream.string8Encoding)
                    let references = validateProperties(attachment, path: childPath)
                    validateChildren(of: attachment, path: childPath, kind: .attachment, references: references)
                    validateEmbeddedMessage(of: attachment, path: childPath)
                } catch {
                    add(path, .unreadableObject(name: child.name, error: error))
                }
            }
        }

        if let header = stream.header {
            if Int(header.recipientCount) != recipientStorages {
                add(path, .recipientCountMismatch(header: header.recipientCount, storages: recipientStorages))
            }
            if Int(header.attachmentCount) != attachmentStorages {
                add(path, .attachmentCountMismatch(header: header.attachmentCount, storages: attachmentStorages))
            }
        }
    }

    /// [MS-OXMSG] 2.2.2.1 An attachment whose PidTagAttachMethod is afEmbeddedMessage holds a message in its "__substg1.0_3701000D"
    /// storage.
    private mutating func validateEmbeddedMessage(of attachment: PropertyStream, path: String) {
        guard attachment.getValue(id: PropertyId.tagAttachMethod.rawValue, as: Int32.self) == AttachMethod.embeddedMessage.rawValue,
              let embedded = attachment.storage[Attachment.objectStorageName], embedded.isStorage else {
            return
        }

        let embeddedPath = MsgValidator.join(path, Attachment.objectStorageName)
        do {
            let message = try PropertyStream(storage: embedded, kind: .embeddedMessage, namedProperties: attachment.namedProperties,
                                             inheritedEncoding: attachment.string8Encoding)
            validate(message: message, path: embeddedPath, topLevel: false, namedPropertyMapping: attachment.namedProperties)
        } catch {
            add(path, .unreadableObject(name: Attachment.objectStorageName, error: error))
        }
    }

    /// The names of the streams and storages an object's properties refer to.
    private struct References: Sendable {
        var names = Set<String>()
        /// For each variable-length multiple-valued property's length stream, the number of value streams it has.
        var valueCounts = [String: Int]()

        func contains(_ name: String) -> Bool {
            if names.contains(name) {
                return true
            }

            // "__substg1.0_XXXXXXXX-YYYYYYYY": value YYYYYYYY of a multiple-valued property.
            guard let dash = name.lastIndex(of: "-"), let count = valueCounts[String(name[..<dash])],
                  let index = UInt32(name[name.index(after: dash)...], radix: 16) else {
                return false
            }

            return index < count
        }
    }

    private mutating func validateProperties(_ stream: PropertyStream, path: String) -> References {
        var references = References()
        var seen = Set<UInt16>()
        for position in stream.entries.indices {
            let property = stream.property(at: position)
            guard seen.insert(property.id).inserted else {
                add(path, .duplicateProperty(tag: property.tag, index: position))
                continue
            }

            if property.id >= 0x8000 && property.namedProperty == nil {
                add(path, .unmappedNamedProperty(tag: property.tag))
            }

            guard let name = property.streamName else {
                continue
            }

            references.names.insert(name)
            if PropertyStream.isVariableLengthMultiValued(property.type), let lengths = stream.storage[name], lengths.isStream {
                references.valueCounts[name] = Int(clamping: lengths.count) / (property.type == .multipleBinary ? 8 : 4)
            }

            do {
                _ = try property.value()
            } catch {
                add(path, .unreadableValue(tag: property.tag, error: error))
                continue
            }

            /// [MS-OXMSG] 2.4.2.2 Size (4 bytes): the size of the value. PtypObject values are storages and have no size.
            guard property.type != .objectOrEmbeddedTable, let valueStream = stream.storage[name], valueStream.isStream else {
                continue
            }

            let entrySize = UInt32(truncatingIfNeeded: property.entryValue)
            let streamSize = valueStream.count
            let terminator: UInt64 = property.type == .string8 ? 1 : property.type == .string ? 2 : 0
            if UInt64(entrySize) != streamSize && (terminator == 0 || UInt64(entrySize) != streamSize + terminator) {
                add(path, .sizeMismatch(tag: property.tag, entrySize: entrySize, streamSize: streamSize))
            }
        }

        return references
    }

    /// Reports the object's streams and storages that no property refers to and the format does not define.
    private mutating func validateChildren(of stream: PropertyStream, path: String, kind: ObjectKind, references: References) {
        for child in stream.storage.orderedChildren {
            let name = child.name
            if name == PropertyStream.name || references.contains(name) {
                continue
            }
            if name.hasPrefix("__substg1.0_") {
                add(path, .unreferencedStream(name: name))
                continue
            }

            switch kind {
            case let .message(topLevel):
                if child.isStorage && (name.hasPrefix(Recipient.storagePrefix) || name.hasPrefix(Attachment.storagePrefix)) {
                    continue
                }
                if topLevel && child.isStorage && name == NamedPropertyMapping.storageName {
                    continue
                }
            case .recipient, .attachment:
                break
            }

            add(path, .unexpectedEntry(name: name))
        }
    }
}
