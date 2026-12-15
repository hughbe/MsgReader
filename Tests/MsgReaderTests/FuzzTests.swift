//
//  FuzzTests.swift
//
//
//  A damaged .msg file must make MsgReader throw, return nil or report an issue, never crash or hang. Damage to a .msg file
//  only reaches MsgReader's own code if it lands inside the streams it parses, so these tests find where each stream's bytes
//  are in a small real file and damage them there: property entries and their types, value and length streams, the named
//  property mapping, and stream sizes. Then they use the whole public API on the result, down into attached messages.
//
//  Iteration i is the same on every run. The default takes a few seconds; set FUZZ_ITERATIONS for a long run, for example
//  FUZZ_ITERATIONS=100000 swift test --filter FuzzTests.
//

import CompoundFileReader
import CompressedRtf
import Foundation
import MAPI
import MsgReader
import XCTest

private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

/// Where a stream's bytes are in the file.
private struct StreamLayout {
    let name: String
    let size: Int
    let sizeOffset: Int          // Offset of the directory entry's stream size.
    let unitSize: Int
    let unitOffsets: [Int]       // File offset of each sector (or mini sector) of the stream.

    func offset(_ position: Int) -> Int {
        return unitOffsets[position / unitSize] + position % unitSize
    }
}

private struct Seed {
    let data: Data
    let streams: [StreamLayout]
}

private func layout(of data: Data) -> [StreamLayout] {
    guard let file = try? CompoundFile(data: data) else {
        return []
    }
    let perSector = file.sectorSize / 128
    var result = [StreamLayout]()
    var queue = [file.rootStorage]
    var seen = Set<UInt32>()
    while let storage = queue.popLast() {
        for child in storage.orderedChildren where seen.insert(child.entryID).inserted {
            if child.isStorage {
                queue.append(child)
                continue
            }
            guard child.count > 0, let chain = try? child.sectorChain() else {
                continue
            }
            let mini = child.usesMiniStream
            let unitOffsets: [Int] = chain.map { sector in
                if mini {
                    let position = Int(sector) * 64
                    return (Int(file.miniStreamSectorLocations[position / file.sectorSize]) + 1) * file.sectorSize + position % file.sectorSize
                }
                return (Int(sector) + 1) * file.sectorSize
            }
            let id = Int(child.entryID)
            let directorySector = Int(file.directorySectorLocations[id / perSector])
            result.append(StreamLayout(name: child.name, size: Int(child.count),
                                       sizeOffset: (directorySector + 1) * file.sectorSize + (id % perSector) * 128 + 120,
                                       unitSize: mini ? 64 : file.sectorSize, unitOffsets: unitOffsets))
        }
    }
    return result
}

private let propertyTypes: [UInt16] = [0x0002, 0x0003, 0x0004, 0x0005, 0x0006, 0x0007, 0x000A, 0x000B, 0x000D, 0x0014,
                                       0x001E, 0x001F, 0x0040, 0x0048, 0x00FB, 0x00FD, 0x00FE, 0x0102, 0x1002, 0x1003,
                                       0x1004, 0x1005, 0x1006, 0x1007, 0x1014, 0x101E, 0x101F, 0x1040, 0x1048, 0x1102]
private let interesting: [UInt32] = [0, 1, 2, 3, 4, 7, 8, 0x7F, 0x80, 0xFF, 0x100, 0x1000, 0x7FFF, 0x8000, 0xFFFF,
                                     0x10000, 0x7FFFFFFF, 0x80000000, 0xFFFFFFFE, 0xFFFFFFFF]

