import SwiftUI

struct TerminalScreen: View {
    let session: HostSession

    var body: some View {
        TerminalHost(session: session)
            .id(session.activeTerminalID ?? "none")        // a different terminal is a fresh view, bound from scratch
            .background(Color.black)
            .overlay(alignment: .top) { reconnectBanner }
            // The terminal is always black. With the system's light bar, the status bar text (time, battery) and the
            // title are dark on black and cannot be seen; the dark bar style keeps them white.
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { menu }
            }
    }

    @ViewBuilder
    private var reconnectBanner: some View {
        if session.phase != .connected {
            Label("Reconnecting…", systemImage: "arrow.triangle.2.circlepath")
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.thinMaterial, in: Capsule())
                .padding(.top, 8)
                .accessibilityIdentifier("reconnecting")
        }
    }

    private var menu: some View {
        Menu {
            Section("Terminals") {
                ForEach(session.terminals, id: \.id) { terminal in
                    Button { session.select(terminal.id) } label: {
                        if terminal.id == session.activeTerminalID { Label(terminal.name, systemImage: "checkmark") } else { Text(terminal.name) }
                    }
                }
            }
            Button { Task { await session.newTerminal() } } label: { Label("New terminal", systemImage: "plus") }
            Button(role: .destructive) { Task { await session.closeActiveTerminal() } } label: { Label("Close this terminal", systemImage: "xmark") }
        } label: {
            Image(systemName: "ellipsis.circle").accessibilityLabel("Terminals").accessibilityIdentifier("terminal-menu")
        }
    }
}
