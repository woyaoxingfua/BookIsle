import Foundation
import ReadiumZIPFoundation
import XCTest
@testable import LocalReader

final class BookTransferArchiveTests: XCTestCase {
    private let fm = FileManager.default

    private func temporaryDirectory() throws -> URL {
        let url = fm.temporaryDirectory.appendingPathComponent("Transfer-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func makeArchive(in folder: URL, paths: [String]) async throws -> URL {
        let output = folder.appendingPathComponent("\(UUID()).lrbook")
        let archive = try await Archive(url: output, accessMode: .create)
        for (index, path) in paths.enumerated() {
            let source = folder.appendingPathComponent(UUID().uuidString)
            try Data("test-payload-\(index)".utf8).write(to: source)
            try await archive.addEntry(with: path, fileURL: source, compressionMethod: .none)
        }
        return output
    }

    private func expectRejected(_ url: URL, destination: URL) async {
        do {
            _ = try await BookTransferArchive.unpack(url, into: destination)
            XCTFail("无效存档不应解包成功")
        } catch {
            XCTAssertTrue(error is BookTransferArchive.Failure)
            XCTAssertFalse(error.localizedDescription.contains(url.lastPathComponent))
            XCTAssertFalse(error.localizedDescription.contains("private-title"))
        }
    }

    func testChunkBudgetRejectsExcessBeforeWriteAndRejectsShortOutput() async throws {
        let file = try temporaryDirectory().appendingPathComponent("payload")
        let sink = try BookTransferArchive.Sink(url: file, size: 4)
        try await sink.consume(Data([1, 2]))
        do {
            try await sink.consume(Data([3, 4, 5]))
            XCTFail("超额分块不应落盘")
        } catch BookTransferArchive.Failure.limit {}
        do {
            try await sink.finish()
            XCTFail("未达到声明长度也应失败")
        } catch BookTransferArchive.Failure.checksum {}
        XCTAssertEqual(try Data(contentsOf: file), Data([1, 2]))
    }

    func testRoundTripRootAndNestedFilesIncludingMultiChunkData() async throws {
        let directory = try temporaryDirectory()
        let input = directory.appendingPathComponent("input")
        let payload = "books/\(UUID().uuidString.lowercased())/"
        let data = [
            "manifest.json": Data(#"{"version":1}"#.utf8),
            payload + "original.txt": Data(String(repeating: "沿岸的灯火渐次亮起。\n", count: 40000).utf8),
            payload + "附注.json": Data(#"{"notes":[]}"#.utf8)
        ]
        try fm.createDirectory(at: input.appendingPathComponent(payload), withIntermediateDirectories: true)
        for (path, bytes) in data {
            try bytes.write(to: input.appendingPathComponent(path))
        }
        let output = directory.appendingPathComponent("books.lrbook")
        try await BookTransferArchive.pack(directory: input, to: output)
        let unpacked = directory.appendingPathComponent("unpacked", isDirectory: true)
        let paths = try await BookTransferArchive.unpack(output, into: unpacked)
        XCTAssertEqual(paths, data.keys.sorted())
        for (path, bytes) in data {
            XCTAssertEqual(try Data(contentsOf: unpacked.appendingPathComponent(path)), bytes)
        }
    }

    func testNoOverwritingArchiveOrDestination() async throws {
        let directory = try temporaryDirectory()
        let output = try await makeArchive(in: directory, paths: ["manifest.json"])
        let original = try Data(contentsOf: output)
        let existing = directory.appendingPathComponent("existing")
        try fm.createDirectory(at: existing, withIntermediateDirectories: false)
        await expectRejected(output, destination: existing)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: existing.path).isEmpty)
        let keep = existing.appendingPathComponent("manifest.json")
        let contents = Data("unchanged".utf8)
        try contents.write(to: keep)
        await expectRejected(output, destination: existing)
        do {
            try await BookTransferArchive.pack(directory: existing, to: output)
            XCTFail("不应覆盖已有存档")
        } catch {
            XCTAssertTrue(error is BookTransferArchive.Failure)
        }
        XCTAssertEqual(try Data(contentsOf: keep), contents)
        XCTAssertEqual(try Data(contentsOf: output), original)
    }

    func testRejectsInvalidPathsDuplicatesAndFileDirectoryConflicts() async throws {
        let directory = try temporaryDirectory()
        let target = directory.appendingPathComponent("unpacked")
        for paths in [
            ["../private-title.txt"], ["/private-title.txt"], ["books\\private-title.txt"],
            ["books/./private-title.txt"], ["books//private-title.txt"], ["C:/private-title.txt"],
            ["manifest.json", "manifest.json"], ["manifest.json", "MANIFEST.JSON"],
            ["books", "books/private-title.txt"], ["books/private-title.txt", "books"]
        ] {
            let archive = try await makeArchive(in: directory, paths: paths)
            await expectRejected(archive, destination: target)
            XCTAssertFalse(fm.fileExists(atPath: target.path))
        }
        XCTAssertFalse(fm.fileExists(atPath: directory.appendingPathComponent("private-title.txt").path))
    }

    func testCRCFailureRemovesAllPartiallyExtractedFiles() async throws {
        let directory = try temporaryDirectory()
        let output = try await makeArchive(in: directory, paths: ["manifest.json", "books/a/original.txt"])
        var bytes = try Data(contentsOf: output)
        let range = try XCTUnwrap(bytes.range(of: Data("test-payload-1".utf8)))
        bytes[range.lowerBound] ^= 1
        try bytes.write(to: output)
        let target = directory.appendingPathComponent("new")
        await expectRejected(output, destination: target)
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        XCTAssertEqual(try Data(contentsOf: output), bytes)
    }

    func testRejectsLinksInSourceAndArchive() async throws {
        let directory = try temporaryDirectory()
        let input = directory.appendingPathComponent("input")
        try fm.createDirectory(at: input, withIntermediateDirectories: false)
        let outside = directory.appendingPathComponent("outside.txt")
        let bytes = Data("private-title".utf8)
        try bytes.write(to: outside)
        let link = input.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        try bytes.write(to: input.appendingPathComponent("manifest.json"))
        let output = directory.appendingPathComponent("pack.lrbook")
        do {
            try await BookTransferArchive.pack(directory: input, to: output)
            XCTFail("不能把符号链接当成普通文件")
        } catch {
            XCTAssertTrue(error is BookTransferArchive.Failure)
        }
        XCTAssertFalse(fm.fileExists(atPath: output.path))
        let archive = try await Archive(url: output, accessMode: .create)
        try await archive.addEntry(with: "books/link", fileURL: link, compressionMethod: .none)
        let destination = directory.appendingPathComponent("unpacked")
        await expectRejected(output, destination: destination)
        XCTAssertFalse(fm.fileExists(atPath: destination.path))
        XCTAssertEqual(try Data(contentsOf: outside), bytes)
    }

    func testSizeAndCountLimitsAreInclusiveWithoutAllocatingLargeFiles() throws {
        var count = BookTransferArchive.Budget()
        for _ in 0..<BatchImportService.maxArchiveEntries { try count.add(size: 1) }
        XCTAssertThrowsError(try count.add(size: 1))
        var size = BookTransferArchive.Budget()
        let perFile = UInt64(BatchImportService.maxBookFileSize)
        XCTAssertThrowsError(try size.add(size: perFile + 1))
        for _ in 0..<(BatchImportService.maxArchiveUncompressedBytes / perFile) {
            try size.add(size: perFile)
        }
        XCTAssertThrowsError(try size.add(size: 1))
        XCTAssertThrowsError(try size.add(size: .max))
    }
}
