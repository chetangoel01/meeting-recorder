import Testing
@testable import MeetingRecorder

struct LibraryKeyTests {
    private func isTaken(_ key: LibraryKey, typing: Bool = false, list: Bool = false, navigation: Bool = false) -> Bool {
        key.isForLibrary(isTyping: typing, isInList: list, usesKeyboardNavigation: navigation)
    }

    @Test func keysGoWhereTheyAreMeant() {
        // To a note that is being written.
        for key in [LibraryKey.up, .space, .enter, .escape, .delete] { #expect(!isTaken(key, typing: true)) }
        // To the sidebar, which moves its own selection.
        #expect(!isTaken(.down, list: true))
        #expect(isTaken(.escape, list: true))
        // A flat list has no use for these, and Days has.
        #expect(isTaken(.left, list: true))
        // To the button that has the focus.
        #expect(!isTaken(.space, navigation: true))
        #expect(isTaken(.down, navigation: true))
        #expect(isTaken(.space))
    }

    @Test func letsOtherKeysPass() {
        #expect(LibraryKey(keyCode: 0) == nil)
        #expect(LibraryKey(keyCode: 125) == .down)
    }
}
