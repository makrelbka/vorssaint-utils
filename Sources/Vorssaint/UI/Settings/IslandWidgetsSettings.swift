// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct IslandWidgetsSettings: View {
    @ObservedObject private var store = IslandWidgetStore.shared
    @State private var managing = false
    @State private var adding = false
    @State private var failure: String?

    var body: some View {
        HStack(spacing: 10) {
            Button { managing = true } label: {
                Label("Manage Widgets…", systemImage: "square.grid.2x2")
            }
            if !store.errors.isEmpty {
                Button { managing = true } label: {
                    Label("Diagnostics (\(store.errors.count))", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }.buttonStyle(.plain)
            }
            Spacer()
            Menu {
                Button("HTML File or URL…") { adding = true }
                Button("Create from Template") {
                    do {
                        let example = try store.createExample()
                        let file = store.folder.appending(path: example.id).appending(path: "index.html")
                        NSWorkspace.shared.activateFileViewerSelecting([file])
                    } catch { failure = error.localizedDescription }
                }
            } label: {
                Label("Add Widget", systemImage: "plus")
            }.fixedSize()
            Button("Open Widgets Folder", systemImage: "folder") {
                do {
                    try FileManager.default.createDirectory(at: store.folder, withIntermediateDirectories: true)
                    if !NSWorkspace.shared.open(store.folder) { failure = "Could not open \(store.folder.path)." }
                } catch { failure = error.localizedDescription }
            }.labelStyle(.iconOnly).help("Open Widgets Folder")
            Button("Reload Widgets", systemImage: "arrow.clockwise") { store.reload() }
                .labelStyle(.iconOnly).help("Reload Widgets")
        }
        .sheet(isPresented: $managing) { IslandWidgetLibrary(store: store) }
        .sheet(isPresented: $adding) { IslandWidgetEditor(store: store) }
        .alert("Widget Error", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }
}

private struct IslandWidgetLibrary: View {
    @ObservedObject var store: IslandWidgetStore
    @Environment(\.dismiss) private var dismiss
    @State private var editing: IslandWidget?
    @State private var preview: IslandWidget?
    @State private var removing: IslandWidget?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Widgets").font(.headline)
            Text("Use the switches in Sections to show or hide widgets, including built-ins.")
                .font(.callout).foregroundStyle(.secondary)
            List {
                ForEach(store.errors.indices, id: \.self) { index in
                    Label(store.errors[index], systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).textSelection(.enabled)
                }
                ForEach(store.widgets) { widget in
                    HStack {
                        Label(widget.title, systemImage: widget.symbol).lineLimit(1)
                        Text(widget.isBundled ? "Built-in" : widget.id)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Preview") { preview = widget }
                        if !widget.isBundled {
                            Button("Edit…") { editing = widget }
                            Button("Remove…", role: .destructive) { removing = widget }
                        }
                    }.buttonStyle(.bordered).controlSize(.small).padding(.vertical, 3)
                }
            }
            if let failure { Text(failure).foregroundStyle(.red) }
            HStack {
                Button("Reload Widgets") { store.reload() }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 540, height: 360)
        .sheet(item: $editing) { IslandWidgetEditor(store: store, widget: $0) }
        .sheet(item: $preview) { widget in
            let size = CGSize(width: 420, height: CGFloat(widget.height))
            VStack(spacing: 14) {
                ScrollView {
                    IslandWidgetView(widget: widget, size: size)
                        .frame(width: size.width, height: size.height)
                }
                .frame(width: size.width, height: min(size.height, 480))
                .background(.black).clipShape(RoundedRectangle(cornerRadius: 16))
                HStack {
                    Label(widget.title, systemImage: widget.symbol).lineLimit(1)
                    Spacer()
                    Button("Done") { preview = nil }.keyboardShortcut(.defaultAction)
                }
            }.padding(16).frame(width: size.width + 32)
        }
        .alert("Remove Widget?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { widget in
            Button("Remove", role: .destructive) {
                do { try store.remove(widget); failure = nil }
                catch { failure = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: { widget in
            Text("Move “\(widget.title)” and its widget folder to Trash?")
        }
    }
}

private struct IslandWidgetEditor: View {
    let store: IslandWidgetStore
    private let original: IslandWidget?
    @Environment(\.dismiss) private var dismiss
    @State private var draft: IslandWidget
    @State private var local: Bool
    @State private var address: String
    @State private var source: URL?
    @State private var failure: String?

    init(store: IslandWidgetStore, widget: IslandWidget? = nil) {
        self.store = store
        original = widget
        _draft = State(initialValue: widget ?? IslandWidget(id: UUID().uuidString.lowercased(), title: "",
                                                          symbol: "globe", height: 320))
        _local = State(initialValue: widget?.url == nil)
        _address = State(initialValue: widget?.url ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(original == nil ? "Add Widget" : "Edit Widget").font(.headline)
            Form {
                TextField("Title", text: $draft.title)
                HStack {
                    TextField("SF Symbol", text: $draft.symbol)
                    Image(systemName: draft.symbol).frame(width: 20)
                }
                LabeledContent("Height") {
                    let range = IslandWidget.heightRange
                    Slider(value: Binding(get: { Double(draft.height) }, set: { draft.height = Int($0) }),
                           in: Double(range.lowerBound)...Double(range.upperBound), step: 1)
                    Text("\(draft.height) pt").monospacedDigit()
                }
                Picker("Source", selection: $local) {
                    Text("HTML File").tag(true)
                    Text("URL").tag(false)
                }.pickerStyle(.segmented)
                if local {
                    HStack {
                        Button("Choose File…", action: chooseFile)
                        Text(source?.lastPathComponent ?? original?.html ?? "No file selected")
                            .lineLimit(1).truncationMode(.middle)
                    }
                } else {
                    TextField("URL", text: $address, prompt: Text("https://"))
                }
            }
            Text(local ? "A copy of the HTML file is saved as index.html. Embed all assets in one file (up to 1 MiB)."
                       : "Use HTTPS, or HTTP on localhost for development.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let failure { Text(failure).foregroundStyle(.red) }
            HStack {
                if let original {
                    Button("Reveal in Finder") {
                        let folder = store.folder.appending(path: original.id)
                        NSWorkspace.shared.activateFileViewerSelecting([folder.appending(path: original.html ?? "widget.json")])
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction)
                    .disabled(draft.title.isEmpty || draft.symbol.isEmpty ||
                              (local ? source == nil && original?.html == nil : address.isEmpty))
            }
        }.padding(20).frame(width: 440)
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.html]
        guard panel.runModal() == .OK, let file = panel.url else { return }
        source = file
        if draft.title.isEmpty { draft.title = file.deletingPathExtension().lastPathComponent }
    }

    private func save() {
        draft.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.symbol = draft.symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.url = local ? nil : address.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.html = local ? "index.html" : nil
        do {
            try store.save(draft, importing: local ? source : nil)
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}
