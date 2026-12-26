import SwiftUI
import UIKit
import XCTest
@testable import LocalReader

final class ShelfAppearanceTests: XCTestCase {
    func testLargerTextTemporarilyReducesColumnsWithoutChangingPreference() {
        for mode in [ShelfMode.grid, .wall] {
            var prefs = ShelfAppearance()
            prefs.mode = mode
            prefs.style.columns = 4
            let usable: CGFloat = 375 - 2 * 18
            let cases: [(DynamicTypeSize, Int)] = [
                (.large, 4), (.xxLarge, 3), (.accessibility1, 2), (.accessibility3, 1), (.large, 4)
            ]
            for (size, expected) in cases {
                let actual = prefs.style.columnCount(mode: mode, usableWidth: usable, type: size)
                XCTAssertEqual(actual, expected, "\(mode), \(size)")
                XCTAssertEqual(ShelfAppearance.decode(prefs.data).style.columns, 4)
            }
            // Three 74 pt covers + two gaps need 246 pt in grid and 240 pt on the wall.
            XCTAssertEqual(prefs.style.columnCount(mode: mode, usableWidth: 240, type: .large), mode == .grid ? 2 : 3)
            XCTAssertEqual(prefs.style.columnCount(mode: mode, usableWidth: 246, type: .large), 3)
            XCTAssertEqual(prefs.style.columnCount(mode: mode, usableWidth: 394, type: .large), 4)
        }
    }

    func testAutomaticDensityAndSingleColumnModesRespectAvailableWidth() {
        let defaults = ShelfAppearance()
        XCTAssertEqual(defaults.mode, .grid)
        XCTAssertEqual(defaults.style.columns, 0)
        for mode in ShelfMode.allCases {
            var prefs = defaults
            prefs.mode = mode
            let style = prefs.style
            let expected = mode == .grid ? 2 : (mode == .wall ? 3 : 1)
            XCTAssertEqual(style.columnCount(mode: mode, usableWidth: 339, type: .large), expected)
            XCTAssertEqual(style.columnCount(mode: mode, usableWidth: 1024, type: .large), mode.usesColumns ? 4 : 1)
            for requested in [0, 2, 3, 4] {
                prefs.style.columns = requested
                for width in [CGFloat(-12), 0, 32, 280, 339, 394, 1024] {
                    let count = prefs.style.columnCount(mode: mode, usableWidth: width, type: .large)
                    XCTAssertGreaterThanOrEqual(count, 1)
                    if !mode.usesColumns || width < 74 {
                        XCTAssertEqual(count, 1)
                    } else {
                        XCTAssertLessThanOrEqual(count, requested == 0 ? 4 : requested)
                    }
                }
            }
        }
    }

