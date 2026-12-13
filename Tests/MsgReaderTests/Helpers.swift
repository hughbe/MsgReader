//
//  Helpers.swift
//  
//
//  Created by Hugh Bellamy on 16/10/2020.
//

import Foundation
import MAPI
import MAPITestSupport
@testable import MsgReader
import XCTest

public struct MissingTestResource: Error, CustomStringConvertible {
    public let name: String
    public var description: String { "Missing test resource \"\(name).msg\"" }
}

public func getData(name: String) throws -> Data {
    if let url = Bundle.module.url(forResource: name, withExtension: "msg") {
        return try Data(contentsOf: url)
    }

    // Bundle's lookup misses some non-ASCII names (e.g. "Newsletter für ...") even though the file
    // is there, so fall back to the flattened resources directory that `.process` produces.
    if let url = Bundle.module.resourceURL?.appendingPathComponent(name + ".msg"),
       FileManager.default.fileExists(atPath: url.path) {
        return try Data(contentsOf: url)
    }

    throw MissingTestResource(name: name)
}

public func testDump(message: MsgFile) {
    func dumpEmbeddedMessage(accessor: String, message: EmbeddedMessage) -> String {
        var s = ""
        
        s += propertiesTestString(accessor: accessor, properties: message.propertyStream.anyValues, namedProperties: message.propertyStream.namedProperties?.namesByPropertyIndex)

        s += "XCTAssertEqual(\(message.recipients.count), \(accessor).recipients.count)\n"
        for (offset, recipient) in message.recipients.enumerated() {
            s += propertiesTestString(accessor: "\(accessor).recipients[\(offset)]", properties: recipient.propertyStream.anyValues, namedProperties: message.propertyStream.namedProperties?.namesByPropertyIndex)
        }

        s += "XCTAssertEqual(\(message.attachments.count), \(accessor).attachments.count)\n"
        for (offset, attachment) in message.attachments.enumerated() {
            s += propertiesTestString(accessor: "\(accessor).attachments[\(offset)]", properties: attachment.propertyStream.anyValues, namedProperties: message.propertyStream.namedProperties?.namesByPropertyIndex)
        }

        return s
    }

    var s = ""
    
    s += propertiesTestString(accessor: "msg", properties: message.propertyStream.anyValues, namedProperties: message.propertyStream.namedProperties?.namesByPropertyIndex)

    s += "XCTAssertEqual(\(message.recipients.count), msg.recipients.count)\n"
    for (offset, recipient) in message.recipients.enumerated() {
        s += propertiesTestString(accessor: "msg.recipients[\(offset)]", properties: recipient.propertyStream.anyValues, namedProperties: message.propertyStream.namedProperties?.namesByPropertyIndex)
    }

    s += "XCTAssertEqual(\(message.attachments.count), msg.attachments.count)\n"
    for (offset, attachment) in message.attachments.enumerated() {
        s += propertiesTestString(accessor: "msg.attachments[\(offset)]", properties: attachment.propertyStream.anyValues, namedProperties: message.propertyStream.namedProperties?.namesByPropertyIndex)
        
        if let embeddedMessage = attachment.embeddedMessage {
            s += dumpEmbeddedMessage(accessor: "msg.attachments[\(offset)].embeddedMessage!", message: embeddedMessage)
        }
    }

    print(s.trimmingCharacters(in: CharacterSet.newlines))
}

/// A UTC date from ISO 8601 text, such as "2020-10-22T12:07:22.0919294Z" or "4501-01-01T00:00:00Z". Up to seven fractional
/// digits: a FILETIME counts 100-nanosecond ticks.
public func date(_ text: String, file: StaticString = #filePath, line: UInt = #line) -> Date {
    let scanner = Array(text.utf8)
    func number(_ start: Int, _ count: Int) -> Int {
        return scanner[start..<(start + count)].reduce(0) { $0 * 10 + Int($1 - UInt8(ascii: "0")) }
    }
    guard scanner.count >= 20, scanner.last == UInt8(ascii: "Z") else {
        XCTFail("Not an ISO 8601 UTC date: \(text)", file: file, line: line)
        return Date.distantPast
    }

    // Days since 1970-01-01 in the proleptic Gregorian calendar (Howard Hinnant's days_from_civil), so dates such as 1601
    // and 4501 need no Calendar.
    var year = number(0, 4)
    let month = number(5, 2), day = number(8, 2)
    year -= month <= 2 ? 1 : 0
    let era = (year >= 0 ? year : year - 399) / 400
    let yearOfEra = year - era * 400
    let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
    let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
    let days = era * 146097 + dayOfEra - 719468

    let seconds = days * 86400 + number(11, 2) * 3600 + number(14, 2) * 60 + number(17, 2)
    var fraction = 0.0
    if scanner[19] == UInt8(ascii: ".") {
        let digits = scanner.count - 21
        fraction = Double(number(20, digits)) / pow(10, Double(digits))
    }

    return Date(timeIntervalSince1970: Double(seconds) + fraction)
}

/// Asserts that a date read from a file is `expected`, to within a microsecond: a date decoded from FILETIME ticks and the
/// same date parsed from text can differ in the last bits of their `Double`s. Failures show both dates.
public func XCTAssertEqual(_ expected: @autoclosure () throws -> Date, _ actual: @autoclosure () throws -> Date,
                           _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do {
        let expected = try expected(), actual = try actual()
        if abs(expected.timeIntervalSince(actual)) > 0.000_001 {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            XCTFail("XCTAssertEqual failed: (\(formatter.string(from: expected))) is not equal to (\(formatter.string(from: actual))), " +
                    "\(expected.timeIntervalSince(actual)) s apart. \(message())", file: file, line: line)
        }
    } catch {
        XCTFail("XCTAssertEqual threw \(error). \(message())", file: file, line: line)
    }
}
