import Photos
import SwiftUI
import UniformTypeIdentifiers

struct ItemView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    let items: [LibraryItem]
    let trash: Bool
    let parentID: String?
    let changed: (String, JSON, String, [String: JSON]) -> Void
    @State private var selected: String
    @State private var detail: JSON = .null
    @State private var collections: [JSON] = []
    @State private var busy = false
    @State private var loading = false
    @State private var error: String?
    @State private var info = false
    @State private var tagPrompt = false
    @State private var tags = ""
    @State private var confirmTrash = false
    @State private var collectionPrompt = false
    @State private var showShare = false
    @State private var sharedFile: URL?
    @State private var series = false
    @State private var createdSeriesID: String?
    @State private var seriesChange: JSON?
    @State private var pickSeries = false

    init(items: [LibraryItem], initial: String, trash: Bool = false, parentID: String? = nil,
         changed: @escaping (String, JSON, String, [String: JSON]) -> Void = { _, _, _, _ in }) {
        self.items = items
        self.trash = trash
        self.parentID = parentID
        self.changed = changed
        _selected = State(initialValue: initial)
    }

    private var current: LibraryItem? { items.first { $0.id == selected } }
    private var actionID: String { parentID ?? selected }
    private func hasRole(_ name: String) -> Bool {
        collections.first { $0["system_role"].string == name }?["contains_item"].bool == true
    }

    var body: some View {
        TabView(selection: $selected) {
            ForEach(items) { item in
                Group {
                    if trash && item.isText {
                        ContentUnavailableView("Restore to read this text", systemImage: "doc.text")
                    } else if trash { RemoteImage(id: item.id, trash: true) }
                    else if item.isText { TextReader(id: parentID ?? item.id) }
                    else if item.isVideo { VideoPage(id: item.id, active: selected == item.id) }
                    else { RemoteImage(id: item.id, trash: trash, full: !trash) }
                }
                .tag(item.id)
                .accessibilityLabel(item.title)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .background(Color.black)
        .overlay(alignment: .top) {
            if loading { ProgressView().padding(12).background(.regularMaterial, in: Capsule()) }
            if let error {
                Button { Task { await load() } } label: { Label(error + " Tap to retry.", systemImage: "arrow.clockwise") }
                    .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .navigationTitle(current?.date ?? "Item")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Info", systemImage: "info.circle") { info = true }.disabled(loading || trash)
            }
            ToolbarItemGroup(placement: .bottomBar) {
                if busy { ProgressView() }
                if !trash {
                    Button("Favorite", systemImage: hasRole("favorites") ? "star.fill" : "star") {
                        Task { await role("favorites", add: !hasRole("favorites")) }
                    }
                    Spacer()
                    Button("Tags", systemImage: "tag") { tagPrompt = true }
                    Spacer()
                    Button("Archive", systemImage: hasRole("archive") ? "archivebox.fill" : "archivebox") {
                        Task { await role("archive", add: !hasRole("archive")) }
                    }
                    Spacer()
                    Menu {
                        Button("Add to collection", systemImage: "folder.badge.plus") { collectionPrompt = true }
                        if current?.isText != true {
                            Button("Share original", systemImage: "square.and.arrow.up") { Task { await download(save: false) } }
                            Button("Save to Photos", systemImage: "square.and.arrow.down") { Task { await download(save: true) } }
                        }
                        if current?.isText != true && current?.isVideo != true {
                            Button("Copy image", systemImage: "doc.on.doc") { Task { await copyImage() } }
                        }
                        if current?.isSeries == true {
                            Button("Manage series", systemImage: "square.stack") { series = true }
                        } else {
                            Button("Create series", systemImage: "square.stack.3d.up") {
                                Task {
                                    if await mutate("series-create", [:]) { series = true }
                                }
                            }
                            Button("Add to existing series") { pickSeries = true }
                        }
                        if app.configuration.developer {
                            Button("Mark NSFW") { Task { _ = await mutate("classify", ["nsfw": .bool(true)]) } }
                            Button("Mark safe") { Task { _ = await mutate("classify", ["nsfw": .bool(false)]) } }
                        }
                    } label: { Label("More", systemImage: "ellipsis.circle") }
                    Spacer()
                    Button("Trash", systemImage: "trash", role: .destructive) { confirmTrash = true }
                } else {
                    Button("Restore", systemImage: "arrow.uturn.backward") {
                        Task { if await mutate("trash-restore", [:]) { dismiss() } }
                    }
                }
            }
        }
        .disabled(busy)
        .task(id: selected) { await load() }
        .sheet(isPresented: $info) {
            NavigationStack {
                List {
                    Section("Item") {
                        Text(current?.name ?? "").textSelection(.enabled)
                        Text(detail["date"].string).foregroundStyle(.secondary)
                    }
                    Section("Tags") {
                        ForEach(detail["tags"].strings, id: \.self) { tag in
                            HStack {
                                Text(tag)
                                Spacer()
                                Button("Remove", systemImage: "minus.circle") {
                                    Task { _ = await mutate("tag-remove", ["tag_name": .string(tag)]) }
                                }.labelStyle(.iconOnly)
                            }
                        }
                    }
                    Section("Metadata") { Text(detail.pretty).font(.caption.monospaced()).textSelection(.enabled) }
                }
                .navigationTitle("Details")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { info = false } } }
            }
        }
        .sheet(isPresented: $series, onDismiss: {
            if let seriesChange {
                changed(actionID, seriesChange, "series-create", [:])
                dismiss()
            }
        }) {
            NavigationStack { SeriesView(id: createdSeriesID ?? actionID) }
        }
        .sheet(isPresented: $pickSeries, onDismiss: {
            if let seriesChange { changed(actionID, seriesChange, "series-add", [:]); dismiss() }
        }) {
            NavigationStack {
                SeriesPicker(itemID: actionID, kind: current?.isText == true ? "text" : "media") { result in
                    seriesChange = result
                    pickSeries = false
                }
            }
        }
        .sheet(isPresented: $showShare, onDismiss: clearShare) {
            if let sharedFile { ActivityShare(url: sharedFile) }
        }
        .confirmationDialog("Add to collection", isPresented: $collectionPrompt) {
            ForEach(collections, id: \.self) { collection in
                Button(collection["name"].string) {
                    Task { _ = await mutate("collection-change", [
                        "collection_id": collection["id"], "add": .bool(true), "local_role": collection["system_role"],
                    ]) }
                }
            }
        }
        .confirmationDialog("Move to Trash?", isPresented: $confirmTrash) {
            Button("Move to Trash", role: .destructive) {
                Task { if await mutate("item-trash", [:]) { dismiss() } }
            }
        } message: { Text("You can restore this item from Trash.") }
        .alert("Add tags", isPresented: $tagPrompt) {
            TextField("Comma-separated tags", text: $tags)
            Button("Cancel", role: .cancel) {}
            Button("Apply") { Task { _ = await mutate("tag", ["tag_name": .string(tags)]); tags = "" } }
        }
    }

    private func load() async {
        guard !trash else { return }
        loading = true
        error = nil
        let id = actionID
        defer { if id == actionID { loading = false } }
        do {
            let api = try app.api()
            let loaded = try await api.call("item", ["item_id": .string(id), "include_nsfw": .bool(app.nsfw)])
            guard loaded["found"].bool else { throw CanalaveError.rejected }
            let groups = try await api.call("collections", [
                "item_id": .string(id), "include_nsfw": .bool(app.nsfw),
                "item_kind": .string(current?.isText == true ? "text" : "media"),
            ])
            try Task.checkCancellation()
            if id == actionID { detail = loaded; collections = groups["collections"].array }
        } catch { if !Task.isCancelled && id == actionID { self.error = error.localizedDescription } }
    }

    private func mutate(_ operation: String, _ arguments: [String: JSON]) async -> Bool {
        guard !busy else { return false }
        busy = true
        defer { busy = false }
        do {
            var payload = arguments.filter { $0.key != "local_role" }
            payload[operation.hasPrefix("series-") && operation != "series-create" ? "series_id" : "item_id"] = .string(actionID)
            payload["include_nsfw"] = .bool(app.nsfw)
            if operation == "collection-change" { payload["item_kind"] = .string(current?.isText == true ? "text" : "media") }
            let result = try await app.api().call(operation, payload)
            guard result["found"].bool else { throw CanalaveError.rejected }
            if operation == "series-create" {
                createdSeriesID = result["series_id"].string
                seriesChange = result
            } else {
                changed(actionID, result, operation, arguments)
                if operation != "item-trash" && operation != "trash-restore" { await load() }
            }
            return true
        } catch { app.report(error); return false }
    }

    private func role(_ name: String, add: Bool) async {
        guard let collection = collections.first(where: { $0["system_role"].string == name }) else { return }
        _ = await mutate("collection-change", [
            "collection_id": collection["id"], "add": .bool(add), "local_role": .string(name),
        ])
    }

    private func download(save: Bool) async {
        guard !busy, let current else { return }
        busy = true
        defer { busy = false }
        do {
            let original = try await app.api().download(id: selected, nsfw: app.nsfw)
            let suffix = URL(fileURLWithPath: current.name).pathExtension
            let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(suffix.isEmpty ? "bin" : suffix)
            try FileManager.default.moveItem(at: original, to: destination)
            if save {
                defer { try? FileManager.default.removeItem(at: destination) }
                let permission = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                guard permission == .authorized || permission == .limited else { throw CanalaveError.configuration }
                try await PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCreationRequest.forAsset()
                    let options = PHAssetResourceCreationOptions()
                    options.originalFilename = current.name
                    request.addResource(with: current.isVideo ? .video : .photo, fileURL: destination, options: options)
                }
            } else { sharedFile = destination; showShare = true }
        } catch { app.report(error) }
    }

    private func copyImage() async {
        do {
            let image = try await PreviewCache.shared.image(api: app.api(), id: selected, nsfw: app.nsfw, trash: false, full: true)
            UIPasteboard.general.image = image
        } catch { app.report(error) }
    }

    private func clearShare() {
        if let sharedFile { try? FileManager.default.removeItem(at: sharedFile) }
        sharedFile = nil
    }
}

