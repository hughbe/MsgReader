//
//  MessageBodyTests.swift
//
//
//  Created by Hugh Bellamy on 13/12/2026.
//

import CompressedRtf
import MAPI
import MsgReader
import XCTest

/// `htmlBody`, `rtfBody` and `rtfEncapsulation` come from SwiftMAPI and CompressedRtf, which test the rules. These check them on
/// real messages.
final class MessageBodyTests: XCTestCase {
    func testHtmlOnlyInRtf() throws {
        // Outlook stores this HTML message as RTF that encapsulates the HTML, with no PidTagBodyHtml.
        let msg = try MsgFile(data: try getData(name: "simple email with TO and CC_single"))
        XCTAssertNil(msg.bodyHtml)
        XCTAssertEqual(.html, msg.rtfEncapsulation)
        XCTAssertTrue(msg.rtfBody!.starts(with: Array("{\\rtf1".utf8)))
        XCTAssertEqual("<div dir=\"auto\">Just a test to get an email with one cc recipient.</div>\r\n", msg.htmlBody)
    }

    func testHtmlFromRtfMatchesStoredHtml() throws {
        // This message stores the HTML both ways: the HTML the RTF encapsulates is the same text as PidTagBodyHtml.
        let msg = try MsgFile(data: try getData(name: "Invitation"))
        let stored = try XCTUnwrap(msg.htmlBody)
        XCTAssertNotNil(msg.bodyHtml)
        XCTAssertEqual(stored, EncapsulatedRtf.html(from: try XCTUnwrap(msg.rtfBody)))
    }

    func testTextInRtf() throws {
        let msg = try MsgFile(data: try getData(name: "TxtSampleEmail"))
        XCTAssertEqual(.text, msg.rtfEncapsulation)
        XCTAssertNil(msg.htmlBody)
    }

    func testEmbeddedMessageBody() throws {
        let msg = try MsgFile(data: try getData(name: "complete"))
        let embedded = try XCTUnwrap(try msg.attachments[0].readEmbeddedMessage())
        XCTAssertEqual(82994, embedded.bodyHtml?.count)
        XCTAssertEqual(.html, embedded.rtfEncapsulation)
        let html = try XCTUnwrap(embedded.htmlBody)
        XCTAssertTrue(html.hasPrefix("<!DOCTYPE html PUBLIC \"-//W3C//DTD XHTML 1.0 Strict//EN\""))
        // Fewer characters than bytes: the stored HTML is decoded, not copied.
        XCTAssertEqual(82983, html.count)
    }

    func testNoRtfBody() throws {
        let msg = try MsgFile(data: try getData(name: "contact-plain"))
        XCTAssertNil(msg.rtfBody)
        XCTAssertNil(msg.rtfEncapsulation)
        XCTAssertNil(msg.htmlBody)
    }
}
