import Foundation

/// Qwen2 byte-level BPE. The three chat boundary tokens are handled before
/// the text split. No remote tokenizer, writable model directory or chat log.
struct SerenaTokenizer: Sendable {
    private let bytes: [Int]
    private let pairs: [UInt64:UInt64]
    private let split: NSRegularExpression
    private static let specials = ["<|im_start|>":151644,"<|im_end|>":151645,"<|endoftext|>":151643]

    init(url: URL) throws {
        let data = try Data(contentsOf:url)
        func read(_ pos: Int) -> Int {
            Int(data.withUnsafeBytes { UInt32(littleEndian:$0.loadUnaligned(fromByteOffset:pos*4,as:UInt32.self)) })
        }
        guard data.count >= 1028, read(0) == 151387,
              data.count == (257+read(0)*3)*4 else { throw CocoaError(.fileReadCorruptFile) }
        bytes = (1...256).map(read)
        var map = [UInt64:UInt64]()
        map.reserveCapacity(read(0))
        for rank in 0..<read(0) {
            let offset = 257 + rank*3
            let key = UInt64(read(offset)) << 32 | UInt64(read(offset+1))
            map[key] = UInt64(rank) << 32 | UInt64(read(offset+2))
        }
        pairs = map
        split = try NSRegularExpression(pattern:#"<\|(?:im_start|im_end|endoftext)\|>|(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?\p{L}+|\p{N}| ?[^\s\p{L}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+"#)
    }

    func encode(text:String) -> [Int] {
        var ids = [Int]()
        // Split controls independently so adjacent punctuation can't swallow "<".
        let normalized = text.precomposedStringWithCanonicalMapping
        var rest = normalized[...]
        while !rest.isEmpty {
            let next = Self.specials.compactMap { key, id in rest.range(of:key).map { ($0,id) } }
                .min { $0.0.lowerBound < $1.0.lowerBound }
            let body = String(rest[..<(next?.0.lowerBound ?? rest.endIndex)]) as NSString
            for match in split.matches(in:body as String,range:NSRange(location:0,length:body.length)) {
                var part = body.substring(with:match.range).utf8.map { bytes[Int($0)] }
                while part.count > 1 {
                    var best = UInt64.max
                    for index in 1..<part.count {
                        let key = UInt64(part[index-1]) << 32 | UInt64(part[index])
                        if let hit = pairs[key], hit < best { best = hit }
                    }
                    guard best != .max else { break }
                    var compact = [Int]()
                    var i = 0
                    while i < part.count {
                        if i+1 < part.count, pairs[UInt64(part[i]) << 32 | UInt64(part[i+1])] == best {
                            compact.append(Int(best & 0xffffffff))
                            i += 2
                        } else {
                            compact.append(part[i])
                            i += 1
                        }
                    }
                    part = compact
                }
                ids += part
            }
            guard let next else { break }
            ids.append(next.1)
            rest = rest[next.0.upperBound...]
        }
        return ids
    }
}

#if canImport(VocelloMetal4Core) && !targetEnvironment(simulator)
import VocelloMetal4Core
extension SerenaTokenizer: Metal4TextTokenizer {}
#endif