struct ActivityShare: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct TextReader: View {
    @EnvironmentObject private var app: AppModel
    let id: String
    @State private var page = 0
    @State private var pages = 1
    @State private var content = ""
    @State private var next: Int? = 0
    @State private var revision: Int?
    @State private var loading = false
    @State private var error: String?
    @State private var editing = false
    @State private var draft = ""
    @State private var editError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if pages > 1 {
                    HStack {
                        Button("Previous") { Task { await changePage(page - 1) } }.disabled(page == 0 || loading)
                        Spacer()
                        Menu("Page \(page + 1) of \(pages)") {
                            ForEach(0..<pages, id: \.self) { number in
                                Button("Page \(number + 1)") { Task { await changePage(number) } }
                            }
                        }.disabled(loading)
                        Spacer()
                        Button("Next") { Task { await changePage(page + 1) } }.disabled(page + 1 >= pages || loading)
                    }
                }
                Text(content).font(.body).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                if loading { ProgressView() }
                else if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("Retry") { Task { await load() } }
                } else if next != nil { Button("Load more") { Task { await load() } } }
                if !content.isEmpty { Button("Edit loaded text") { draft = content; editing = true } }
                if !content.isEmpty { ShareLink(item: content) { Label("Share loaded text", systemImage: "square.and.arrow.up") } }
            }.padding(24)
        }
        .background(Color(uiColor: .systemBackground))
        .task { if content.isEmpty { await load() } }
        .refreshable { await changePage(page) }
        .sheet(isPresented: $editing) {
            NavigationStack {
                TextEditor(text: $draft).padding()
                    .navigationTitle("Edit text")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = false } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") { Task { await save() } }.disabled(loading)
                        }
                        .alert("Unable to save text", isPresented: Binding(
                            get: { editError != nil }, set: { if !$0 { editError = nil } }
                        )) { Button("OK") { editError = nil } } message: { Text(editError ?? "") }
                    }
            }
        }
    }

    private func load() async {
        guard !loading, let offset = next else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            let result = try await app.api().call("text-read", [
                "item_id": .string(id), "page": .integer(page), "offset": .integer(offset), "include_nsfw": .bool(app.nsfw),
            ])
            guard result["found"].bool else { throw CanalaveError.rejected }
            if let revision, revision != result["revision"].int { throw CanalaveError.rejected }
            revision = result["revision"].int
            pages = max(1, result["pages"].int)
            content += result["content"].string
            next = result["next_offset"] == .null ? nil : result["next_offset"].int
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func save() async {
        guard let revision else { return }
        if draft == content { editing = false; return }
        loading = true
        defer { loading = false }
        do {
            let edit = TextEdit(before: content, after: draft)
            guard edit.replacement.utf8.count <= 256 * 1024 else { throw CanalaveError.editSize }
            let result = try await app.api().call("text-update", [
                "item_id": .string(id), "page": .integer(page), "text": .string(edit.replacement),
                "edit_start": .integer(edit.start), "edit_delete": .integer(edit.deleted),
                "revision": .integer(revision), "include_nsfw": .bool(app.nsfw),
            ])
            guard result["found"].bool else { throw CanalaveError.rejected }
            guard !result["conflict"].bool else { throw CanalaveError.conflict }
            editing = false
            content = ""
            next = 0
            self.revision = nil
        } catch { editError = error.localizedDescription }
        loading = false
        if !editing { await load() }
    }

    private func changePage(_ number: Int) async {
        guard !loading, number >= 0, number < pages else { return }
        page = number
        content = ""
        next = 0
        revision = nil
        await load()
    }
}

