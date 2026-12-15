//
//  BloomFilter.swift
//  BitcoinKit
//
//  Created by Kishikawa Katsumi on 2018/01/30.
//  Copyright © 2018 Kishikawa Katsumi. All rights reserved.
//

import Foundation

public struct BloomFilter {
    let nHashFuncs: UInt32
    let nTweak: UInt32
    let size: UInt32
    let nFlag: UInt8 = 0
    var filter: [UInt8]
    var elementsCount: Int

    var data: Data {
        Data(filter)
    }

    let MAX_FILTER_SIZE: UInt32 = 36000
    let MAX_HASH_FUNCS: UInt32 = 50

    init(elements: [Data]) {
        let nTweak = arc4random_uniform(UInt32.max)
        self.init(elements: elements.count, falsePositiveRate: 0.00005, randomNonce: nTweak)

        for element in elements {
            insert(Data(element))
        }
    }

    init(elements: Int, falsePositiveRate: Double, randomNonce nTweak: UInt32) {
        elementsCount = elements
        // At least one element, so the hash function count below is finite; both values are clamped as `Double`
        // before the conversion, so a huge element count can't overflow `UInt32`
        let elements = Double(max(1, elements))
        let filterBits = min(max(0, -1.0 / pow(log(2), 2) * elements * log(falsePositiveRate)), Double(MAX_FILTER_SIZE * 8))
        size = max(1, UInt32(filterBits) / 8)
        filter = [UInt8](repeating: 0, count: Int(size))
        let hashFuncs = min(max(0, Double(size * UInt32(8)) / elements * log(2)), Double(MAX_HASH_FUNCS))
        nHashFuncs = max(1, UInt32(hashFuncs))
        self.nTweak = nTweak
    }

    mutating func insert(_ data: Data) {
        for i in 0 ..< nHashFuncs {
            let seed = i &* 0xFBA4_C795 &+ nTweak
            let nIndex = Int(MurmurHash.hashValue(data, seed) % (size * 8))
            filter[nIndex >> 3] |= (1 << (7 & nIndex))
        }
    }
}

extension BloomFilter: CustomDebugStringConvertible {
    public var debugDescription: String {
        filter.compactMap { bits(fromByte: $0).map(\.description).joined() }.joined()
    }

    enum Bit: UInt8, CustomStringConvertible {
        case zero, one

        var description: String {
            switch self {
            case .one: return "1"
            case .zero: return "0"
            }
        }
    }

    func bits(fromByte byte: UInt8) -> [Bit] {
        var byte = byte
        var bits = [Bit](repeating: .zero, count: 8)
        for i in 0 ..< 8 {
            let currentBit = byte & 0x01
            if currentBit != 0 {
                bits[i] = .one
            }
            byte >>= 1
        }
        return bits
    }
}
