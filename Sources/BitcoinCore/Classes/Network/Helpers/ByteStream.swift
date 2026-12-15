//
//  ByteStream.swift
//  BitcoinKit
//
//  Created by Kishikawa Katsumi on 2018/02/11.
//  Copyright © 2018 Kishikawa Katsumi. All rights reserved.
//

import Foundation
import HsExtensions

/// Sequential, bounds-checked reader over a `Data` buffer.
///
/// Every read throws `BitcoinCoreErrors.Deserialization` instead of trapping when the
/// buffer does not contain enough bytes, so it is safe to use on untrusted input such as P2P messages.
public class ByteStream {
    public let data: Data
    private var offset = 0

    public var availableBytes: Int {
        data.count - offset
    }

    /// The next byte without consuming it, or `nil` at the end of the data.
    public var last: UInt8? {
        offset < data.count ? data[data.startIndex + offset] : nil
    }

    public init(_ data: Data) {
        self.data = data
    }

    private func ensureAvailable(_ count: Int) throws {
        guard count >= 0, count <= availableBytes else {
            throw BitcoinCoreErrors.Deserialization.notEnoughData(needed: count, available: availableBytes)
        }
    }

    /// Reads `MemoryLayout<T>.size` raw bytes as `T` (host byte order is little-endian on all supported platforms).
    /// The load is unaligned, so it is valid at any offset. The generic signature is deliberately left unconstrained as on master.
    public func read<T>(_ type: T.Type) throws -> T {
        let size = MemoryLayout<T>.size
        try ensureAvailable(size)

        let value = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: type) }
        offset += size
        return value
    }

    /// Reads a variable-length integer. Returns `VarInt(0)` when called exactly at the end of the data;
    /// throws when the value itself is truncated.
    public func read(_: VarInt.Type) throws -> VarInt {
        guard availableBytes > 0 else {
            return VarInt(0)
        }

        let prefix = try read(UInt8.self)
        let length: UInt64
        switch prefix {
        case 0xFD: length = try UInt64(read(UInt16.self))
        case 0xFE: length = try UInt64(read(UInt32.self))
        case 0xFF: length = try read(UInt64.self)
        default: length = UInt64(prefix)
        }
        return VarInt(length)
    }

    /// Reads a length-prefixed string. NUL bytes are removed; non-ASCII bytes are decoded as UTF-8 (invalid sequences replaced).
    public func read(_: VarString.Type) throws -> VarString {
        let length = try read(VarInt.self).underlyingValue
        guard let size = Int(exactly: length) else {
            throw BitcoinCoreErrors.Deserialization.invalidLength
        }
        let bytes = try read(Data.self, count: size)
        return VarString(ByteStream.string(from: bytes), length: size)
    }

    public func read(_: Data.Type, count: Int) throws -> Data {
        guard count >= 0 else {
            throw BitcoinCoreErrors.Deserialization.invalidLength
        }
        try ensureAvailable(count)

        let start = data.startIndex + offset
        let value = data[start ..< (start + count)]
        offset += count
        return Data(value)
    }

    /// Reads a VarInt item count and validates it against `maxItems` and against the bytes left in
    /// the stream, assuming every item takes at least `minItemSize` bytes.
    public func readCount(maxItems: Int, minItemSize: Int) throws -> Int {
        let rawCount = try read(VarInt.self).underlyingValue
        guard let count = Int(exactly: rawCount), count <= maxItems else {
            throw BitcoinCoreErrors.Deserialization.tooManyItems
        }

        if minItemSize > 0 {
            let (needed, overflow) = count.multipliedReportingOverflow(by: minItemSize)
            guard !overflow, needed <= availableBytes else {
                throw BitcoinCoreErrors.Deserialization.tooManyItems
            }
        }

        return count
    }

    /// Reads `count` bytes and returns a new stream over them.
    public func subStream(count: Int) throws -> ByteStream {
        try ByteStream(read(Data.self, count: count))
    }

    /// Decodes bytes received from the network as a string without trapping, with NUL bytes removed.
    /// ASCII input decodes exactly as before; anything else is decoded as UTF-8 with invalid sequences replaced.
    public static func string(from data: Data) -> String {
        if let string = String(bytes: data, encoding: .ascii) {
            return string.replacingOccurrences(of: "\0", with: "")
        }
        return String(decoding: data.filter { $0 != 0 }, as: UTF8.self)
    }
}
