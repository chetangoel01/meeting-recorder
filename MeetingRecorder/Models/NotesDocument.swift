import Foundation

// Meeting notes as the library shows, copies and shares them. They are
// Markdown that a model wrote and that people edit elsewhere, so this reads
// the shapes notes have and leaves everything else as text.
struct NotesDocument: Equatable, Sendable {
    struct Task: Hashable, Sendable {
        let text: String
        let isDone: Bool
        // Which one it is when several tasks say the same.
        let occurrence: Int
    }

    enum Block: Equatable, Sendable {
        case heading(String)
        case paragraph(String)
        // Lists inside lists have a higher level.
        case bullet(String, level: Int)
        case numbered(String, number: Int, level: Int)
        case task(Task, level: Int)
        case quote(String)
        case table(Table)
    }

    struct Table: Equatable, Sendable {
        let header: [String]
        // Each as long as the header.
        let rows: [[String]]

        // What a row says where there is no room for columns: each cell with
        // the name of its column. Empty cells say nothing.
        func fields(of row: [String]) -> [(name: String, value: String)] {
            zip(header, row).filter { !$1.isEmpty }.map { (name: $0, value: $1) }
        }
    }

    let blocks: [Block]

    private init(blocks: [Block]) {
        self.blocks = blocks
    }

    // The notes to read, without the list of things to do: neither the section
    // that has them nor a box anywhere else. The iPhone shows notes this way.
    var withoutActionItems: NotesDocument {
        var kept: [Block] = []
        var isInActionItems = false
        for block in blocks {
            if case let .heading(text) = block { isInActionItems = Self.isAboutActionItems(text) }
            if case .task = block { continue }
            if !isInActionItems { kept.append(block) }
        }
        return NotesDocument(blocks: kept)
    }

    private static func isAboutActionItems(_ heading: String) -> Bool {
        let words = InlineMarkdown.plain(heading).lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return ["action items", "action item", "actions", "to-dos", "to-do", "todos", "to do", "tasks"].contains(words)
    }

