import SwiftUI

/// One terminal pane on screen, with the reconnect banner and the menu that picks, adds and closes terminals.
struct TerminalScreen: View {
    let session: HostSession
    let pane: TerminalPane

    var body: some View {
        TerminalHost(pane: pane)
            .id(pane.terminalID ?? "none")        // a different terminal is a fresh view, bound from scratch
            .background(Color.black)
            .overlay(alignment: .top) { reconnectBanner }
            // The terminal is always black. With the system's light bar, the status bar text (time, battery) and the
            // title are dark on black and cannot be seen; the dark bar style keeps them white.
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { TerminalMenu(session: session, pane: pane) }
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
}

/// Pick which of the computer's terminals a pane shows, start a new one, or end this one. A terminal another pane shows
/// is listed but cannot be picked: two panes on one terminal would fight over its size.
struct TerminalMenu: View {
    let session: HostSession
    let pane: TerminalPane

    var body: some View {
        Menu {
            Section("Terminals") {
                ForEach(session.terminals, id: \.id) { terminal in
                    let elsewhere = session.panes.contains { $0 !== pane && $0.terminalID == terminal.id }
                    Button { session.select(terminal.id, in: pane) } label: {
                        if terminal.id == pane.terminalID { Label(terminal.name, systemImage: "checkmark") }
                        else if elsewhere { Label(terminal.name, systemImage: "rectangle.split.2x1") }
                        else { Text(terminal.name) }
                    }
                    .disabled(elsewhere)
                }
            }
            Button { Task { await session.newTerminal(in: pane) } } label: { Label("New terminal", systemImage: "plus") }
            Button(role: .destructive) { Task { await session.closeTerminal(in: pane) } } label: { Label("Close this terminal", systemImage: "xmark") }
        } label: {
            Image(systemName: "ellipsis.circle").accessibilityLabel("Terminals").accessibilityIdentifier("terminal-menu")
        }
    }
}
