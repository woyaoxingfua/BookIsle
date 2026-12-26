import Foundation
import SwiftUI

struct BookIsleRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let state: String
    }

    let tag_name: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]

    static let page = URL(string: "https://github.com/woyaoxingfua/BookIsle/releases/latest")!
    static let endpoint = URL(string: "https://api.github.com/repos/woyaoxingfua/BookIsle/releases/latest")!

    // The public version restarted at 1.0. Build numbers remain monotonic.
    func availableVersion(installedBuild: Int) throws -> String? {
        guard !draft, !prerelease, installedBuild > 0,
              tag_name.wholeMatch(of: #/v[0-9]+\.[0-9]+(?:\.[0-9]+)?/#) != nil else {
            throw URLError(.cannotParseResponse)
        }
        let version = String(tag_name.dropFirst())
        let prefix = "BookIsle-\(version)-build"
        let suffix = "-unsigned.ipa"
        let builds = assets.compactMap { asset -> Int? in
            guard asset.state == "uploaded", asset.name.hasPrefix(prefix),
                  asset.name.hasSuffix(suffix) else { return nil }
            let digits = asset.name.dropFirst(prefix.count).dropLast(suffix.count)
            guard let number = Int(digits), number > 0, String(number) == digits else { return nil }
            return number
        }
        guard let build = builds.max() else { throw URLError(.cannotParseResponse) }
        return build > installedBuild ? "\(version)（\(build)）" : nil
    }

    static func check() async throws -> String? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let build = Int(raw) else { throw URLError(.cannotParseResponse) }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: endpoint)
        request.setValue("BookIsle-iOS", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Self.self, from: data).availableVersion(installedBuild: build)
    }
}

struct BookIsleUpdateRow: View {
    private enum Status {
        case idle, checking, current, available(String), failed
    }
    @State private var status: Status = .idle
    @State private var checking = false

    var body: some View {
        Button {
            guard !checking else { return }
            status = .checking
            checking = true
        } label: {
            HStack {
                Text(checking ? "正在检查…" : "检查更新")
                Spacer()
                if checking { ProgressView() }
            }
        }
        .disabled(checking)
        .accessibilityIdentifier("check-for-updates")
        .task(id: checking) {
            guard checking else { return }
            do {
                let available = try await BookIsleRelease.check()
                guard !Task.isCancelled else { return }
                status = available.map(Status.available) ?? .current
            } catch {
                guard !Task.isCancelled else { return }
                status = .failed
            }
            checking = false
        }
        .onDisappear {
            if checking { checking = false; status = .idle }
        }

        switch status {
        case .available(let version):
            Link("发现新版 \(version)，前往 GitHub 下载", destination: BookIsleRelease.page)
        case .current:
            Text("已是最新版本").foregroundStyle(.secondary)
        case .failed:
            Text("暂时无法检查更新，请稍后重试。").foregroundStyle(.secondary)
            Link("在 GitHub 查看发布页", destination: BookIsleRelease.page)
        case .idle, .checking:
            EmptyView()
        }
    }
}
