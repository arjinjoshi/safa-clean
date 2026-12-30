import Foundation

/// The kinds of file Organize sorts. Files of any other kind stay where they are.
public enum FileKind: String, CaseIterable, Sendable {
    case photo, screenshot, video, document, pdf, spreadsheet, presentation, book, audio, archive, installer

    public init?(name: String) {
        let ext = FileTypes.fileExtension(name)
        guard let kind = Self.byExtension[ext] else { return nil }
        let name = name.lowercased()
        self = kind == .photo && (name.hasPrefix("screenshot") || name.hasPrefix("screen shot")) ? .screenshot : kind
    }

    public var folderName: String {
        switch self {
        case .photo: "Photos"
        case .screenshot: "Screenshots"
        case .video: "Videos"
        case .document: "Documents"
        case .pdf: "PDFs"
        case .spreadsheet: "Spreadsheets"
        case .presentation: "Presentations"
        case .book: "Books"
        case .audio: "Audio"
        case .archive: "Archives"
        case .installer: "Installers"
        }
    }

    private static let byExtension: [String: FileKind] = {
        let kinds: [(FileKind, Set<String>)] = [
            // Edits and subtitles are only useful next to the photo or video they belong to.
            (.photo, FileTypes.photo.union(["svg", "aae", "xmp"])), (.video, FileTypes.video.union(["srt", "vtt", "sub", "ass"])),
            (.document, ["doc", "docx", "pages", "rtf", "txt", "md", "odt"]), (.pdf, ["pdf"]),
            (.spreadsheet, ["xls", "xlsx", "numbers", "csv", "tsv", "ods"]), (.presentation, ["ppt", "pptx", "key", "odp"]),
            (.book, ["epub", "mobi", "azw3"]), (.audio, FileTypes.audio), (.archive, FileTypes.archive), (.installer, FileTypes.installer),
        ]
        return Dictionary(kinds.flatMap { kind, all in all.map { ($0, kind) } }, uniquingKeysWith: { first, _ in first })
    }()
}

/// Decides which files belong together, from their names alone.
///
/// A topic is a word, or a few words in a row, that several names share. One word in common is weak
/// evidence, so it takes three files, or two when it's all that one of the names says.
struct FileGrouping {
    struct Found {
        let folderName: String
        /// Positions in the list of names.
        let members: [Int]
    }

    private struct Word { let key: String; let range: Range<String.Index> }

    private static let longestTopic = 4
    private let folderName: String
    private let ignored: Set<String>
    private let existing: [String: String]
    private let taken: Set<String>

    /// - Parameters:
    ///   - existingFolders: Folders that files may be added to.
    ///   - taken: Other names in use, which a new folder can't have.
    ///   - ignoring: Names that say nothing about a topic, such as the user's own.
    init(existingFolders: [String], taken: [String] = [], ignoring: [String], folderName: String) {
        self.folderName = folderName
        existing = Dictionary(existingFolders.map { (SafetyPolicy.fold($0), $0) }, uniquingKeysWith: { first, _ in first })
        self.taken = Set(taken.map(SafetyPolicy.fold))
        ignored = Self.generic.union((ignoring + [folderName]).flatMap { Self.words(in: $0, ignoring: []).map(\.key) })
    }

    func groups(_ names: [String], by grouping: Organizer.Grouping) -> [Found] {
        let topics = grouping == .related ? topics(names) : []
        let grouped = Set(topics.flatMap(\.members))
        return topics + kinds(names, names.indices.filter { !grouped.contains($0) })
    }

    // MARK: - By topic

    private func topics(_ names: [String]) -> [Found] {
        let stems = names.map(Self.stem)
        let words = stems.map { Self.words(in: $0, ignoring: ignored) }
        var filesByTopic: [String: Set<Int>] = [:]
        for file in words.indices {
            for topic in Self.phrases(words[file]) { filesByTopic[topic, default: []].insert(file) }
        }
        let wholeNames = Set(words.map { $0.map(\.key).joined(separator: " ") })
        var folders: [String: String] = [:]
        for folder in existing.values.sorted() {
            let topic = Self.words(in: folder, ignoring: ignored).map(\.key).joined(separator: " ")
            if !topic.isEmpty, folders[topic] == nil { folders[topic] = folder }
        }
        func needed(_ topic: String) -> Int {
            folders[topic] != nil ? 1 : topic.contains(" ") || wholeNames.contains(topic) ? 2 : 3
        }
        filesByTopic = filesByTopic.filter { $0.value.count >= needed($0.key) }

        var found: [Found] = []
        // The topic with the most files goes first, and then the most specific one.
        while let (topic, files) = filesByTopic.max(by: { a, b in
            a.value.count != b.value.count ? a.value.count < b.value.count
                : a.key.count != b.key.count ? a.key.count < b.key.count : a.key > b.key
        }) {
            let members = files.sorted()
            let name = folders[topic] ?? free(Self.title(topic, members.map { (stems[$0], words[$0]) }))
            found.append(Found(folderName: name, members: members))
            for other in Set(members.flatMap { Self.phrases(words[$0]) }) {
                guard let left = filesByTopic[other]?.subtracting(files) else { continue }
                filesByTopic[other] = left.count >= needed(other) ? left : nil
            }
        }
        return found
    }

