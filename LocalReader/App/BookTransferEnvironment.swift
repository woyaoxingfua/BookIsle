import Foundation

extension AppEnvironment {
    private func checkOrdinaryLibrary() throws {
        guard !isPrivateMode, !isLibraryBusy, vaultSessionID == nil,
              database.databaseURL == paths.databaseURL(named: paths.activeDatabaseName()).standardizedFileURL
        else { throw BookTransferError.busy }
    }

    func exportSelection(_ choices: [BookTransferSelection]) async throws -> BookTransferOutput {
        try checkOrdinaryLibrary()
        isExporting = true
        defer { isExporting = false }
        let db = database, paths = paths
        return try await BookTransferService.export(choices, paths: paths, database: db)
    }

    func previewTransfer(_ url: URL) async throws -> BookTransferPreview {
        try checkOrdinaryLibrary()
        isImporting = true
        defer { isImporting = false }
        return try await BookTransferService.preview(url, paths: paths, database: database)
    }

    func applyTransfer(_ preview: BookTransferPreview, selected: Set<String>,
                       replaceProgress: Set<String>) async throws -> String {
        try checkOrdinaryLibrary()
        isImporting = true
        defer { isImporting = false }
        let summary = try await BookTransferService.apply(preview, selected: selected, replaceProgress: replaceProgress,
                                                         paths: paths, database: database)
        reloadAfterBookImport()
        annotationRevision += 1
        return summary
    }
}
