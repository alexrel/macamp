import Foundation

// What the user's listening leaves: places, speeds, bookmarks, history and reading time, one JSON file on this Mac

struct Place: Codable, Equatable {
    var file: String
    var position: Double
    var finished = false
    var date: Date
}

struct Mark: Codable, Equatable {
    var book: String
    var file: String
    var position: Double
    var date: Date
}

/// One stretch of listening; `file` and `position` are where it ended
struct Listen: Codable, Equatable {
    var date: Date
    var book: String
    var title: String
    var file: String
    var chapter: String
    var position: Double
    var seconds: Double
}

struct Saved: Codable, Equatable {
    var places: [String: Place] = [:]
    var speeds: [String: Double] = [:]
    var marks: [Mark] = []
    /// Newest first
    var history: [Listen] = []
    /// Seconds listened by day ("2026-12-29") and by book, in the clock's time whatever the speed
    var days: [String: Double] = [:]
    var totals: [String: Double] = [:]
    /// Books' names, for those no longer in the folder
    var titles: [String: String] = [:]
}

/// The books found last time in `folder` (the setting's text)
private struct Shelf: Codable {
    var folder: String
    var books: [Book]
}

struct Store {
    static let historyLimit = 100
    static let dayLimit = 366
    static let savedFile = "reading.json", booksFile = "books.json"

    var saved = Saved()
    var books: [Book] = []
    var booksFolder = ""
    let folder: URL?

    init(folder: URL?) {
        self.folder = folder
        guard let folder else { return }
        if let shelf = Self.read(Shelf.self, folder.appendingPathComponent(Self.booksFile)) {
            books = shelf.books
            booksFolder = shelf.folder
        }
        let file = folder.appendingPathComponent(Self.savedFile)
        if let saved = Self.read(Saved.self, file) {
            self.saved = saved
        } else if FileManager.default.fileExists(atPath: file.path) { // unreadable: kept beside, the next save must not overwrite it
            try? FileManager.default.moveItem(at: file, to: file.appendingPathExtension("bad-\(Int(Date().timeIntervalSince1970))"))
        }
    }

    private static func read<T: Decodable>(_ type: T.Type, _ file: URL) -> T? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private func write(_ value: some Encodable, _ name: String) -> Error? {
        guard let folder else { return nil }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: folder.appendingPathComponent(name), options: .atomic)
            return nil
        } catch { return error }
    }

    func save() -> Error? { write(saved, Self.savedFile) }
    func saveBooks() -> Error? { write(Shelf(folder: booksFolder, books: books), Self.booksFile) }

    static let dayFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        return format
    }()

    mutating func add(seconds: Double, book: Book, on date: Date) {
        saved.days[Self.dayFormat.string(from: date), default: 0] += seconds
        saved.totals[book.path, default: 0] += seconds
        saved.titles[book.path] = book.title
        if saved.days.count > Self.dayLimit, let oldest = saved.days.keys.min() { saved.days[oldest] = nil }
    }

    /// Seconds on each of the last seven days, today last
    func week(ending date: Date) -> [(day: Date, seconds: Double)] {
        (0..<7).reversed().map { back in
            let day = Calendar.current.date(byAdding: .day, value: -back, to: date) ?? date
            return (day, saved.days[Self.dayFormat.string(from: day)] ?? 0)
        }
    }
}
