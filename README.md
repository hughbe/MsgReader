# MsgReader

A Swift reader and writer for Outlook item files (.msg), as defined in [MS-OXMSG](https://learn.microsoft.com/en-us/openspecs/exchange_server_protocols/ms-oxmsg/): emails, appointments, contacts, tasks and their recipients, attachments and embedded messages.

It is built for two kinds of user:

- **Readers** who want a message's subject, body, recipients and attachments. Every MAPI property has a typed accessor (from [SwiftMAPI](https://github.com/hughbe/SwiftMAPI)).
- **Forensic and format work**, which needs what is actually in the file: every property entry with its raw tag, flags and bytes, the named property mapping entry by entry, and a check of the file against the specification.

A damaged file is read as far as it can be. A recipient or attachment that cannot be read is left out rather than failing the whole message; a damaged value makes only that value unreadable. `FileCheck` reports what was wrong.

## Installation

Add the following line to your project's SwiftPM dependencies:
```swift
.package(url: "https://github.com/hughbe/MsgReader", from: "1.0.3"),
```

## Reading a message

```swift
import MsgReader

let msg = try MsgFile(contentsOf: URL(fileURLWithPath: "<path-to-file>.msg"))
print(msg.subject ?? "")
print(msg.senderName ?? "", msg.messageDeliveryTime ?? Date())
print(msg.body ?? "")

for recipient in msg.recipients {
    print(recipient.recipientType == .ccRecipient ? "Cc:" : "To:", recipient.displayName ?? "", recipient.smtpAddress ?? "")
}

for attachment in msg.attachments {
    if let embedded = attachment.embeddedMessage {
        print("Attached message:", embedded.subject ?? "")
    } else if let data = attachment.attachDataBinary {
        print(attachment.name ?? "attachment", data.count, "bytes")
    }
}
```

`MsgFile(contentsOf:)` memory-maps the file. If something else may change or truncate the file while you read it, pass `memoryMapped: false`, which reads the whole file into memory first. `MsgFile(data:)` reads from bytes you already have, and `MsgFile(compoundFile:)` or `MsgFile(storage:)` from a [CompoundFileReader](https://github.com/hughbe/CompoundFileReader) file or storage, such as a message stored inside another compound file.

### Bodies

A message can store its body as plain text (`body`), HTML (`bodyHtml`, as bytes) and compressed RTF (`rtfCompressed`). Outlook usually stores an HTML message only as RTF that encapsulates the HTML ([MS-OXRTFEX]), so `bodyHtml` is often nil. `htmlBody` reads the HTML either way. It, `rtfBody` and `rtfEncapsulation` come from [SwiftMAPI](https://github.com/hughbe/SwiftMAPI) and work on embedded messages too:

```swift
if let html = msg.htmlBody {
    // PidTagBodyHtml decoded with the message's code page, or else the HTML extracted from the RTF body.
    print(html)
} else if let rtf = msg.rtfBody {
    // The decompressed RTF, for an RTF message. `rtfEncapsulation` says if it encapsulates HTML or plain text.
    print(rtf.count, "bytes of RTF", msg.rtfEncapsulation.map { "\($0)" } ?? "")
}
```

### Inline images

An HTML body shows an embedded image with `<img src="cid:...">`. `attachment(contentId:)` finds the attachment it refers to, by its PidTagAttachContentId ([RFC 2392]):

```swift
if let image = msg.attachment(contentId: "cid:image001.png@01D2951D.C5191030") {
    print(image.attachMimeTag ?? "", image.attachDataBinary?.count ?? 0)
}
```

HTML can also refer to an image by a URL that is the attachment's PidTagAttachContentLocation, such as `<img src="1.jpg">`. `attachment(url:)` finds either kind, resolving relative URLs as [RFC 2557] does, so it can be given any `src` from the HTML:

```swift
let image = msg.attachment(url: "1.jpg")            // By Content-Location
let other = msg.attachment(url: "cid:image001.png@01D2951D.C5191030")   // By Content-ID
```

Messages written by Word also refer to files such as `cid:filelist.xml@...` that Outlook does not keep, so not every reference has an attachment.

These lookups, and `security` below, come from [SwiftMAPI](https://github.com/hughbe/SwiftMAPI)'s `MessageWithAttachments`, so [PstReader](https://github.com/hughbe/PstReader) finds the same attachment in the same message read from a .pst file.

### Signed and encrypted messages

Outlook keeps an S/MIME or PGP/MIME message as the original MIME content in an attachment ([MS-OXOSMIME]). `security` reads it, using [MimeReader](https://github.com/hughbe/MimeReader) to read the MIME content and the CMS data of signed messages:

```swift
switch msg.security {
case .clearSigned(let mime)?:
    // The attachments and inline images are only here, not in msg.attachments.
    print(mime.textBody ?? "", mime.htmlBody ?? "")
    for attachment in mime.attachments {
        print(attachment.filename ?? "-", attachment.decodedBody.count)
    }
    print(mime.signed?.protocol ?? "")    // application/pkcs7-signature or application/pgp-signature
case .opaqueSigned(let opaque)?:
    // The signed MIME message is inside CMS SignedData.
    print(opaque.content?.htmlBody ?? "", opaque.signedData.certificates.count)
case .encrypted(let cms)?:
    print("Encrypted: \(cms.count) bytes of CMS data that only the recipient can decrypt")
case .unknown(let cms)?:
    print("\(cms.count) bytes of S/MIME data that cannot be read")
case nil:
    break
}
```

Signatures are not verified.

### Large attachments

`attachDataBinary` loads an attachment's data whole. To hash, copy or carve a large attachment, open its stream and read it in pieces:

```swift
for attachment in msg.attachments {
    guard let stream = try attachment.openDataStream() else { continue }
    var offset = 0
    while offset < stream.count {
        let chunk = try stream.readData(offset: offset, count: min(1 << 20, stream.count - offset))
        offset += chunk.count
    }
}
```

`property.openStream()` does the same for any property stored in a stream.

### Named properties

Named properties are read by name, wherever the file put them:

```swift
import MAPI

let reminderSet: Bool? = msg.getProperty(name: .lidReminderSet)
```

## Working with the raw properties

A message, embedded message, recipient and attachment are each a `MessageObject`. Its `properties` are its property entries, in the order of its property stream:

```swift
for property in msg.properties {
    // tag, ID and type as stored, the entry's flags, and the named property it maps to, if any.
    print(String(format: "%08X", property.tag), property.flags, property.namedProperty?.description ?? "")

    // The value, decoded by its type.
    switch try property.value() {
    case let .string(text)?: print("text:", text)
    case let .time(date)?: print("time:", date)
    case let .binary(data)?: print("binary:", data.count, "bytes")
    case let .object(storage)?: print("object:", storage.name)
    default: break
    }

    // The value's bytes as stored: from the entry for a fixed-length type (4 for PtypInteger32), else its stream.
    // `entryValue` is the entry's whole 8-byte value field, padding included.
    let bytes = try property.rawData()
    print(property.streamName ?? "inline", bytes.count)
}
```

- `property(id:)` and `property(name:)` find one property. `getProperty(id:)` and `getProperty(name:)` return its value as the Swift type MAPI's accessors use: signed integers, as MS-OXCDATA defines them. Text is also given as bytes when bytes are asked for, because PidTagBodyHtml is stored as either.
- `value()` throws when the value cannot be read (`MsgReadError`), and decodes each type exactly: integers are signed, currency is its stored 64-bit integer in ten-thousandths, `PtypFloatingTime` its stored OLE automation date, a string is cut at its terminating NUL.
- 8-bit strings (`PtypString8`) are decoded with the object's code page: PidTagMessageCodepage, then PidTagInternetCodepage, then the code page of the message it belongs to, else Windows-1252. `string8CodePage` says which code page an object uses. `value()` gives them as SwiftMAPI's `String8`: the text, the bytes as stored and the code page, so `string(codePage:)` can decode them again when a file names the wrong code page. They're decoded with [CodePages](https://github.com/hughbe/CodePages), so they decode the same way on every platform; text that isn't valid in its code page is read as UTF-8 if it is valid UTF-8, and otherwise as Windows-1252.
- `header` gives the counts and next IDs at the start of a message's property stream, as stored.
- `namedPropertyMapping` gives the mapping's entries as stored, including their GUID indexes and string offsets, and the positions of any entries that cannot be read. `ids(of:)` lists every ID the mapping gives one name.
- `attachment.readEmbeddedMessage()` throws where `embeddedMessage` returns nil, so you can see why an embedded message cannot be read.

## Writing a message

`MsgFileWriter` writes .msg files. Set a message's properties, recipients and attachments, then call `data()` or `write(to:)`:

```swift
var message = MsgFileWriter()
message[.tagMessageClass] = .string("IPM.Note")
message[.tagSubject] = .string("Lunch on Friday")
message[NamedProperty(set: .publicStrings, name: "Keywords")] = .multipleString(["Team"])

var recipient = MsgFileWriter.Properties()
recipient[.tagDisplayName] = .string("Sam Lee")
recipient[.tagRecipientType] = .integer32(1)
message.recipients.append(recipient)

var attachment = MsgFileWriter.Properties()
attachment[.tagAttachMethod] = .integer32(1)
attachment[.tagAttachLongFilename] = .string("menu.pdf")
attachment[.tagAttachDataBinary] = .binary(pdf)
message.attachments.append(attachment)

try message.write(to: url)
```

An attachment that is a message holds another `MsgFileWriter`, as `.embeddedMessage(_:)`. `MsgFileWriter(copying:)` copies a message read with `MsgFile`, with its recipients, attachments and embedded messages, so it can be changed and written again:

```swift
var copy = try MsgFileWriter(copying: MsgFile(contentsOf: url))
copy[.tagSubject] = .string("Re: Lunch on Friday")
try copy.write(to: newURL)
```

The writer handles these parts of the file itself:

- **Strings:** each message's strings are written as one kind, as MS-OXMSG 2.1.3 requires. A message with any PtypString value, or whose PidTagStoreSupportMask has STORE_UNICODE_OK, is written as Unicode: its PtypString8 values are decoded with their code page and written as PtypString, and STORE_UNICODE_OK is set. Other messages keep their PtypString8 values as they are.
- **Named properties:** named properties are set by name. The writer numbers them from 0x8000 in the order of their names and writes the named property mapping.
- **Storages and streams:** the property streams, value streams, and recipient and attachment storages are named and sized as MS-OXMSG says. An empty string is written as a single NUL character, because Outlook 2003 to 2010 won't open a file with an empty string stream.
- **Same bytes:** properties are written in the order of their IDs, and the same message always gives the same bytes.

Each property keeps the flags it's set with: `setValue(_:for:flags:)` sets them, and a property set without them is readable and writable. `.raw(type:data:)` writes a value from its bytes, for types `Value` has no case for.

`WriterTests` copies each of the 160 sample files in `Resources`, checks the copy with `FileCheck`, and compares every property of the copy with the original's. The copies were also opened with Outlook 97's own MAPI (IMsg), with `Tools/imsg.py`: it opened the 158 copies of the files it can open, and read the same values from each copy as from its original.

## Checking a file

`FileCheck` reads the whole file and lists everything MS-OXMSG says is wrong with it, rather than stopping at the first problem. It's for checking the files a .msg writer makes, and it works as [PstReader](https://github.com/hughbe/PstReader)'s `FileCheck` does for PST files: the same API, and problems of the same shape.

```swift
let check = try FileCheck(contentsOf: url)  // or msg.check()
for problem in check.problems {
    print(problem)  // storage __recip_version1.0_#00000000, property 0x3001: wrongValueSize(expected: 13, actual: 7) ([MS-OXMSG] 2.4.2.2, 2.1.4.2.1)
}
```

Each problem gives what's wrong, where it is (the compound file, the message, or a storage under it, by its path), the property it's in, if any, and the section of MS-OXMSG that gives the rule. Only a file that isn't a compound file at all throws.

**What it checks:**

- **The compound file** ([MS-CFB]): everything `CompoundFile.validate()` reports, such as broken sector chains and unreachable directory entries.
- **Storages** ([MS-OXMSG] 2.2, 2.3):
  - each message has its property stream and a storage for each recipient and attachment, numbered from `#00000000` in order, at most 2048 of each;
  - the top level has the named property mapping storage, and an embedded message doesn't;
  - an embedded message attachment has its message's storage;
  - there's no stream or storage MS-OXMSG doesn't define, and no value stream that no property refers to.
- **Property streams** ([MS-OXMSG] 2.4):
  - the header's Recipient Count and Attachment Count match the storages, and the top level's Next Recipient ID and Next Attachment ID are 0 when it has none;
  - Reserved fields are 0, and the stream holds whole 16-byte entries;
  - no property ID appears twice, every type is one MS-OXCDATA defines, and every named property ID is in the mapping;
  - the bytes after a fixed-length value are 0.
- **Values** ([MS-OXMSG] 2.1, 2.4.2.2):
  - every value's stream is there and can be read, and its entry's Size matches it;
  - no string's stream is empty, which Outlook 2003 to 2010 won't open;
  - every string's type matches the message's PidTagStoreSupportMask: all PtypString in a Unicode message, all PtypString8 otherwise;
  - an embedded message's or storage attachment's entry has Size 0xFFFFFFFF and Reserved 0x01 or 0x04;
  - a fixed-length multiple-valued property's stream holds whole values;
  - a variable-length one has a value stream for each length, each the size its length gives, strings ending with a NUL, and binary lengths' Reserved fields 0.
- **The named property mapping** ([MS-OXMSG] 2.2.3):
  - its three streams are there and hold whole records, and each entry's Property Index is its position;
  - each entry's GUID index and string offset are inside their streams, its string is 4-byte aligned and of even length, and no name is stored twice;
  - each entry has exactly one record in the name-to-ID streams, in the stream its name hashes to.

**Where Outlook departs from MS-OXMSG**, the check follows Outlook, so the files Outlook 97 writes check clean:

- MS-OXMSG 2.4.2.2 says a PtypString8 value's stream holds the string without its NUL, and its Size is 1 more than the stream's. Outlook 97 stores the NUL in the stream and gives the stream's size. The check accepts both.

Many other writers' files break MS-OXMSG's rules. Of the 160 sample files here, 117 store empty strings as empty streams, and 82 leave bytes after fixed-length values that aren't 0. The 27 files Outlook 97 wrote check clean.

## Testing

`swift test` reads every file in `Tests/MsgReaderTests/Resources`. Those in `outlook97` were saved by Outlook 97's own MAPI, as Save As does, from the sample PSTs that [PstReader](https://github.com/hughbe/PstReader)'s `Tools/Outlook97` makes. Each comes with what Outlook 97's IMsg reported about it: `Outlook97ImsgTests` checks that MsgReader lists the same properties, with the same values, for each message, recipient, attachment and embedded message. PstReader checks its PSTs against Outlook 97's MSPST32 the same way, so a message reads the same from a .msg file as from a .pst. A PtypObject property, which MAPI opens rather than reads, has no value in either: an embedded message is read with `embeddedMessage`.

To make them again, from a PstReader checkout next to this one:

```bash
cd ../PstReader/Tools/Outlook97
MSGREADER=../../../MsgReader ../../../WindowsHarness/.venv/bin/python -I generate.py
```

Every other .msg file in `Resources`, made by later versions of Outlook and by other programs, has what Outlook 97's IMsg reports about it beside it too (`<name>.imsg.json`), and `Outlook97ImsgTests` checks those the same way. Outlook 97's IMsg can't open two of them, `ctabin/jotlmsg/with-attachments-2.msg` and `many-attachments.msg`, so they have none: their attachments have neither PidTagRecordKey nor PidTagRenderingPosition, and `OpenIMsgOnIStg` gives `MAPI_W_ERRORS_RETURNED` and no message when an attachment is missing either. MsgReader reads them. `Tools/imsg.py` makes them again, with PstReader and WindowsHarness checked out next to this repository:

```bash
../WindowsHarness/.venv/bin/python -I Tools/imsg.py
```

## Migrating from 1.x

- `MsgFile(storage: &storage)` is now `MsgFile(storage: storage)`; there are also `MsgFile(compoundFile:)` and `MsgFile(contentsOf:memoryMapped:)`.
- Strings no longer end with their terminating NUL: `"Brian Zhou\0"` is now `"Brian Zhou"`. Code that trimmed the NUL can stop.
- 8-bit strings are decoded with the message's code page instead of ASCII, so non-ASCII text that came back as nil now has a value.
- `value()` gives a PtypString8 as `.string8(String8)` and a PtypMultipleString8 as `.multipleString8([String8])`, keeping the bytes and code page; PtypString is still `.string(String)`. The typed accessors still return `String`.
- `attachDataBinary` is nil for an embedded message attachment: its data is the embedded message, from `embeddedMessage`. It used to be empty data.
- MsgReader uses [SwiftMAPI](https://github.com/hughbe/SwiftMAPI) 2.3.0, which fixes many values and accessor types against the specifications. Its integer properties are signed (`messageSize` is `Int32?`, `recipientType` is backed by `Int32`): see SwiftMAPI's README for the full list.
- SwiftMAPI 2.3.0 types values it used to store as `Any`: a restriction's `packet` is a `Restriction.Packet`, a rule action's `actionData` is an `ActionBlock.ActionData?` and a recurrence's `patternTypeSpecific` is a `RecurrencePattern.PatternTypeSpecific?`. Match their cases (`if case .and(let and) = restriction.packet`), or cast their `payload` as before.
- `MsgFile`, `EmbeddedMessage`, `Attachment`, `Recipient` and the other public types are `Sendable`, so a parsed message can be passed between tasks. This needs SwiftMAPI 2.3.0 and WindowsDataTypes 1.2.0.
- `bodyHtml` and `html` return the HTML body when the file stores it as a string (PtypString8 or PtypString) rather than binary. They returned nil.
- Multi-valued `PtypFloating64` values are read as 8-byte doubles; they were read as 4-byte floats.
- New: `htmlBody` (the HTML body, from PidTagBodyHtml or extracted from the RTF body), `rtfBody` and `rtfEncapsulation`, from SwiftMAPI 2.4; and `openDataStream()` / `openStream()` to read large values in pieces.
- New: `attachment(contentId:)` and `attachment(url:)` find an HTML body's inline images, and `security` reads signed and encrypted messages. `MsgFile` and `EmbeddedMessage` have them through the new `Message` protocol, from SwiftMAPI 2.5's `MessageWithAttachments`, which PstReader's messages have too. `MessageSecurity` is SwiftMAPI's type.
- Recipients and attachments are in the order of their row ID and attachment number. In 1.x their order was not fixed.
- A named property that the mapping lists more than once is found by any of its IDs.
- `MsgReadError` has new cases, and is `Equatable`.
