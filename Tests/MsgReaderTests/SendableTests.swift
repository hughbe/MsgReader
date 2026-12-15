import MAPI
@testable import MsgReader
import XCTest

/// Compiles only while `T` is `Sendable`.
private func requireSendable<T: Sendable>(_: T.Type) {}

final class SendableTests: XCTestCase {
    /// If a type below stops being `Sendable`, this file stops compiling.
    func testPublicTypesAreSendable() {
        requireSendable(MsgFile.self)
        requireSendable(EmbeddedMessage.self)
        requireSendable(Attachment.self)
        requireSendable(Recipient.self)
        requireSendable((any MessageObject).self)
        requireSendable(MessageProperty.self)
        requireSendable(MessageProperty.Flags.self)
        requireSendable(MessageProperty.Value.self)
        requireSendable(MessageHeader.self)
        requireSendable(NamedPropertyMapping.self)
        requireSendable(NamedPropertyMapping.Entry.self)
        requireSendable(FileCheck.self)
        requireSendable(FileCheck.Problem.self)
        requireSendable(MsgReadError.self)
        requireSendable(PropertyStream.self)
    }

    /// A parsed message can be handed to another task and read there.
    func testParsedMessageCrossesTasks() async throws {
        let msg = try MsgFile(data: try getData(name: "Simple Note"))
        let subject = await Task.detached { msg.subject }.value
        XCTAssertEqual(msg.subject, subject)
        XCTAssertNotNil(subject)
    }
}
