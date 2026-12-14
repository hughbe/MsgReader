//
//  Message.swift
//
//
//  Created by Hugh Bellamy on 13/12/2026.
//

import Foundation
import MAPI

/// A message: the .msg file's own message (`MsgFile`) or a message attached to it (`EmbeddedMessage`).
///
/// SwiftMAPI's `MessageWithAttachments` gives it `attachment(contentId:)`, `attachment(url:baseURL:)` and `security`,
/// which PstReader's messages have too, so both find the same attachment in the same message.
public protocol Message: MessageObject, MessageWithAttachments where Attachment == MsgReader.Attachment {
    /// The recipients whose storages can be read, in the order of their PidTagRowid properties.
    var recipients: [Recipient] { get }

    /// The attachments whose storages can be read, in the order of their PidTagAttachNumber properties.
    var attachments: [Attachment] { get }
}

extension MsgFile: Message {}
extension EmbeddedMessage: Message {}

public extension Message {
    /// The attachments `attachment(contentId:)`, `attachment(url:baseURL:)` and `security` look through: `attachments`.
    var readableAttachments: [Attachment] {
        return attachments
    }
}