    private static func phrases(_ words: [Word]) -> Set<String> {
        var phrases = Set<String>()
        for start in words.indices {
            for end in start..<min(words.count, start + longestTopic) {
                phrases.insert(words[start...end].map(\.key).joined(separator: " "))
            }
        }
        return phrases
    }

    /// Writes the topic the way most of the names do.
    private static func title(_ topic: String, _ files: [(stem: String, words: [Word])]) -> String {
        let length = topic.split(separator: " ").count
        var spellings: [String: Int] = [:]
        for (stem, words) in files {
            guard let start = words.indices.first(where: { start in
                start + length <= words.count && words[start..<start + length].map(\.key).joined(separator: " ") == topic
            }) else { continue }
            let text = stem[words[start].range.lowerBound..<words[start + length - 1].range.upperBound]
            let parts = text.unicodeScalars.split { !isLetter($0) && !isDigit($0) }.map { String(Substring($0)) }
            spellings[parts.joined(separator: " "), default: 0] += 1
        }
        let best = spellings.min { a, b in
            a.value != b.value ? a.value > b.value : a.key.count != b.key.count ? a.key.count < b.key.count : a.key < b.key
        }?.key ?? topic
        return best.prefix(1).uppercased() + best.dropFirst()
    }

    // MARK: - By kind

    private func kinds(_ names: [String], _ files: [Int]) -> [Found] {
        var kindOf = files.reduce(into: [Int: FileKind]()) { $0[$1] = FileKind(name: names[$1]) }
        // A Live Photo is a picture and a short clip with the same name.
        let photos = Set(files.filter { kindOf[$0] == .photo }.map { SafetyPolicy.fold(Self.stem(names[$0])) })
        for file in files where FileTypes.fileExtension(names[file]) == "mov" && photos.contains(SafetyPolicy.fold(Self.stem(names[file]))) {
            kindOf[file] = .photo
        }
        return FileKind.allCases.compactMap { kind in
            let members = files.filter { kindOf[$0] == kind }
            var name = kind.folderName
            if SafetyPolicy.fold(name) == SafetyPolicy.fold(folderName) {
                guard kind == .document else { return nil }
                name = "Text documents"
            }
            let folder = existing[SafetyPolicy.fold(name)]
            guard members.count >= (folder == nil ? 2 : 1) else { return nil }
            return Found(folderName: folder ?? free(name), members: members)
        }
    }

    private func free(_ name: String) -> String { taken.contains(SafetyPolicy.fold(name)) ? name + " files" : name }

    // MARK: - Words

    private static func stem(_ name: String) -> String {
        let stem = (name as NSString).deletingPathExtension
        return stem.lowercased().hasSuffix(".tar") ? String(stem.dropLast(4)) : stem
    }

    /// The words in a name that could say what it's about. Splits "TrekMap_2026" into "Trek" and "Map".
    private static func words(in text: String, ignoring ignored: Set<String>) -> [Word] {
        let scalars = text.unicodeScalars
        var words: [Word] = []
        for run in scalars.split(whereSeparator: { !isLetter($0) && !isDigit($0) }) {
            // Letters mixed with digits are usually a code. "Trek2026" still counts as a word.
            var letters = run[...]
            if let digit = run.firstIndex(where: isDigit) {
                guard run[digit...].allSatisfy(isDigit) else { continue }
                letters = run[..<digit]
            }
            var start = letters.startIndex, previous: Unicode.Scalar?
            for index in Array(letters.indices) + [letters.endIndex] {
                let scalar = index < letters.endIndex ? letters[index] : nil
                let isEnd = scalar == nil || (previous?.properties.isLowercase == true && scalar?.properties.isUppercase == true)
                if isEnd, start < index {
                    let key = key(String(text[start..<index]))
                    if !(key.utf8.count < 3 && key.utf8.allSatisfy { $0 < 128 }), !ignored.contains(key) {
                        words.append(Word(key: key, range: start..<index))
                    }
                    start = index
                }
                previous = scalar
            }
        }
        return words
    }

    /// Lowercase, and the same for "invoice" and "invoices".
    private static func key(_ word: String) -> String {
        let word = SafetyPolicy.fold(word)
        guard word.count > 4, word.hasSuffix("s"), !["ss", "us", "is"].contains(where: word.hasSuffix) else { return word }
        return String(word.dropLast())
    }

    /// Letters, with the vowel signs and joiners that scripts such as Devanagari write as separate characters.
    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .nonspacingMark, .spacingMark, .enclosingMark: true
        default: scalar.value == 0x200C || scalar.value == 0x200D
        }
    }

    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.generalCategory == .decimalNumber }

    /// Words that turn up in names of every kind, so sharing one means nothing.
    private static let generic = Set("""
        the and for from with copy final draft new old latest version ver rev edit edited update updated untitled
        img image photo picture pic dsc dscn dscf pxl vid video mov movie clip audio sound record recording rec screen
        screenshot shot scan scanned doc document pdf file folder download export backup whats app whatsapp telegram
        messenger page part sample temp tmp item number date time day week month year today book sheet spreadsheet slide
        presentation archive setup install installer
        jan january feb february mar march apr april may jun june jul july aug august sep sept september oct october
        nov november dec december mon monday tue tuesday wed wednesday thu thursday fri friday sat saturday sun sunday
        फोटो भिडियो फाइल कागजात नयाँ पुरानो अन्तिम
        """.split(whereSeparator: \.isWhitespace).map { key(String($0)) })
}