struct SeriesView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    let id: String
    @State private var data: JSON = .null
    @State private var pages: [JSON] = []
    @State private var dissolve = false
    @State private var loading = false

    var body: some View {
        List {
            if loading { ProgressView() }
            Section {
                if pages.contains(where: { $0["kind"].string == "text" }) {
                    NavigationLink("Read text pages") { TextReader(id: id) }
                }
                Button(data["complete"].bool ? "Reopen series" : "Mark complete") {
                    Task { await action("series-complete", ["complete": .bool(!data["complete"].bool)]) }
                }
                Button("Dissolve series", role: .destructive) { dissolve = true }
            }
            Section("Pages") {
                ForEach(pages, id: \.self) { page in
                    if page["kind"].string == "text" { Text(page["name"].string) }
                    else {
                        NavigationLink(page["name"].string) {
                            ItemView(items: pages.filter { $0["kind"].string != "text" }.map { LibraryItem(value: $0) },
                                     initial: page["id"].string, parentID: id)
                        }
                    }
                }
                .onMove { from, to in
                    pages.move(fromOffsets: from, toOffset: to)
                    Task { await action("series-reorder", ["item_ids": .strings(pages.map { $0["id"].string })]) }
                }
                .onDelete { indexes in
                    let removing = indexes.map { pages[$0]["id"].string }
                    Task { for item in removing { await action("series-remove", ["item_id": .string(item)]) } }
                }
            }
        }
        .navigationTitle("Series")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            ToolbarItem(placement: .topBarLeading) { EditButton() }
        }
        .confirmationDialog("Dissolve series? Pages remain in the library.", isPresented: $dissolve) {
            Button("Dissolve", role: .destructive) {
                Task { if await action("series-dissolve", ["confirmed": .bool(true)]) { dismiss() } }
            }
        }
        .task { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let result = try await app.api().call("series-get", ["series_id": .string(id), "include_nsfw": .bool(app.nsfw)])
            guard result["found"].bool else { throw CanalaveError.rejected }
            data = result
            pages = result["pages"].array
        } catch { app.report(error) }
    }
    @discardableResult private func action(_ operation: String, _ values: [String: JSON]) async -> Bool {
        do {
            let args = values.merging(["series_id": .string(id), "include_nsfw": .bool(app.nsfw)]) { _, new in new }
            let result = try await app.api().call(operation, args)
            guard result["found"].bool else { throw CanalaveError.rejected }
            if operation != "series-dissolve" { await load() }
            return true
        } catch { app.report(error); await load(); return false }
    }
}

