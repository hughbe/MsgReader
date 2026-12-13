//
//  MessageTests.swift
//
//
//  Created by Hugh Bellamy on 13/12/2026.
//

import Foundation
import MAPI
import MimeReader
@testable import MsgReader
import XCTest

/// `attachment(contentId:)` and `security`, on real messages.
final class MessageTests: XCTestCase {
    // MARK: - [RFC 2392] Inline images

    func testInlineImages() throws {
        let msg = try MsgFile(data: try getData(name: "custom"))
        let html = try XCTUnwrap(msg.htmlBody)
        XCTAssertTrue(html.contains("src=\"cid:image013.png@01D66282.5CC911C0\""))

        let image = try XCTUnwrap(msg.attachment(contentId: "cid:image013.png@01D66282.5CC911C0"))
        XCTAssertEqual("image013.png", image.attachLongFilename)
        XCTAssertEqual("image/png", image.attachMimeTag)
        XCTAssertEqual(22396, image.attachDataBinary?.count)

        // The bare Content-ID, with or without brackets, and ignoring ASCII case.
        XCTAssertEqual("image013.png", msg.attachment(contentId: "image013.png@01D66282.5CC911C0")?.attachLongFilename)
        XCTAssertEqual("image013.png", msg.attachment(contentId: "<image013.png@01D66282.5CC911C0>")?.attachLongFilename)
        XCTAssertEqual("image013.png", msg.attachment(contentId: "CID:IMAGE013.PNG@01d66282.5cc911c0")?.attachLongFilename)
        XCTAssertEqual("image003.gif", msg.attachment(contentId: "cid:image003.gif@01D66282.4EB1E440")?.attachLongFilename)

        // Word's own files, which it refers to but Outlook does not keep.
        XCTAssertNil(msg.attachment(contentId: "cid:filelist.xml@01D66282.4EB1E440"))
        XCTAssertNil(msg.attachment(contentId: ""))
        XCTAssertNil(msg.attachment(contentId: "cid:"))
    }

    func testInlineImageInHtmlFromRtf() throws {
        // The HTML is only in the RTF body; its image is the attachment with that Content-ID.
        let msg = try MsgFile(data: try getData(name: "embedded image"))
        XCTAssertNil(msg.bodyHtml)
        XCTAssertTrue(try XCTUnwrap(msg.htmlBody).contains("cid:image001.png@01CDC1CA.B3005370"))
        XCTAssertEqual(9778, msg.attachment(contentId: "cid:image001.png@01CDC1CA.B3005370")?.attachDataBinary?.count)
    }

    func testPercentEscapesInCidUrl() throws {
        XCTAssertEqual("a b@c", ContentId.normalize("cid:a%20b@c", isURL: nil))
        XCTAssertEqual("a%20b@c", ContentId.normalize("<a%20b@c>", isURL: false))
        XCTAssertEqual("a%zz@c", ContentId.normalize("cid:a%zz@c", isURL: nil))
        XCTAssertEqual("x@y", ContentId.normalize("  <x@y> ", isURL: nil))
    }

    func testEmbeddedMessageInlineImage() throws {
        let msg = try MsgFile(data: try getData(name: "complete"))
        let embedded = try XCTUnwrap(msg.attachments.compactMap { $0.embeddedMessage }.first)
        XCTAssertNil(embedded.attachment(contentId: "cid:cec29daa-4b5f-4f70-b975-9f2a4b2e9e04"))
        XCTAssertEqual("hugues-de-buyer-mimeure-313867-unsplash.jpg",
                       msg.attachment(contentId: "cid:cec29daa-4b5f-4f70-b975-9f2a4b2e9e04")?.attachLongFilename)
    }

    // MARK: - [MS-OXOSMIME] Signed and encrypted messages

