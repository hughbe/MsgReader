//
//  Message.swift
//
//
//  Created by Hugh Bellamy on 13/12/2026.
//

import Foundation
import MAPI
import MimeReader

/// A message: the .msg file's own message (`MsgFile`) or a message attached to it (`EmbeddedMessage`).
public protocol Message: MessageObject {
    /// The recipients whose storages can be read, in the order of their PidTagRowid properties.
    var recipients: [Recipient] { get }

    /// The attachments whose storages can be read, in the order of their PidTagAttachNumber properties.
    var attachments: [Attachment] { get }
}

extension MsgFile: Message {}
extension EmbeddedMessage: Message {}

public extension Message {
    /// [RFC 2392] The attachment that an HTML body refers to as "cid:...", such as an inline image: the one whose
    /// PidTagAttachContentId matches. `contentId` may be the "cid:" URL, whose %-escapes are decoded, or the bare Content-ID, with
    /// or without its angle brackets. An exact match is preferred, then one ignoring ASCII case.
    ///
    /// For a clear-signed message, the images and other attachments are in the signed content instead: see `security`.
    func attachment(contentId: String) -> Attachment? {
        let wanted = ContentId.normalize(contentId, isURL: nil)
        guard !wanted.isEmpty else {
            return nil
        }

        let candidates = attachments.compactMap { attachment in
            attachment.attachContentId.map { (attachment, ContentId.normalize($0, isURL: false)) }
        }
        return candidates.first { $0.1 == wanted }?.0
            ?? candidates.first { $0.1.lowercased() == wanted.lowercased() }?.0
    }

    /// [MS-OXOSMIME] How the message is signed or encrypted, or nil if it is neither.
    ///
    /// Outlook keeps an S/MIME or PGP/MIME message as a message of class "IPM.Note.SMIME" or one derived from it, with the
    /// original MIME content as its only attachment. The message's own properties may hold a copy of the body, but not the
    /// attachments or inline images. This reads that attachment.
    var security: MessageSecurity? {
        guard let messageClass = messageClass,
              messageClass.uppercased() == "IPM.NOTE.SMIME" || messageClass.uppercased().hasPrefix("IPM.NOTE.SMIME.") else {
            return nil
        }

        for attachment in attachments {
            let mimeTag = attachment.attachMimeTag.map { MimeContentType(headerValue: $0)?.mimeType ?? $0.lowercased() }
            if mimeTag == "multipart/signed" {
                guard let data = attachment.attachDataBinary else {
                    continue
                }

                return .clearSigned(MimeEntity(data: data))
            }

            let filename = (attachment.attachLongFilename ?? attachment.attachFilename)?.lowercased()
            if mimeTag == "application/pkcs7-mime" || mimeTag == "application/x-pkcs7-mime" || filename == "smime.p7m" {
                guard let data = attachment.attachDataBinary else {
                    continue
                }

                switch CmsContentType(data) {
                case .signedData:
                    return .opaqueSigned(data)
                case .envelopedData, .authEnvelopedData:
                    return .encrypted(data)
                case .other:
                    return .unknown(data)
                }
            }
        }

        return nil
    }
}

/// [MS-OXOSMIME] How a message is signed or encrypted.
public enum MessageSecurity: Sendable {
    /// [RFC 1847] Clear-signed with S/MIME ([RFC 8551]) or PGP/MIME ([RFC 3156]): a multipart/signed MIME message, whose `signed`
    /// gives the signed content and the signature. Its `textBody`, `htmlBody`, `attachments` and `part(contentId:)` read the
    /// signed content. The signature is not verified.
    case clearSigned(MimeEntity)

    /// [RFC 8551] Opaque-signed S/MIME: the content is inside the CMS SignedData ([RFC 5652] 5) in `Data`, which MsgReader does not
    /// read.
    case opaqueSigned(Data)

    /// [RFC 8551] Encrypted S/MIME: CMS EnvelopedData ([RFC 5652] 6) or AuthEnvelopedData ([RFC 5083]), which only the
    /// recipient's private key can decrypt.
    case encrypted(Data)

    /// An S/MIME attachment whose CMS content type is not one of the above, or that is not CMS data at all.
    case unknown(Data)
}

/// [RFC 2392] Content-IDs as an HTML body and PidTagAttachContentId write them.
internal enum ContentId {
    /// The bare Content-ID: without a "cid:" scheme (when `isURL` is nil, if there is one), with its %-escapes decoded if it was a
    /// URL, and without angle brackets or surrounding whitespace.
    static func normalize(_ value: String, isURL: Bool?) -> String {
        var value = value.trimmingCharacters(in: .whitespaces)
        if isURL != false, value.lowercased().hasPrefix("cid:") {
            value = String(value.dropFirst(4))
            value = value.removingPercentEncoding ?? value
        }
        if value.hasPrefix("<") && value.hasSuffix(">") && value.count >= 2 {
            value = String(value.dropFirst().dropLast())
        }

        return value.trimmingCharacters(in: .whitespaces)
    }
}

/// [RFC 5652] 3 The content type at the start of CMS data: a ContentInfo SEQUENCE whose first element is an OBJECT IDENTIFIER.
internal enum CmsContentType {
    case signedData
    case envelopedData
    case authEnvelopedData
    case other

    init(_ data: Data) {
        let bytes = [UInt8](data.prefix(32))
        // SEQUENCE, with a definite (short or long form) or indefinite length.
        guard bytes.count > 2, bytes[0] == 0x30 else {
            self = .other
            return
        }

        var index = 2
        if bytes[1] & 0x80 != 0 && bytes[1] != 0x80 {
            index += Int(bytes[1] & 0x7F)
        }
        guard index + 2 <= bytes.count, bytes[index] == 0x06 else {
            self = .other
            return
        }

        let length = Int(bytes[index + 1])
        guard index + 2 + length <= bytes.count else {
            self = .other
            return
        }

        switch Array(bytes[(index + 2)..<(index + 2 + length)]) {
        case [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x02]:
            // 1.2.840.113549.1.7.2
            self = .signedData
        case [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x03]:
            // 1.2.840.113549.1.7.3
            self = .envelopedData
        case [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x10, 0x01, 0x17]:
            // 1.2.840.113549.1.9.16.1.23
            self = .authEnvelopedData
        default:
            self = .other
        }
    }
}