struct SeriesPicker: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    let itemID: String
    let kind: String
    var added: (JSON) -> Void = { _ in }
    @State private var entries: [JSON] = []
    @State private var offset = 0
    @State private var more = true
    @State private var loading = false
    var body: some View {
        List {
            ForEach(entries, id: \.self) { entry in
                Button(entry["name"].string) {
                    Task {
                        do {
                            let result = try await app.api().call("series-add", [
                                "series_id": entry["id"], "item_id": .string(itemID), "include_nsfw": .bool(app.nsfw),
                            ])
                            guard result["found"].bool else { throw CanalaveError.rejected }
                            added(result)
                            dismiss()
                        } catch { app.report(error) }
                    }
                }
            }
            if loading { ProgressView() }
            else if more { Button("Load more") { Task { await load() } } }
        }
        .navigationTitle("Choose series")
        .task { await load() }
    }
    private func load() async {
        guard !loading, more else { return }
        loading = true
        defer { loading = false }
        do {
            let result = try await app.api().call("series-list", [
                "offset": .integer(offset), "include_nsfw": .bool(app.nsfw),
                "nsfw_only": .bool(app.nsfw), "item_kind": .string(kind == "media" ? "file" : kind),
            ])
            let incoming = result["items"].array
            entries.append(contentsOf: incoming)
            offset += incoming.count
            more = result["more"].bool
        } catch { app.report(error) }
    }
}