private func mutate(_ seeds: [Seed], _ i: Int) -> Data {
    var rng = SplitMix64(state: UInt64(i) &* 0x51ED27)
    let seed = seeds[Int.random(in: 0..<seeds.count, using: &rng)]
    var data = seed.data
    guard !seed.streams.isEmpty else {
        return data
    }
    func put32(_ value: UInt32, at offset: Int) {
        for k in 0..<4 where offset + k < data.count {
            data[offset + k] = UInt8(truncatingIfNeeded: value >> (8 * UInt32(k)))
        }
    }
    let properties = seed.streams.filter { $0.name == "__properties_version1.0" }
    let named = seed.streams.filter { ["__substg1.0_00020102", "__substg1.0_00030102", "__substg1.0_00040102"].contains($0.name) }
    for _ in 0..<Int.random(in: 1...4, using: &rng) {
        switch Int.random(in: 0..<12, using: &rng) {
        case 0...3: // Change a property entry's type, so its value is decoded as another type.
            guard let stream = properties.randomElement(using: &rng) else { break }
            let header = stream.size % 16 == 0 ? (stream.size >= 32 ? 32 : 0) : (stream.size % 16 == 8 ? (stream.size >= 24 ? 24 : 8) : 8)
            let count = (stream.size - header) / 16
            guard count > 0 else { break }
            let entry = header + Int.random(in: 0..<count, using: &rng) * 16
            let type = propertyTypes.randomElement(using: &rng)!
            data[stream.offset(entry)] = UInt8(type & 0xFF)
            data[stream.offset(entry + 1)] = UInt8(type >> 8)
        case 4...5: // An interesting value in a property entry (tag, flags or value).
            guard let stream = properties.randomElement(using: &rng), stream.size >= 4 else { break }
            put32(interesting.randomElement(using: &rng)!, at: stream.offset(Int.random(in: 0..<(stream.size / 4), using: &rng) * 4))
        case 6...7: // An interesting value in any stream (length streams, values).
            let stream = seed.streams.randomElement(using: &rng)!
            guard stream.size >= 4 else { break }
            put32(interesting.randomElement(using: &rng)!, at: stream.offset(Int.random(in: 0..<(stream.size / 4), using: &rng) * 4))
        case 8: // The named property mapping.
            guard let stream = named.randomElement(using: &rng), stream.size >= 4 else { break }
            put32(interesting.randomElement(using: &rng)!, at: stream.offset(Int.random(in: 0..<(stream.size / 4), using: &rng) * 4))
        case 9: // A random byte in a stream.
            let stream = seed.streams.randomElement(using: &rng)!
            data[stream.offset(Int.random(in: 0..<stream.size, using: &rng))] = UInt8.random(in: 0...255, using: &rng)
        default: // Shrink a stream, staying on the same side of the mini stream cutoff.
            let stream = seed.streams.randomElement(using: &rng)!
            let low = stream.size >= 4096 ? 4096 : 0
            guard stream.size > low else { break }
            put32(UInt32(Int.random(in: low..<stream.size, using: &rng)), at: stream.sizeOffset)
        }
    }
    return data
}

/// Every property of an object, through each way the public API reads one.
/// `attachment(contentId:)` and `security`, and the MIME content of a clear-signed message.
private func exerciseMessage(_ message: any Message) {
    for attachment in message.attachments {
        if let id = attachment.attachContentId {
            _ = message.attachment(contentId: "cid:" + id)
        }
    }
    _ = message.attachment(contentId: "cid:%")
    for attachment in message.attachments {
        if let location = attachment.attachContentLocation {
            _ = message.attachment(url: location)
        }
    }
    _ = message.attachment(url: "../1.jpg", baseURL: "http://a/b/")
    switch message.security {
    case let .clearSigned(mime)?:
        _ = (mime.textBody, mime.htmlBody, mime.attachments.map { $0.decodedBody.count }, mime.signed?.signedData.count, mime.allIssues)
    case let .opaqueSigned(opaque)?:
        _ = (opaque.content?.htmlBody, opaque.content?.part(url: "images/pixel.png"), opaque.signedData.certificates.count)
    default:
        break
    }
}

