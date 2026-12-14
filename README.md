# MsgReader

A Swift reader for Outlook item files (.msg), as defined in [MS-OXMSG](https://learn.microsoft.com/en-us/openspecs/exchange_server_protocols/ms-oxmsg/): emails, appointments, contacts, tasks and their recipients, attachments and embedded messages.

It is built for two kinds of user:

- **Readers** who want a message's subject, body, recipients and attachments. Every MAPI property has a typed accessor (from [SwiftMAPI](https://github.com/hughbe/SwiftMAPI)).
- **Forensic and format work**, which needs what is actually in the file: every property entry with its raw tag, flags and bytes, the named property mapping entry by entry, and a check of the file against the specification.

A damaged file is read as far as it can be. A recipient or attachment that cannot be read is left out rather than failing the whole message; a damaged value makes only that value unreadable. `validate()` reports what was wrong.

## Installation

Add the following line to your project's SwiftPM dependencies:
```swift
.package(url: "https://github.com/hughbe/MsgReader", from: "2.0.0"),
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
- 8-bit strings (`PtypString8`) are decoded with the object's code page: PidTagMessageCodepage, then PidTagInternetCodepage, then the code page of the message it belongs to, else Windows-1252. `string8Encoding` says which encoding an object uses.
- `header` gives the counts and next IDs at the start of a message's property stream, as stored.
- `namedPropertyMapping` gives the mapping's entries as stored, including their GUID indexes and string offsets, and the positions of any entries that cannot be read. `ids(of:)` lists every ID the mapping gives one name.
- `attachment.readEmbeddedMessage()` throws where `embeddedMessage` returns nil, so you can see why an embedded message cannot be read.

## Validating a file

`validate()` checks the message, its recipients, attachments and embedded messages against MS-OXMSG and returns what it finds. It reads every value, so it is slower than opening the file:

```swift
for issue in msg.validate() {
    print(issue)  // e.g. "message: named property 0x8A5C001E is not in the named property mapping"
}
```

It reports:

- recipients, attachments or embedded messages that cannot be read
- header counts of recipients or attachments that do not match the storages
- property IDs repeated within an object, values that cannot be read, and entry sizes that do not match their stream
- named properties missing from the mapping, and mapping entries that cannot be read or that repeat a name
- streams no property refers to, and streams or storages MS-OXMSG does not define

Each issue has a `path` to the object (such as `__attach_version1.0_#00000000/__substg1.0_3701000D`) and a `kind` to switch over.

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