    func testEachLayoutPersistsOnlyItsOwnDisplaySettings() throws {
        var prefs = ShelfAppearance()
        prefs.style.columns = 3
        prefs.style.showAuthor = false
        prefs.style.progress = .number
        let grid = prefs.style
        prefs.mode = .wall
        XCTAssertFalse(prefs.style.showTitle)
        XCTAssertEqual(prefs.style.progress, .bar)
        prefs.style.columns = 4
        prefs.style.spine = false
        prefs.style.compact = true
        let wall = prefs.style
        prefs.mode = .list
        XCTAssertTrue(prefs.style.showAuthor)
        prefs.style.showFormat = false
        prefs.style.progress = .hidden
        let list = prefs.style
        prefs.mode = .minimal
        XCTAssertEqual(prefs.style.progress, .number)
        prefs.style.compact = true
        let minimal = prefs.style

        var restored = ShelfAppearance.decode(prefs.data)
        XCTAssertEqual(restored.mode, .minimal)
        let cases: [(ShelfMode, ShelfStyle)] = [(.grid, grid), (.wall, wall), (.list, list), (.minimal, minimal)]
        for (mode, style) in cases {
            restored.mode = mode
            XCTAssertEqual(restored.style, style, mode.rawValue)
        }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: prefs.data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["mode", "showContinueReadingCard", "styles"])
        let styles = try XCTUnwrap(json["styles"] as? [String: [String: Any]])
        XCTAssertEqual(Set(styles.keys), Set(ShelfMode.allCases.map(\.rawValue)))
        for fields in styles.values {
            XCTAssertEqual(Set(fields.keys), [
                "columns", "showTitle", "showAuthor", "showFormat", "spine", "compact", "progress"
            ])
        }
    }

    func testDamagedPreferencesAndUnknownModesFallBackToDefaults() throws {
        let defaults = ShelfAppearance()
        for input in ["", "{", "[]", #"{"mode":"poster","styles":{}}"#] {
            XCTAssertEqual(ShelfAppearance.decode(Data(input.utf8)), defaults)
        }
        var bad = defaults
        bad.mode = .wall
        for invalid in [-1, 1, 5, 100] {
            bad.style.columns = invalid
            XCTAssertEqual(ShelfAppearance.decode(bad.data), defaults)
        }
        bad.style.columns = 2
        let style = try JSONSerialization.jsonObject(with: JSONEncoder().encode(bad.style))
        let unknownKey = try JSONSerialization.data(withJSONObject: [
            "mode": "wall", "styles": ["unknown": style]
        ])
        XCTAssertEqual(ShelfAppearance.decode(unknownKey), defaults)
    }

    @MainActor
    func testBookCardsFitEveryShelfModeAndKeepGridRowsAligned() {
        let books = [
            example(title: "山外", author: "", format: .txt, progress: 0),
            example(title: "很长的书名" + String(repeating: "LongSuffix_123", count: 8),
                    author: String(repeating: "LongAuthorName", count: 6), format: .epub, progress: 0.99)
        ]
        for screen in [CGFloat(375), 390, 430] {
            let usable = screen - 2 * 18
            for type in [DynamicTypeSize.large, .accessibility1] {
                for mode in ShelfMode.allCases {
                    for requested in (mode.usesColumns ? [0, 2, 3, 4] : [0]) {
                        var prefs = ShelfAppearance()
                        prefs.mode = mode
                        prefs.style.columns = requested
                        let style = prefs.style
                        let columns = style.columnCount(mode: mode, usableWidth: usable, type: type)
                        let gapWidth = style.gap(mode) * CGFloat(columns - 1)
                        let cell = (usable - gapWidth) / CGFloat(columns)
                        let context = "\(screen)pt, \(type), \(mode), \(requested) → \(columns)"
                        let sizes = books.map { book in
                            measuredCard(book, prefs: prefs, width: cell, type: type)
                        }
                        for size in sizes {
                            XCTAssertGreaterThan(size.width, 0, context)
                            XCTAssertLessThanOrEqual(size.width, cell + 0.5, context)
                            XCTAssertGreaterThan(size.height, 0, context)
                            XCTAssertLessThan(size.height, 1600, context)
                            switch mode {
                            case .grid:
                                XCTAssertGreaterThan(size.height, cell * 1.5, context)
                            case .wall:
                                XCTAssertEqual(size.height, cell * 1.5, accuracy: 1, context)
                            case .list, .minimal:
                                XCTAssertLessThan(size.height, cell * 1.5, context)
                            }
                        }
                        if mode.usesColumns {
                            XCTAssertEqual(sizes[0].height, sizes[1].height, accuracy: 1, context)
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testCompactCardsFitWithSelectionAndHiddenMetadata() {
        let book = example(title: String(repeating: "中英Mixed📚", count: 24),
                           author: "作者", format: .pdf, progress: 1)
        for mode in ShelfMode.allCases {
            var prefs = ShelfAppearance()
            prefs.mode = mode
            prefs.style.columns = mode.usesColumns ? 4 : 0
            prefs.style.compact = true
            prefs.style.showAuthor = false
            prefs.style.showFormat = false
            prefs.style.spine = false
            prefs.style.progress = .hidden
            if mode == .grid { prefs.style.showTitle = false }
            for type in [DynamicTypeSize.large, .accessibility3] {
                let count = prefs.style.columnCount(mode: mode, usableWidth: 339, type: type)
                let width = (339 - CGFloat(count - 1) * prefs.style.gap(mode)) / CGFloat(count)
                let size = measuredCard(book, prefs: prefs, width: width, type: type, selecting: true)
                XCTAssertLessThanOrEqual(size.width, width + 0.5, "\(mode), \(type)")
                XCTAssertGreaterThan(size.height, 0, "\(mode), \(type)")
                XCTAssertLessThan(size.height, 1600, "\(mode), \(type)")
            }
        }
    }

    private func example(title: String, author: String, format: BookFormat, progress: Double) -> Book {
        Book(id: format.rawValue, title: title, author: author, format: format,
             fileHash: format.rawValue, fileName: "fixture.\(format.rawValue)", fileSize: 40,
             coverPath: nil, addedAt: Date(timeIntervalSince1970: 0), lastOpenedAt: nil, progression: progress)
    }

    @MainActor
    private func measuredCard(
        _ book: Book, prefs: ShelfAppearance, width: CGFloat, type: DynamicTypeSize, selecting: Bool = false
    ) -> CGSize {
        autoreleasepool {
            var card = BookCardView(book: book, coverURL: nil, onOpen: {}, onInfo: {}, onDelete: {}, appearance: prefs)
            card.isSelecting = selecting
            card.isSelected = selecting
            // A fixed outer frame would report the requested width even if the actual card overflowed.
            let host = UIHostingController(
                rootView: card.dynamicTypeSize(type).environment(\.colorScheme, selecting ? .dark : .light)
            )
            return host.sizeThatFits(in: CGSize(width: width, height: 1600))
        }
    }
}
