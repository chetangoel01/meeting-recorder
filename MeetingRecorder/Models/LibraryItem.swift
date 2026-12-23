import Foundation

// What the library's reading pane shows: a finished meeting, or one that is
// still being worked on or couldn't be finished.
enum LibraryItem: Hashable, Sendable {
    case meeting(UUID)
    case unfinished(UUID)
}