    init(markdown: String) {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var quote: [String] = []
        var indents: [Int] = []
        var occurrences: [String: Int] = [:]

        // A paragraph or a quote. Both go on until something else starts.
        func endParagraph() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            if !quote.isEmpty { blocks.append(.quote(quote.joined(separator: "\n"))) }
            paragraph = []
            quote = []
        }

        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
        var next = lines.startIndex
        while next < lines.endIndex {
            let line = lines[next]
            next += 1
            let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasPrefix(">") {
                if quote.isEmpty { endParagraph() }
                indents = []
                let quoted = text.drop { $0 == ">" || $0.isWhitespace }
                if !quoted.isEmpty { quote.append(String(quoted)) }
                continue
            }
            if !quote.isEmpty { endParagraph() }
            if text.isEmpty {
                endParagraph()
            } else if let heading = Self.heading(text) {
                endParagraph()
                indents = []
                blocks.append(.heading(heading))
            } else if let item = ListItem(line) {
                endParagraph()
                while let last = indents.last, last > item.indent { indents.removeLast() }
                if indents.last != item.indent { indents.append(item.indent) }
                let level = indents.count - 1
                if let box = item.box {
                    let occurrence = occurrences[item.text, default: 0]
                    occurrences[item.text] = occurrence + 1
                    let task = Task(text: item.text, isDone: line[box] != " ", occurrence: occurrence)
                    blocks.append(.task(task, level: level))
                } else if let number = item.number {
                    blocks.append(.numbered(item.text, number: number, level: level))
                } else {
                    blocks.append(.bullet(item.text, level: level))
                }
            } else if let header = Self.cells(text), next < lines.endIndex, Self.isTableRule(lines[next], columns: header.count) {
                endParagraph()
                indents = []
                next += 1
                var rows: [[String]] = []
                while next < lines.endIndex, let row = Self.cells(lines[next].trimmingCharacters(in: .whitespacesAndNewlines)) {
                    rows.append(header.indices.map { $0 < row.count ? row[$0] : "" })
                    next += 1
                }
                blocks.append(.table(Table(header: header, rows: rows)))
            } else if !Self.isRule(text) {
                indents = []
                paragraph.append(text)
            }
        }
        endParagraph()
        self.blocks = blocks
    }

    // The same text with one task ticked or not, and nothing else changed.
    // Nil when the task isn't in there any more.
    static func setting(_ task: Task, done: Bool, in markdown: String) -> String? {
        var occurrence = 0
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            guard let item = ListItem(line), let box = item.box, item.text == task.text else { continue }
            guard occurrence == task.occurrence else {
                occurrence += 1
                continue
            }
            if (line[box] != " ") == done { return markdown }
            return markdown.replacingCharacters(in: box...box, with: done ? "x" : " ")
        }
        return nil
    }

    private static func heading(_ text: String) -> String? {
        let marks = text.prefix { $0 == "#" }
        guard (1...6).contains(marks.count), text.dropFirst(marks.count).first?.isWhitespace == true else { return nil }
        return text.dropFirst(marks.count)
            .trimmingCharacters(in: CharacterSet(charactersIn: "# "))
    }

    // A line of dashes between sections. The headings already separate them.
    private static func isRule(_ text: String) -> Bool {
        text.count >= 3 && ["-", "*", "_"].contains { mark in text.allSatisfy { $0 == mark } }
    }

    // "| Task | Owner |", also without the outer bars. Nil without any bar.
    private static func cells(_ text: String) -> [String]? {
        var cells = [""]
        var isEscaped = false
        for character in text {
            if character == "|", !isEscaped {
                cells.append("")
            } else {
                if character == "|" { cells[cells.count - 1].removeLast() }
                cells[cells.count - 1].append(character)
            }
            isEscaped = character == "\\" && !isEscaped
        }
        guard cells.count > 1 else { return nil }
        cells = cells.map { $0.trimmingCharacters(in: .whitespaces) }
        if text.hasPrefix("|") { cells.removeFirst() }
        if cells.count > 1, cells.last == "" { cells.removeLast() }
        return cells
    }

    // "|---|:---:|", which makes the line above it a header.
    private static func isTableRule(_ line: Substring, columns: Int) -> Bool {
        guard let cells = cells(line.trimmingCharacters(in: .whitespacesAndNewlines)), cells.count == columns else { return false }
        return cells.allSatisfy { $0.contains("-") && $0.allSatisfy { "-:".contains($0) } }
    }

    // "- text", "1. text" or "- [ ] text".
    private struct ListItem {
        let indent: Int
        let number: Int?
        // The character between the brackets of a task.
        let box: String.Index?
        let text: String

        init?(_ line: Substring) {
            var rest = line.drop { $0 == " " || $0 == "\t" }
            indent = line[..<rest.startIndex].reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }

            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            if let mark = rest.first, "-*+".contains(mark) {
                number = nil
                rest = rest.dropFirst()
            } else if (1...3).contains(digits.count), let mark = rest.dropFirst(digits.count).first, ".)".contains(mark) {
                number = Int(digits)
                rest = rest.dropFirst(digits.count + 1)
            } else {
                return nil
            }
            guard let space = rest.first, space == " " || space == "\t" else { return nil }
            rest = rest.drop { $0 == " " || $0 == "\t" }

            let brackets = rest.prefix(4)
            if brackets.count == 4, brackets.first == "[", brackets.dropFirst(2).first == "]",
               let mark = brackets.dropFirst().first, " xX".contains(mark), brackets.last?.isWhitespace == true {
                box = rest.index(after: rest.startIndex)
                rest = rest.dropFirst(4)
            } else {
                box = nil
            }
            text = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

// MARK: - Copying and sharing

extension NotesDocument {
    // For places that only take plain text, such as a message.
    var plainText: String {
        var lines: [String] = []
        var previous: Block?
        for block in blocks {
            if let previous, !(previous.isListItem && block.isListItem) {
                // A list belongs to its heading, and a new section doesn't.
                if case .heading = previous {} else { lines.append("") }
            }
            switch block {
            case let .heading(text), let .paragraph(text):
                lines.append(InlineMarkdown.plain(text))
            case let .bullet(text, level):
                lines.append(Self.indent(level) + "• " + InlineMarkdown.plain(text))
            case let .numbered(text, number, level):
                lines.append(Self.indent(level) + "\(number). " + InlineMarkdown.plain(text))
            case let .task(task, level):
                lines.append(Self.indent(level) + (task.isDone ? "☑ " : "☐ ") + InlineMarkdown.plain(task.text))
            case let .quote(text):
                lines.append("“\(InlineMarkdown.plain(text))”")
            case let .table(table):
                // Columns don't line up in a message.
                for row in table.rows {
                    lines.append(table.fields(of: row).map { field in
                        let value = InlineMarkdown.plain(field.value)
                        return field.name.isEmpty ? value : "\(InlineMarkdown.plain(field.name)): \(value)"
                    }.joined(separator: " · "))
                }
            }
            previous = block
        }
        return lines.joined(separator: "\n")
    }

    private static func indent(_ level: Int) -> String {
        String(repeating: "    ", count: level)
    }

    // For documents and mail, which keep its headings and lists.
    var html: String {
        var html = ""
        // The lists that are open, from the outside in.
        var open: [String] = []
        func close(to level: Int) {
            while open.count > level { html += "</li></\(open.removeLast())>" }
        }
        func item(_ text: String, in list: String, level: Int) {
            close(to: level + 1)
            if open.count == level + 1, open.last != list { close(to: level) }
            if open.count == level + 1 {
                html += "</li><li>"
            } else {
                // The levels in between are there even if they have no text.
                while open.count <= level {
                    open.append(list)
                    html += "<\(list)><li>"
                }
            }
            html += text
        }
        for block in blocks {
            switch block {
            case let .heading(text):
                close(to: 0)
                html += "<h2>\(InlineMarkdown.html(text))</h2>"
            case let .paragraph(text):
                close(to: 0)
                html += "<p>\(InlineMarkdown.html(text))</p>"
            case let .bullet(text, level):
                item(InlineMarkdown.html(text), in: "ul", level: level)
            case let .numbered(text, _, level):
                item(InlineMarkdown.html(text), in: "ol", level: level)
            case let .task(task, level):
                // A box takes the place of the bullet.
                close(to: 0)
                let space = String(repeating: "&emsp;", count: level * 2)
                html += "<div>\(space)\(task.isDone ? "☑" : "☐") \(InlineMarkdown.html(task.text))</div>"
            case let .quote(text):
                close(to: 0)
                html += "<blockquote>\(InlineMarkdown.html(text))</blockquote>"
            case let .table(table):
                close(to: 0)
                func row(_ cells: [String], _ tag: String) -> String {
                    "<tr>" + cells.map { "<\(tag)>\(InlineMarkdown.html($0))</\(tag)>" }.joined() + "</tr>"
                }
                html += "<table>" + row(table.header, "th") + table.rows.map { row($0, "td") }.joined() + "</table>"
            }
        }
        close(to: 0)
        return html
    }
}

extension TranscriptRecord {
    // What Share sends. A message has no subject, so the text itself says
    // which meeting it is about.
    func sharedText(notes: Bool, actionItems: Bool = true) -> String {
        let document = NotesDocument(markdown: readableNotes)
        let words = notes && !readableNotes.isEmpty
            ? (actionItems ? document : document.withoutActionItems).plainText
            : TranscriptDocument(markdown: text).plainText
        return "\(title)\n\(startedAt.formatted(date: .long, time: .shortened))\n\n\(words)"
    }
}

private extension NotesDocument.Block {
    var isListItem: Bool {
        switch self {
        case .bullet, .numbered, .task: true
        case .heading, .paragraph, .quote, .table: false
        }
    }
}

// Emphasis, code and links inside a line.
enum InlineMarkdown {
    static func plain(_ text: String) -> String {
        replace(in: text, with: \.plain)
    }

    static func html(_ text: String) -> String {
        replace(in: escaped(text), with: \.html).replacingOccurrences(of: "\n", with: "<br>")
    }

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private struct Rule {
        let pattern: String
        let plain: String
        let html: String
    }

    private static let rules = [
        Rule(pattern: #"`([^`]+)`"#, plain: "$1", html: "<code>$1</code>"),
        Rule(
            pattern: #"\[([^\]]+)\]\(((?:https?://|mailto:)[^)\s]+)\)"#,
            plain: "$1 ($2)",
            html: #"<a href="$2">$1</a>"#
        ),
        Rule(pattern: #"\*\*(?=\S)(.+?)(?<=\S)\*\*"#, plain: "$1", html: "<strong>$1</strong>"),
        Rule(pattern: #"(?<!\w)__(?=\S)(.+?)(?<=\S)__(?!\w)"#, plain: "$1", html: "<strong>$1</strong>"),
        Rule(pattern: #"(?<![\w*])\*(?=[^\s*])(.+?)(?<=[^\s*])\*(?![\w*])"#, plain: "$1", html: "<em>$1</em>"),
        Rule(pattern: #"(?<![\w_])_(?=[^\s_])(.+?)(?<=[^\s_])_(?![\w_])"#, plain: "$1", html: "<em>$1</em>"),
    ]

    private static func replace(in text: String, with template: KeyPath<Rule, String>) -> String {
        rules.reduce(text) { text, rule in
            text.replacingOccurrences(of: rule.pattern, with: rule[keyPath: template], options: .regularExpression)
        }
    }
}