private func exerciseProperties(_ object: any MessageObject) {
    for property in object.properties {
        _ = property.description
        _ = (property.tag, property.flags, property.entryValue, property.namedProperty, property.streamName, property.type)
        _ = try? property.rawData()
        if let stream = try? property.openStream() {
            _ = stream.readData()
            _ = try? stream.readData(offset: stream.count / 2, count: stream.count - stream.count / 2)
        }
        if let value = try? property.value() {
            _ = (value.anyValue, value.date)
        }
    }
}

private func exercise(_ message: any MessageObject, attachments: [Attachment], recipients: [Recipient], depth: Int) {
    exerciseProperties(message)
    _ = (message.subject, message.body, message.bodyHtml, message.html, message.messageClass, message.senderName,
         message.senderEmailAddress, message.messageDeliveryTime, message.internetCodepage, message.messageFlags,
         message.importance, message.transportMessageHeaders, message.conversationTopic, message.displayTo,
         message.messageSize)
    if let rtf = message.rtfCompressed {
        _ = try? CompressedRtf.decompress(data: rtf)
    }
    for recipient in recipients {
        exerciseProperties(recipient)
        _ = (recipient.description, recipient.displayName, recipient.emailAddress, recipient.recipientType, recipient.smtpAddress)
    }
    for attachment in attachments {
        exerciseProperties(attachment)
        _ = (try? attachment.openDataStream())?.readData()
        _ = (attachment.description, attachment.name, attachment.attachDataBinary, attachment.attachMethod,
             attachment.attachMimeTag, attachment.attachExtension, attachment.attachContentId, attachment.customAttachmentStorage?.name)
        if depth < 6, let embedded = try? attachment.readEmbeddedMessage() {
            _ = embedded.description
            _ = embedded.header
            _ = (embedded.htmlBody, embedded.rtfBody, embedded.rtfEncapsulation)
            exerciseMessage(embedded)
            exercise(embedded, attachments: embedded.attachments, recipients: embedded.recipients, depth: depth + 1)
        }
    }
}

final class FuzzTests: XCTestCase {
    /// Small files that between them have named and multi-valued properties, recipients, attachments, an attached message,
    /// an inline image, a PGP signature, a contact group and a recurring appointment.
    private static let seedNames = [
        "msgInMsg", "with-attachments-2", "gpg_signed", "Contact Group", "Recurring Appointment",
        "qwerty_2-with_custom_properties", "HTML mail with replyto and attachment and embedded image",
    ]

    private static var iterations: Int {
        return ProcessInfo.processInfo.environment["FUZZ_ITERATIONS"].flatMap(Int.init) ?? 150
    }

    private static func seeds() throws -> [Seed] {
        return try seedNames.map { name in
            let data = try getData(name: name)
            return Seed(data: data, streams: layout(of: data))
        }
    }

    /// Opens a damaged file and uses everything on it.
    private static func run(_ data: Data) {
        guard let message = try? MsgFile(data: data) else {
            return
        }

        _ = message.description
        _ = message.header
        _ = (message.htmlBody, message.rtfBody, message.rtfEncapsulation)
        exerciseMessage(message)
        if let mapping = message.namedPropertyMapping {
            _ = (mapping.entries.count, mapping.unreadableEntries)
        }
        exercise(message, attachments: message.attachments, recipients: message.recipients, depth: 0)
        for problem in message.check().problems {
            _ = problem.description
        }
    }

    func testDamagedFiles() throws {
        let seeds = try Self.seeds()
        for i in 0..<Self.iterations {
            Self.run(mutate(seeds, i))
        }
    }

    /// The seeds themselves read, and each has streams to damage.
    func testSeedsAreValid() throws {
        for (name, seed) in zip(Self.seedNames, try Self.seeds()) {
            XCTAssertNoThrow(try MsgFile(data: seed.data), name)
            XCTAssertFalse(seed.streams.isEmpty, name)
        }
    }
}
