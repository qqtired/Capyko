import Foundation

enum ClipType: String, CaseIterable, Codable, Sendable {
    case text, link, image, files, color, code

    static func named(_ keyword: String) -> ClipType? {
        switch keyword {
        case "изображение", "изображения", "картинка", "картинки", "image", "images": .image
        case "файл", "файлы", "file", "files": .files
        case "ссылка", "ссылки", "link", "links": .link
        case "текст", "text": .text
        case "цвет", "цвета", "color", "colors": .color
        case "код", "code": .code
        default: nil
        }
    }

    var label: String {
        switch self {
        case .text: tr("Текст", "Text")
        case .link: tr("Ссылка", "Link")
        case .image: tr("Изображение", "Image")
        case .files: tr("Файлы", "Files")
        case .color: tr("Цвет", "Color")
        case .code: tr("Код", "Code")
        }
    }
    var symbol: String {
        switch self {
        case .text: "text.alignleft"
        case .link: "link"
        case .image: "photo"
        case .files: "doc.on.doc"
        case .color: "paintpalette"
        case .code: "chevron.left.forwardslash.chevron.right"
        }
    }
}

/// Values for a single paste. An image has PNG data; file references are ordered POSIX paths.
struct ClipContent: Codable, Equatable, Sendable {
    var kind: ClipType
    var text: String = ""
    var rtf: Data? = nil
    var html: Data? = nil
    var png: Data? = nil
    var paths: [String] = []
    var isTemplate: Bool? = nil
}

struct ClipSource: Codable, Equatable, Sendable {
    var name: String
    var bundleID: String?
}

/// Lightweight metadata only. Resolve full content on demand.
struct Card: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var kind: ClipType
    var excerpt: String
    var title: String? = nil
    var source: ClipSource? = nil
    var date: Date = Date()
    var boards: Set<UUID> = []
    var favorite: Bool = false
    var starredIn: Set<UUID> = []
    var byteCount: Int = 0
    var fileCount: Int = 0
    var revision: Int = 0
    // Absent in older archives. Only board-only cards need to encode this flag.
    var boardOnly: Bool? = nil
    var isTemplate: Bool? = nil

    var onlyOnOneBoard: Bool { boardOnly == true && boards.count == 1 }

    func isFavorite(in board: UUID?) -> Bool {
        board.map(starredIn.contains) ?? favorite
    }
}

struct Board: Identifiable, Equatable, Codable, Sendable {
    var id: UUID = UUID()
    var name: String
    var color: String = "#168BFF"
    var emoji: String? = nil
}

struct ClipQuery: Equatable, Sendable {
    var board: UUID? = nil
    var search: String = ""
    var kind: ClipType? = nil
    var favoritesOnly: Bool = false
    var excludingFavorites: Bool = false
    var types: Set<ClipType> = []
    var boards: Set<UUID> = []
    var app: String? = nil
    var after: Date? = nil
    var before: Date? = nil
}
