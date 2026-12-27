import Foundation

struct StoredProgress: Codable {
    let locatorData: Data
    let progression: Double
    let updatedAt: Date
}

struct StoredBookmark: Codable {
    let id: String
    let bookId: String
    let locatorData: Data
    let title: String
    let excerpt: String
    let createdAt: Date
}

struct StoredHighlight: Codable {
    let id: String
    let bookId: String
    let locatorData: Data
    let quote: String
    let color: String
    let note: String
    let txtRangeStart: Int?
    let txtRangeEnd: Int?
    let pdfRectsData: Data?
    let style: String
    let pdfStartPage: Int?
    let pdfStartCharOffset: Int?
    let pdfEndPage: Int?
    let pdfEndCharOffset: Int?
    let pdfPageRectsData: Data?
    let createdAt: Date
    let updatedAt: Date
}

struct StoredSearchSegment: Codable {
    let segmentIndex: Int
    let title: String
    let text: String
    let locatorData: Data
}

struct BookBundle: Codable {
    let book: Book
    let chapters: [TXTChapter]
    let progress: StoredProgress?
    let bookmarks: [StoredBookmark]
    let highlights: [StoredHighlight]
    let segments: [StoredSearchSegment]
    var txtIndexData: Data?
    var tags: [String]? = nil
    var chapterRule: Data? = nil
    var indexEnabled: Bool? = nil
    var privateRules: [TXTRenderRule]? = nil
}
