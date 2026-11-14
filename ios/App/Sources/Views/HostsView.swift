import SwiftUI

struct HostsView: View {
    @Environment(AppModel.self) private var app
    @State private var adding = false

    var body: some View {
        List {
            ForEach(app.profiles) { profile in
                Button { app.open(profile) } label: { HostRow(profile: profile) }
                    .tint(.primary)
                    .accessibilityIdentifier("host-row")
                    .swipeActions { Button("Delete", role: .destructive) { app.delete(profile) } }
            }
        }
        .overlay {
            if app.profiles.isEmpty {
                ContentUnavailableView {
                    Label("No computers yet", systemImage: "desktopcomputer")
                } description: {
                    Text("Add the computer you want to control.")
                } actions: {
                    Button("Add computer") { adding = true }.buttonStyle(.borderedProminent)
                }
            }
        }
        .navigationTitle("Computers")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add computer")
                    .accessibilityIdentifier("add-computer")
            }
        }
        .sheet(isPresented: $adding) { AddHostView() }
    }
}

private struct HostRow: View {
    let profile: HostProfile

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "desktopcomputer").font(.title2).frame(width: 32).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name).font(.headline)
                Text(profile.serverURL.absoluteString).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if !profile.isPinned {
                    Label("Key sent without extra encryption", systemImage: "exclamationmark.triangle")
                        .font(.caption2).foregroundStyle(.orange)
                }
            }
            Spacer()
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }
}
