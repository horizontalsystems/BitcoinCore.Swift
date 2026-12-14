import Foundation

public class ScriptConverter {
    public init() {}

    public func encode(script: Script) -> Data {
        var scriptData = Data()
        for chunk in script.chunks {
            if let data = chunk.data {
                scriptData += OpCode.push(data)
            } else {
                scriptData += Data([chunk.opCode])
            }
        }
        return scriptData
    }

    /// Length bytes of PUSHDATA1/2/4 are read relative to the opcode position `it` (little endian).
    private func getPushRange(data: Data, it: Int) throws -> Range<Int> {
        let opCode = data[it]

        var bytesCount: Int?
        var bytesOffset = 1
        switch opCode {
        case 0x01 ... 0x4B: bytesCount = Int(opCode)
        case 0x4C: // The next byte contains the number of bytes to be pushed onto the stack
            bytesOffset += 1
            guard data.count > it + 1 else {
                throw ScriptError.wrongScriptLength
            }
            bytesCount = Int(data[it + 1])
        case 0x4D: // The next two bytes contain the number of bytes to be pushed onto the stack in little endian order
            bytesOffset += 2
            guard data.count > it + 2 else {
                throw ScriptError.wrongScriptLength
            }
            bytesCount = Int(data[it + 2]) << 8 + Int(data[it + 1])
        case 0x4E: // The next four bytes contain the number of bytes to be pushed onto the stack in little endian order
            bytesOffset += 4
            guard data.count > it + 4 else {
                throw ScriptError.wrongScriptLength
            }
            bytesCount = Int(data[it + 4]) << 24 + Int(data[it + 3]) << 16 + Int(data[it + 2]) << 8 + Int(data[it + 1])
        default: break
        }
        // it < data.count, bytesOffset <= 5 and keyLength < 2^32, so the sum can't overflow
        guard let keyLength = bytesCount, data.count >= it + bytesOffset + keyLength else {
            throw ScriptError.wrongScriptLength
        }
        return Range(uncheckedBounds: (lower: it + bytesOffset, upper: it + bytesOffset + keyLength))
    }
}

extension ScriptConverter: IScriptConverter {
    public func decode(data: Data) throws -> Script {
        let data = Data(data) // rebase slices so that indices start at 0
        var chunks = [Chunk]()
        var it = 0
        while it < data.count {
            let opCode = data[it]
            switch opCode {
            case 0x01 ... 0x4E:
                let range = try getPushRange(data: data, it: it)
                chunks.append(Chunk(scriptData: data, index: it, payloadRange: range))
                it = range.upperBound
            default:
                chunks.append(Chunk(scriptData: data, index: it, payloadRange: nil))
                it += 1
            }
        }
        return Script(with: data, chunks: chunks)
    }
}
