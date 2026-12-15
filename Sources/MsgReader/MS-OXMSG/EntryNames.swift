//
//  EntryNames.swift
//
//
//  Created by Hugh Bellamy on 15/12/2026.
//

public extension MsgFile {
    /// [MS-OXMSG] The names of the storages and streams every .msg file uses for its structure, for readers that show or
    /// check a file's storages and streams.
    enum EntryNames {
        /// [MS-OXMSG] 2.4 The property stream, in the message's storage and each recipient, attachment and embedded message
        /// storage.
        public static let propertyStream = "__properties_version1.0"
        /// [MS-OXMSG] 2.2.3 The named property mapping's storage, in the top-level message's storage only.
        public static let namedPropertyMapping = "__nameid_version1.0"
        /// [MS-OXMSG] 2.2.1 The start of each recipient storage's name, before its number: "__recip_version1.0_#00000000".
        public static let recipientPrefix = "__recip_version1.0_"
        /// [MS-OXMSG] 2.2.2 The start of each attachment storage's name, before its number: "__attach_version1.0_#00000000".
        public static let attachmentPrefix = "__attach_version1.0_"
        /// [MS-OXMSG] 2.2.2.1 The storage of an attached message, in its attachment's storage.
        public static let embeddedMessage = "__substg1.0_3701000D"
    }
}