    func testSMimeClearSigned() throws {
        let msg = try MsgFile(data: try getData(name: "S_MIME test message signed"))
        XCTAssertEqual("IPM.Note.SMIME.MultipartSigned", msg.messageClass)
        // Outlook keeps a copy of the HTML body, but the image it shows is only in the signed content.
        XCTAssertTrue(try XCTUnwrap(msg.htmlBody).contains("<img src=\"cid:part1.6C435E18.EC121991@bennybottema.com\""))
        XCTAssertNil(msg.attachment(contentId: "cid:part1.6C435E18.EC121991@bennybottema.com"))
        guard case let .clearSigned(mime) = msg.security else {
            XCTFail("Expected a clear-signed message, got \(String(describing: msg.security))")
            return
        }

        XCTAssertEqual([], mime.allIssues)
        let signed = try XCTUnwrap(mime.signed)
        XCTAssertEqual("application/pkcs7-signature", signed.protocol)
        XCTAssertEqual("sha-512", signed.micalg)
        XCTAssertEqual(2666, signed.signature.decodedBody.count)
        XCTAssertTrue(try XCTUnwrap(mime.textBody).hasPrefix("This is an encrypted message, with one embedded image and one dummy \r\n"))
        XCTAssertTrue(try XCTUnwrap(mime.htmlBody).contains("<img src=\"cid:part1.6C435E18.EC121991@bennybottema.com\""))
        XCTAssertEqual(["module_architecture.png", "03-07-2005 errata SharnErrata.pdf"], mime.attachments.map { $0.filename })
        XCTAssertEqual(27808, mime.part(contentId: "cid:part1.6C435E18.EC121991@bennybottema.com")?.decodedBody.count)
    }

    func testPgpClearSigned() throws {
        let msg = try MsgFile(data: try getData(name: "gpg_signed"))
        guard case let .clearSigned(mime) = msg.security else {
            XCTFail("Expected a clear-signed message, got \(String(describing: msg.security))")
            return
        }

        XCTAssertEqual("application/pgp-signature", mime.signed?.protocol)
        XCTAssertEqual("pgp-sha1", mime.signed?.micalg)
        XCTAssertEqual("This is yet another test.\r\n-- \r\nMatijs van Zuijlen\t\t\t\t\thttp://www.matijs.net/\r\n", mime.textBody)
        XCTAssertTrue(mime.signed?.signature.text?.hasPrefix("-----BEGIN PGP SIGNATURE-----") ?? false)
    }

    func testSMimeEncrypted() throws {
        for (name, size) in [("S_MIME test message encrypted", 52165), ("S_MIME test message signed & encrypted", 56301)] {
            let msg = try MsgFile(data: try getData(name: name))
            XCTAssertEqual("IPM.Note.SMIME", msg.messageClass)
            guard case let .encrypted(data) = msg.security else {
                XCTFail("Expected \(name) to be encrypted, got \(String(describing: msg.security))")
                continue
            }

            XCTAssertEqual(size, data.count)
            XCTAssertEqual(Data([0x30, 0x80, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x03]), data.prefix(13))
        }
    }

    func testUnsecuredMessages() throws {
        for name in ["custom", "complete", "fox", "simple"] {
            XCTAssertNil(try MsgFile(data: try getData(name: name)).security, name)
        }
    }

    func testCmsContentType() {
        let signedData: [UInt8] = [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x02]
        let authEnveloped: [UInt8] = [0x06, 0x0B, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x10, 0x01, 0x17]
        // Short, long and indefinite lengths.
        XCTAssertEqual(.signedData, CmsContentType(Data([0x30, 0x0D] + signedData)))
        XCTAssertEqual(.signedData, CmsContentType(Data([0x30, 0x82, 0x10, 0x00] + signedData)))
        XCTAssertEqual(.signedData, CmsContentType(Data([0x30, 0x80] + signedData)))
        XCTAssertEqual(.authEnvelopedData, CmsContentType(Data([0x30, 0x80] + authEnveloped)))
        XCTAssertEqual(.other, CmsContentType(Data([0x30, 0x80, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x01])))
        XCTAssertEqual(.other, CmsContentType(Data("MIME-Version: 1.0".utf8)))
        XCTAssertEqual(.other, CmsContentType(Data([0x30, 0x84, 0xFF])))
        XCTAssertEqual(.other, CmsContentType(Data([0x30, 0x80, 0x06, 0x7F, 0x2A])))
        XCTAssertEqual(.other, CmsContentType(Data()))
    }
}
