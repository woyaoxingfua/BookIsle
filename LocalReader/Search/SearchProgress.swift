import SwiftUI

struct SearchProgress: View {
    @ObservedObject var search: SearchCoordinator

    var body: some View {
        if let message = search.message {
            HStack {
                if search.running { ProgressView().controlSize(.small) }
                Text(message).font(.footnote).foregroundStyle(.secondary)
                Spacer()
                if search.running { Button("停止") { search.stop() } }
            }
        }
    }
}
