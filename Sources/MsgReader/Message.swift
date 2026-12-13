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

    /// [RFC 2557] The attachment that a URL in the HTML body refers to, such as an image's "src": for a "cid:" URL, the one
    /// `attachment(contentId:)` finds; otherwise the one whose PidTagAttachContentLocation is the same URL.
    ///
    /// Both URLs are resolved before comparing ([RFC 3986] 5.2): `url` against `baseURL`, which should be the HTML's <base> if it
    /// has one, and each attachment's location against its PidTagAttachContentBase. Both default to the message's
    /// PidTagBodyContentLocation, or else "thismessage:/" ([RFC 2557] 5), so "1.jpg" matches an attachment whose location is
    /// "1.jpg". An exact match is preferred, then one ignoring case.
    func attachment(url: String, baseURL: String? = nil) -> Attachment? {
        let trimmed = url.trimmingCharacters(in: .whitespaces)
        if trimmed.lowercased().hasPrefix("cid:") {
            return attachment(contentId: trimmed)
        }

        let messageBase = bodyContentLocation
        let wanted = MimeURL.resolve(trimmed, base: baseURL ?? messageBase)
        let candidates = attachments.compactMap { attachment in
            attachment.attachContentLocation.map {
                (attachment, MimeURL.resolve($0, base: attachment.attachContentBase ?? messageBase))
            }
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

                switch CmsContentInfo(data: data)?.kind {
                case .signedData?:
                    return MimeOpaqueSigned(cms: data).map { .opaqueSigned($0) } ?? .unknown(data)
                case .envelopedData?, .authEnvelopedData?:
                    return .encrypted(data)
                default:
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

    /// [RFC 8551] 3.5.2 Opaque-signed S/MIME: the signed MIME entity is inside CMS SignedData ([RFC 5652] 5). `content` is the
    /// MIME entity, and `signedData` gives the certificates and signers. The signature is not verified.
    case opaqueSigned(MimeOpaqueSigned)

    /// [RFC 8551] Encrypted S/MIME: CMS EnvelopedData ([RFC 5652] 6) or AuthEnvelopedData ([RFC 5083]), which only the
    /// recipient's private key can decrypt.
    case encrypted(Data)

    /// An S/MIME attachment whose CMS content type is not one of the above, that cannot be read, or that is not CMS data at all.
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
