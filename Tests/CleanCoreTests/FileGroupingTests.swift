import Testing
@testable import CleanCore

/// Which files Organize puts together, judged by name alone.
struct FileGroupingTests {
    private func groups(
        _ names: [String], by grouping: Organizer.Grouping = .related, existing: [String] = [], ignoring: [String] = [],
        in folder: String = "Downloads"
    ) -> [String: [String]] {
        let found = FileGrouping(existingFolders: existing, ignoring: ignoring, folderName: folder).groups(names, by: grouping)
        return Dictionary(uniqueKeysWithValues: found.map { ($0.folderName, $0.members.map { names[$0] }.sorted()) })
    }

    @Test func aTopicBringsDifferentTypesTogether() {
        #expect(groups(["Trek day 1.mov", "Trek day 2.mov", "Trek budget.pdf", "Phone bill.pdf", "Gas receipt.pdf"]) == [
            "Trek": ["Trek budget.pdf", "Trek day 1.mov", "Trek day 2.mov"],
            "PDFs": ["Gas receipt.pdf", "Phone bill.pdf"],
        ])
    }

    @Test func theTopicCanBeAnywhereInTheName() {
        #expect(groups(["Trek day 1.mov", "TrekMap.png", "Budget for the trek.xlsx"]) == [
            "Trek": ["Budget for the trek.xlsx", "Trek day 1.mov", "TrekMap.png"],
        ])
    }

    @Test func oneWordInCommonIsNotEnoughForTwoFiles() {
        #expect(groups(["Annual report.pdf", "Annual leave.docx"]).isEmpty)
    }

    @Test func twoWordsInCommonAreEnough() {
        #expect(groups(["Kathmandu_office_lease.pdf", "Kathmandu office plan.png"]) == [
            "Kathmandu office": ["Kathmandu office plan.png", "Kathmandu_office_lease.pdf"],
        ])
    }

    @Test func oneDocumentInTwoFormatsIsATopic() {
        #expect(groups(["Thesis.docx", "Thesis (1).pdf"]) == ["Thesis": ["Thesis (1).pdf", "Thesis.docx"]])
    }

    @Test func singularAndPluralAreTheSameTopic() {
        #expect(groups(["Invoice March.pdf", "Invoices 2026.xlsx"]) == ["Invoice": ["Invoice March.pdf", "Invoices 2026.xlsx"]])
    }

    @Test func namesFromCamerasAndChatAppsAreNotTopics() {
        #expect(groups(["IMG_0001.jpg", "IMG_0002.jpg", "WhatsApp Image 2026-12-01.jpeg", "VID_20261201.mp4", "VID_20261202.mp4"]) == [
            "Photos": ["IMG_0001.jpg", "IMG_0002.jpg", "WhatsApp Image 2026-12-01.jpeg"],
            "Videos": ["VID_20261201.mp4", "VID_20261202.mp4"],
        ])
    }

    @Test func randomLettersAndNumbersAreNotTopics() {
        #expect(groups(["a3fbed92-fac1.pdf", "77fac0bed.png", "fac91bed3.zip"]).isEmpty)
    }

    @Test func yourOwnNameIsNotATopic() {
        let names = ["Arjin Joshi passport.jpg", "Arjin_Joshi_resume.pdf", "arjin joshi showreel.mov"]
        #expect(groups(names, ignoring: ["Arjin Joshi"]).isEmpty)
    }

    @Test func theFoldersOwnNameIsNotATopic() {
        #expect(groups(["Trek one.mov", "Trek two.mov", "Trek map.pdf"], in: "Trek") == ["Videos": ["Trek one.mov", "Trek two.mov"]])
    }

    @Test func nepaliNamesWork() {
        #expect(groups(["दशैं खर्च.pdf", "दशैं यात्रा.mp4", "दशैं टीका.jpg"]) == [
            "दशैं": ["दशैं खर्च.pdf", "दशैं टीका.jpg", "दशैं यात्रा.mp4"],
        ])
    }

    @Test func aFileJoinsAFolderThatAlreadyHasItsTopic() {
        #expect(groups(["Trek day 3.mov", "Lease.pdf"], existing: ["trek", "PDFs"]) == ["trek": ["Trek day 3.mov"], "PDFs": ["Lease.pdf"]])
    }

    @Test func noFolderIsMadeForASingleFile() {
        #expect(groups(["Lease.pdf", "Song.mp3"]).isEmpty)
    }

    @Test func aPhotoStaysWithItsClipAndAVideoWithItsSubtitles() {
        #expect(groups(["IMG_1.HEIC", "IMG_1.MOV", "IMG_2.HEIC", "Film.mp4", "Film.srt", "Other.mp4"], by: .kind) == [
            "Photos": ["IMG_1.HEIC", "IMG_1.MOV", "IMG_2.HEIC"],
            "Videos": ["Film.mp4", "Film.srt", "Other.mp4"],
        ])
    }

    @Test func byTypeIgnoresTopics() {
        #expect(groups(["Trek day 1.mov", "Trek day 2.mov", "Trek budget.pdf", "Lease.pdf", "Screenshot 2026-12-01 at 10.12.13.png", "Screenshot 2026-12-02 at 10.12.13.png"], by: .kind) == [
            "Videos": ["Trek day 1.mov", "Trek day 2.mov"],
            "PDFs": ["Lease.pdf", "Trek budget.pdf"],
            "Screenshots": ["Screenshot 2026-12-01 at 10.12.13.png", "Screenshot 2026-12-02 at 10.12.13.png"],
        ])
    }

    @Test func documentsAreNotPutInAFolderNamedLikeTheOneTheyAreIn() {
        #expect(groups(["Lease.docx", "Letter.pages"], by: .kind, in: "Documents") == ["Text documents": ["Lease.docx", "Letter.pages"]])
    }
}
