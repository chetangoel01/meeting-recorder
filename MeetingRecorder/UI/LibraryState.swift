import SwiftUI

enum NoteTab: String, CaseIterable {
    case notes = "Notes"
    case transcript = "Transcript"
}

// What the library window shows and asks. It lives outside the window, so
// the app's menus can act on the meeting that is open in it.
@MainActor
final class LibraryState: ObservableObject {
    // Something the user types a name for.
    enum Naming: Equatable {
        // With a meeting that moves into the folder once it's there.
        case newFolder(for: TranscriptRecord?)
        case folder(String)
        case meeting(TranscriptRecord)

        var title: String {
            switch self {
            case .newFolder: "New Folder"
            case .folder: "Rename Folder"
            case .meeting: "Rename Meeting"
            }
        }

        var prompt: String {
            switch self {
            case .newFolder, .folder: "Folder name"
            case .meeting: "Title"
            }
        }

        var action: String {
            switch self {
            case .newFolder: "Create"
            case .folder, .meeting: "Rename"
            }
        }

        var message: String {
            switch self {
            case .newFolder(for: nil): "Folders are in the sidebar, and on disk beside your meetings."
            case let .newFolder(for: meeting?): "“\(meeting.title)” moves into the new folder."
            case .folder, .meeting: ""
            }
        }

        fileprivate var currentName: String {
            switch self {
            case .newFolder: ""
            case let .folder(name): name
            case let .meeting(record): record.title
            }
        }
    }

    @Published var scope = LibraryScope.all
    @Published var selection: UUID?
    @Published var search = ""
    @Published var tab = NoteTab.notes
    // Bumped to put the cursor in the search field.
    @Published private(set) var searchRequest = 0

    @Published private(set) var naming = Naming.newFolder(for: nil)
    @Published var name = ""
    @Published var isNaming = false
    @Published private(set) var folderToDelete = ""
    @Published var isDeletingFolder = false

    func focusSearch() {
        searchRequest += 1
    }

    func askForName(of naming: Naming) {
        self.naming = naming
        name = naming.currentName
        isNaming = true
    }

    func askToDelete(folder: String) {
        folderToDelete = folder
        isDeletingFolder = true
    }
}
