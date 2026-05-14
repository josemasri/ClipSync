import AppKit
import SwiftUI
import Combine

@MainActor
final class MenuBarController {
    private let state: AppState
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private var cancellables: Set<AnyCancellable> = []

    init(state: AppState) {
        self.state = state
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        self.popover.behavior = .transient
        self.popover.contentViewController = NSHostingController(rootView: PairingView(state: state))

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "ClipSync")
            button.action = #selector(togglePopover)
            button.target = self
        }
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }
}

@MainActor
struct PairingView: View {
    @ObservedObject var state: AppState
    @State private var showQR = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("ClipSync").font(.headline)
            statusLine
            if let peer = state.peerName {
                Text("Peer: \(peer)").font(.subheadline)
            }
            Divider()
            if showQR, let url = state.pairingURL, let img = QRGenerator.image(from: url) {
                Image(nsImage: img)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 220, height: 220)
                Text(url.absoluteString)
                    .font(.system(size: 9, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(3)
            }
            HStack {
                Button(showQR ? "Hide QR" : "Show pairing QR") { showQR.toggle() }
                Spacer()
                Button("Reset pairing") {
                    state.resetPairing()
                    showQR = false
                }
            }
            Divider()
            Button("Quit") { NSApplication.shared.terminate(nil) }
        }
        .padding(16)
        .frame(width: 280)
    }

    private var statusLine: some View {
        let text: String
        switch state.status {
        case .starting: text = "Starting…"
        case .listening(let p): text = "Listening on :\(p)"
        case .connected(let peer): text = "Connected to \(peer)"
        case .error(let e): text = "Error: \(e)"
        }
        return Text(text).font(.subheadline).foregroundColor(.secondary)
    }
}
