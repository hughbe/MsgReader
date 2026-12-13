//
//  MsgReadError.swift
//  
//
//  Created by Hugh Bellamy on 01/10/2020.
//

public enum MsgReadError: Error, Equatable, Sendable {
    /// A stream or storage the format requires is not there.
    case missingStream(name: String)
    /// A value was asked for from a storage, which holds other storages and streams rather than bytes.
    case notAStream(name: String)
    /// A structure is too short, or refers to data outside its stream.
    case corrupted
}
