import Testing
@testable import CleanCore

@Suite struct SearchTests {
    let home = "/Users/arjinjoshi"

    private func item(_ path: String, from original: String? = nil) -> CleanItem {
        CleanItem(path: path, category: original == nil ? .media : .trash, group: "Files", safety: .review, bytes: 1, originalPath: original)
    }

    @Test func findsNamesAndFolders() {
        let trek = item(home + "/Movies/Trips/Trek day 1.mov")
        for text in ["trek", "DAY 1", "trips", "movies/trips", "~/Movies"] { #expect(trek.matches(text, home: home), "\(text)") }
        #expect(!trek.matches("harbour", home: home))
        #expect(item("/Applications/Chess Club.app").matches("applications", home: home))
    }

    /// The home folder is shown as ~, so its name isn't something to find.
    @Test func ownUserNameDoesNotMatchEverything() {
        let trek = item(home + "/Movies/Trek day 1.mov")
        for text in ["arjin", "arjinjoshi", "users"] { #expect(!trek.matches(text, home: home), "\(text)") }
        #expect(item(home + "/Movies/Arjin Joshi showreel.mov").matches("arjin", home: home))
        #expect(item("/Users/arjinjoshi-old/film.mov").matches("arjin", home: home))
    }

    /// Copy Path gives the full path, so pasting it has to find the file.
    @Test func findsAPastedPath() {
        let trek = item(home + "/Movies/Trek day 1.mov")
        #expect(trek.matches(trek.path, home: home))
        #expect(trek.matches(home + "/Movies", home: home))
        #expect(!trek.matches(home + "/Pictures", home: home))
    }

    /// A row in the Trash says where the file came from, not that it's in the Trash.
    @Test func trashIsSearchedByOriginalFolder() {
        let trek = item(home + "/.Trash/Trek day 1.mov", from: home + "/Movies/Trek day 1.mov")
        #expect(trek.matches("movies", home: home))
        #expect(!trek.matches(".trash", home: home))
        #expect(!trek.matches("arjin", home: home))
    }
}
