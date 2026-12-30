import Foundation

/// Reads where items in the Trash came from.
///
/// Finder and the system Trash call save this in the Trash folder's `.DS_Store`, as two
/// records per item: `ptbL` (original folder) and `ptbN` (original name). The format isn't
/// documented, so every read is bounds-checked and anything unexpected gives no answer.
enum PutBackRecords {
    /// Maps each item's name in the Trash to its original path.
    static func parse(_ data: Data) -> [String: String] {
        var reader = Reader(bytes: [UInt8](data))
        reader.readTree()
        var paths: [String: String] = [:]
        for (item, folder) in reader.folders {
            // Written with or without a slash at either end, depending on the macOS version.
            var parts = PathTools.names(folder).filter { !$0.isEmpty }
            if parts.starts(with: ["System", "Volumes", "Data"]) { parts.removeFirst(3) }
            let path = "/" + (parts + [reader.names[item] ?? item]).joined(separator: "/")
            if SafetyPolicy.isCanonical(path) { paths[item] = path }
        }
        return paths
    }

    private struct Reader {
        let bytes: [UInt8]
        var folders: [String: String] = [:]
        var names: [String: String] = [:]
        private var blocks: [Int] = []
        private var visited = Set<Int>()

        init(bytes: [UInt8]) { self.bytes = bytes }

        /// The file is a small allocator ("Bud1") holding one B-tree ("DSDB") of records.
        mutating func readTree() {
            guard number(0) == 1, code(4) == "Bud1", let rootOffset = number(8) else { return }
            let root = rootOffset + 4
            guard let count = number(root), count <= 65_536 else { return }
            for index in 0..<count {
                guard let address = number(root + 8 + index * 4) else { return }
                blocks.append(address)
            }
            var cursor = root + 8 + (count + 255) / 256 * 256 * 4
            guard let entries = number(cursor), entries <= 64 else { return }
            cursor += 4
            for _ in 0..<entries {
                guard bytes.indices.contains(cursor) else { return }
                let length = Int(bytes[cursor])
                guard cursor + 1 + length <= bytes.count, let block = number(cursor + 1 + length) else { return }
                if bytes[(cursor + 1)..<(cursor + 1 + length)].elementsEqual("DSDB".utf8),
                   let header = start(of: block), let top = number(header) {
                    readNode(top)
                    return
                }
                cursor += 1 + length + 4
            }
        }

        private mutating func readNode(_ block: Int) {
            guard visited.insert(block).inserted, visited.count <= 4096, var cursor = start(of: block),
                  let last = number(cursor), let count = number(cursor + 4) else { return }
            cursor += 8
            for _ in 0..<count {
                if last != 0 {
                    guard let child = number(cursor) else { return }
                    readNode(child)
                    cursor += 4
                }
                guard let next = readRecord(at: cursor) else { return }
                cursor = next
            }
            if last != 0 { readNode(last) }
        }

        /// Returns where the next record starts.
        private mutating func readRecord(at start: Int) -> Int? {
            guard let item = text(at: start), let field = code(item.end), let type = code(item.end + 4) else { return nil }
            let value = item.end + 8
            switch type {
            case "bool": return value + 1
            case "long", "shor", "type": return value + 4
            case "comp", "dutc": return value + 8
            case "blob": return number(value).map { value + 4 + $0 }
            case "ustr":
                guard let content = text(at: value) else { return nil }
                if field == "ptbL" { folders[item.string] = content.string }
                if field == "ptbN" { names[item.string] = content.string }
                return content.end
            default: return nil
            }
        }

        private func start(of block: Int) -> Int? {
            blocks.indices.contains(block) ? (blocks[block] & ~0x1F) + 4 : nil
        }

        private func number(_ offset: Int) -> Int? {
            guard offset >= 0, offset <= bytes.count - 4 else { return nil }
            return bytes[offset..<(offset + 4)].reduce(0) { $0 << 8 | Int($1) }
        }

        private func code(_ offset: Int) -> String? {
            guard offset >= 0, offset <= bytes.count - 4 else { return nil }
            return String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii)
        }

        /// A character count, then that many UTF-16 characters.
        private func text(at offset: Int) -> (string: String, end: Int)? {
            guard let length = number(offset), length <= 4096 else { return nil }
            let end = offset + 4 + length * 2
            guard end <= bytes.count else { return nil }
            return String(bytes: bytes[(offset + 4)..<end], encoding: .utf16BigEndian).map { ($0, end) }
        }
    }
}
