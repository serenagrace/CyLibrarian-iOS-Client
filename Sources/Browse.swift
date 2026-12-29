import SwiftUI

@MainActor
final class BrowseModel: ObservableObject {
    @Published var filter: BrowseFilter
    @Published var items: [LibraryItem] = []
    @Published var years: [JSON] = []
    @Published var total = 0
    @Published var more = false
    @Published var loading = false
    @Published var busy = false
    @Published var error: String?
    @Published var selected: Set<String> = []
    private var nextOffset = 0
    private var generation = 0
    private var task: Task<Void, Never>?
    private var initialized = false
    private(set) var failedReset = false

    init(filter: BrowseFilter) { self.filter = filter }

    func load(api: ArchiveAPI, nsfw: Bool, reset: Bool = false, offset: Int? = nil) {
        if !reset && (loading || (initialized && !more)) { return }
        if reset {
            task?.cancel()
            generation += 1
            nextOffset = offset ?? 0
            selected.removeAll()
        }
        let revision = generation
        let start = nextOffset
        let arguments = filter.arguments(offset: start, nsfw: nsfw, timeline: reset || !initialized)
        let operation = filter.trash ? "trash" : "browse"
        loading = true
        error = nil
        task = Task {
            defer {
                if revision == generation { loading = false; task = nil }
            }
            do {
                let result = try await api.call(operation, arguments)
                try Task.checkCancellation()
                guard revision == generation else { return }
                let incoming = result["items"].array.map { LibraryItem(value: $0) }
                if reset { items = incoming }
                else {
                    let known = Set(items.map(\.id))
                    items.append(contentsOf: incoming.filter { !known.contains($0.id) })
                }
                nextOffset = start + incoming.count
                more = result["more"].bool
                total = result["total"].int
                if reset || !initialized { years = result["timeline"].array }
                initialized = true
            } catch {
                if revision == generation && !Task.isCancelled {
                    failedReset = reset
                    self.error = error.localizedDescription
                }
            }
        }
    }

    func remove(_ ids: Set<String>) {
        let removedItems = items.filter { ids.contains($0.id) }
        let removed = removedItems.count
        guard removed > 0 else { return }
        generation += 1
        task?.cancel()
        task = nil
        loading = false
        items.removeAll { ids.contains($0.id) }
        selected.subtract(ids)
        nextOffset = max(0, nextOffset - removed)
        total = max(0, total - removed)
        years = years.compactMap { year in
            let removed = removedItems.filter {
                ($0.value["date_source"].string == "capture" ? String($0.date.prefix(4)) : "No Date") == year["year"].string
            }.count
            let count = max(0, year["count"].int - removed)
            guard count > 0 else { return nil }
            var values = year.object
            values["count"] = .integer(count)
            return .object(values)
        }
    }

    func apply(id: String, result: JSON, operation: String, arguments: [String: JSON], nsfw: Bool) -> Bool {
        guard result["found"].bool else { return false }
        if ["item-trash", "trash-restore", "series-create", "series-add"].contains(operation) { return true }
        if operation == "tag" {
            let excluded = Set(filter.excludeTags.map { $0.lowercased() })
            if !excluded.isDisjoint(with: result["applied_tags"].strings.map { $0.lowercased() }) { return true }
            if !nsfw && result["marked_nsfw"].bool { return true }
        }
        if operation == "classify", let value = arguments["nsfw"]?.bool { return value != nsfw }
        if operation == "collection-change" {
            let collection = arguments["collection_id"]?.string
            let add = arguments["add"]?.bool ?? false
            if filter.collection == collection { return !add }
            if arguments["local_role"]?.string == "archive", filter.collection == nil { return add }
        }
        return false
    }

    deinit { task?.cancel() }
}

private struct CellFrames: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

struct BrowseView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var model: BrowseModel
    let title: String
    @Namespace private var transition
    @State private var visible: Set<String> = []
    @State private var frames: [String: CGRect] = [:]
    @State private var scrollY: CGFloat = 0
    @State private var position = ScrollPosition(edge: .top)
    @State private var anchor: (String, CGFloat)?
    @State private var showFilters = false
    @State private var tagPrompt = false
    @State private var tags = ""
    @State private var collectionPrompt = false
    @State private var collections: [JSON] = []
    @State private var confirmTrash = false
    @State private var purge = false
    @State private var rangeStart: Int?
    @State private var rangeSelection: Set<String> = []

    init(title: String = "Photos", filter: BrowseFilter = BrowseFilter()) {
        self.title = title
        _model = StateObject(wrappedValue: BrowseModel(filter: filter))
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: model.filter.kind == "text"
                ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 110), spacing: 3)], spacing: 3) {
                ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                    card(item, index: index)
                        .id(item.id)
                        .background(GeometryReader { proxy in
                            Color.clear.preference(key: CellFrames.self, value: [
                                item.id: proxy.frame(in: .named("browse-content")),
                            ])
                        })
                        .onScrollVisibilityChange(threshold: 0.01) { shown in
                            if shown { visible.insert(item.id) } else { visible.remove(item.id) }
                        }
                        .onAppear {
                            if index >= model.items.count - 8 { load() }
                        }
                }
                if model.loading {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 70).accessibilityLabel("Loading library")
                }
            }
            .scrollTargetLayout()
            .coordinateSpace(name: "browse-content")
            if let error = model.error {
                ContentUnavailableView {
                    Label("Could not load library", systemImage: "wifi.exclamationmark")
                } description: { Text(error) } actions: {
                    Button("Retry") { load(reset: model.failedReset || model.items.isEmpty) }.buttonStyle(.borderedProminent)
                }
            } else if model.items.isEmpty && !model.loading {
                ContentUnavailableView("No items", systemImage: "photo.on.rectangle",
                                       description: Text("Try a different search or filter, or pull down to refresh."))
                    .padding(.top, 80)
            }
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGFloat.self) {
            $0.contentOffset.y + $0.contentInsets.top
        } action: { _, value in scrollY = value }
        .onPreferenceChange(CellFrames.self) { value in
            frames = value
            if let saved = anchor, let frame = value[saved.0] {
                anchor = nil
                position.scrollTo(y: max(0, frame.minY - saved.1))
            }
        }
        .refreshable {
            load(reset: true)
            while model.loading && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
        }
        .searchable(text: $model.filter.query, prompt: "Tags, OCR, contributors, people")
        .onSubmit(of: .search) { load(reset: true) }
        .onChange(of: model.filter.query) { old, value in if value.isEmpty && !old.isEmpty { load(reset: true) } }
        .navigationTitle(model.selected.isEmpty ? title : "\(model.selected.count) selected")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top) {
            if let error = model.error, !model.items.isEmpty {
                HStack {
                    Label(error, systemImage: "wifi.exclamationmark").font(.caption).lineLimit(2)
                    Spacer()
                    Button("Retry") { load(reset: model.failedReset) }
                }.padding(10).background(.regularMaterial)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if !model.filter.trash {
                        Button("Filters", systemImage: "line.3.horizontal.decrease") { showFilters = true }
                    }
                    Button("Refresh", systemImage: "arrow.clockwise") { load(reset: true) }
                    Button("Select all loaded", systemImage: "checkmark.circle") { model.selected = Set(model.items.map(\.id)) }
                    if !model.selected.isEmpty { Button("Clear selection") { model.selected.removeAll() } }
                    if let collection = model.filter.collection, !model.selected.isEmpty {
                        Button("Remove from collection") {
                            Task { await mutate("collection-change", ["collection_id": .string(collection), "add": .bool(false)]) }
                        }
                    }
                    if model.filter.trash { Button("Empty Trash", role: .destructive) { purge = true } }
                    if !model.years.isEmpty {
                        Menu("Jump to year") {
                            ForEach(model.years, id: \.self) { year in
                                Button("\(year["year"].string) (\(year["count"].int))") {
                                    let prefix = model.years.prefix { $0 != year }
                                    load(reset: true, offset: prefix.reduce(0) { $0 + $1["count"].int })
                                    position.scrollTo(edge: .top)
                                }
                            }
                        }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("Browse options")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !model.selected.isEmpty {
                HStack {
                    if model.busy { ProgressView() }
                    if !model.filter.trash {
                        Button("Tag", systemImage: "tag") { tagPrompt = true }
                        Button("Collection", systemImage: "folder.badge.plus") { Task { await loadCollections() } }
                        Button(model.filter.collectionRole == "archive" ? "Unarchive" : "Archive", systemImage: "archivebox") {
                            Task { await archiveSelection() }
                        }
                    }
                    Button(model.filter.trash ? "Restore" : "Trash", systemImage: model.filter.trash ? "arrow.uturn.backward" : "trash") {
                        if model.filter.trash { Task { await mutate("trash-restore", [:]) } }
                        else { confirmTrash = true }
                    }
                }
                .font(.caption)
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .padding()
                .frame(maxWidth: .infinity)
                .background(.regularMaterial)
                .disabled(model.busy)
            }
        }
        .sheet(isPresented: $showFilters) {
            FilterSheet(filter: model.filter) { value in model.filter = value; load(reset: true) }
        }
        .confirmationDialog("Move selected items to Trash?", isPresented: $confirmTrash) {
            Button("Move to Trash", role: .destructive) { Task { await mutate("item-trash", [:]) } }
        } message: { Text("Items can be restored from Trash.") }
        .confirmationDialog("Permanently empty Trash?", isPresented: $purge) {
            Button("Queue permanent deletion", role: .destructive) {
                Task {
                    do {
                        _ = try await app.api().call("trash-queue-purge", [
                            "confirmed": .bool(true), "include_nsfw": .bool(app.nsfw), "nsfw_only": .bool(app.nsfw),
                        ])
                        app.error = "Permanent deletion queued. Refresh Trash to check progress."
                    } catch { app.report(error) }
                }
            }
        } message: { Text("This cannot be undone. The server deletes the matching Trash in the background, including both photo and text items.") }
        .confirmationDialog("Add to collection", isPresented: $collectionPrompt) {
            ForEach(collections, id: \.self) { collection in
                Button(collection["name"].string) {
                    Task { await mutate("collection-change", [
                        "collection_id": .string(collection["id"].string), "add": .bool(true),
                        "local_role": collection["system_role"],
                    ]) }
                }
            }
        }
        .alert("Add tags", isPresented: $tagPrompt) {
            TextField("Comma-separated tags", text: $tags)
            Button("Cancel", role: .cancel) {}
            Button("Apply") { Task { await mutate("tag", ["tag_name": .string(tags)]); tags = "" } }
        }
        .task {
            if model.items.isEmpty { load(reset: true) }
        }
    }

    @ViewBuilder private func card(_ item: LibraryItem, index: Int) -> some View {
        let tile = ZStack(alignment: .bottomLeading) {
            if item.isText {
                VStack(alignment: .leading, spacing: 8) {
                    Label(item.title, systemImage: item.isSeries ? "books.vertical" : "doc.text")
                        .font(.headline).lineLimit(2)
                    Text(item.value["author"].string).font(.subheadline).foregroundStyle(.secondary)
                }
                .padding().frame(maxWidth: .infinity, minHeight: 85, alignment: .leading)
                .background(Color.secondary.opacity(0.08))
            } else {
                RemoteImage(id: item.id, trash: model.filter.trash)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(alignment: .bottomTrailing) {
                        if item.isVideo || item.isSeries {
                            Image(systemName: item.isVideo ? "play.circle.fill" : "square.stack.fill")
                                .foregroundStyle(.white).shadow(radius: 3).padding(6)
                        }
                    }
            }
            if !model.selected.isEmpty {
                Image(systemName: model.selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(model.selected.contains(item.id) ? app.accent : .white)
                    .background(Circle().fill(.black.opacity(0.3))).padding(6)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: item.isText ? 12 : 4))
        .matchedTransitionSource(id: item.id, in: transition)
        .accessibilityLabel(item.isText ? item.title : "Photo \(index + 1), \(item.date)")
        .accessibilityIdentifier("item-\(item.id)")
        .onLongPressGesture {
            if model.selected.contains(item.id) { model.selected.remove(item.id) }
            else { model.selected.insert(item.id) }
        }
        if model.selected.isEmpty {
            NavigationLink {
                ItemView(items: model.items, initial: item.id, trash: model.filter.trash) { id, result, operation, arguments in
                    if model.apply(id: id, result: result, operation: operation, arguments: arguments, nsfw: app.nsfw) {
                        removeAnchored([id])
                    }
                }
                .navigationTransition(.zoom(sourceID: item.id, in: transition))
            } label: { tile }
            .buttonStyle(.plain)
        } else {
            tile
                .onTapGesture {
                    if model.selected.contains(item.id) { model.selected.remove(item.id) }
                    else { model.selected.insert(item.id) }
                }
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.35).sequenced(before:
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("browse-content"))
                ).onChanged { value in
                    if case let .second(true, drag?) = value {
                        if rangeStart == nil { rangeStart = index; rangeSelection = model.selected }
                        if let target = frames.first(where: { $0.value.contains(drag.location) })?.key,
                           let end = model.items.firstIndex(where: { $0.id == target }), let rangeStart {
                            model.selected = Selection.range(items: model.items.map(\.id), selection: rangeSelection,
                                                             from: rangeStart, to: end)
                        }
                    }
                }.onEnded { _ in rangeStart = nil })
        }
    }

    private func load(reset: Bool = false, offset: Int? = nil) {
        do { model.load(api: try app.api(), nsfw: app.nsfw, reset: reset, offset: offset) }
        catch { model.error = error.localizedDescription }
    }

    private func removeAnchored(_ ids: Set<String>, original: [String]? = nil,
                                oldFrames: [String: CGRect]? = nil, oldVisible: Set<String>? = nil,
                                oldY: CGFloat? = nil) {
        let frames = oldFrames ?? self.frames
        let saved = Selection.anchor(items: original ?? model.items.map(\.id), visible: oldVisible ?? visible, removing: ids)
        if let saved {
            anchor = (saved, (frames[saved]?.minY ?? (oldY ?? scrollY)) - (oldY ?? scrollY))
        }
        model.remove(ids)
        if let saved { position.scrollTo(id: saved, anchor: .top) }
        if model.items.isEmpty && model.more { load() }
    }

    private func loadCollections() async {
        do {
            let result = try await app.api().call("collections", [
                "include_nsfw": .bool(app.nsfw), "nsfw_only": .bool(app.nsfw), "item_kind": .string(model.filter.kind),
            ])
            collections = result["collections"].array
            collectionPrompt = true
        } catch { app.report(error) }
    }

    private func archiveSelection() async {
        do {
            let result = try await app.api().call("collections", ["item_kind": .string(model.filter.kind), "include_nsfw": .bool(app.nsfw)])
            guard let archive = result["collections"].array.first(where: { $0["system_role"].string == "archive" }) else {
                throw CanalaveError.rejected
            }
            await mutate("collection-change", [
                "collection_id": archive["id"], "add": .bool(model.filter.collectionRole != "archive"), "local_role": .string("archive"),
            ])
        } catch { app.report(error) }
    }

    private func mutate(_ operation: String, _ arguments: [String: JSON]) async {
        guard !model.busy else { return }
        model.busy = true
        defer { model.busy = false }
        let original = model.items.map(\.id), oldFrames = frames, oldVisible = visible, oldY = scrollY
        let selected = model.selected
        var displaced: Set<String> = [], completed: Set<String> = []
        do {
            let api = try app.api()
            for id in original where selected.contains(id) {
                var payload = arguments.filter { $0.key != "local_role" }
                payload["item_id"] = .string(id)
                payload["include_nsfw"] = .bool(app.nsfw)
                if operation == "collection-change" { payload["item_kind"] = .string(model.filter.kind) }
                let result = try await api.call(operation, payload)
                guard result["found"].bool else { throw CanalaveError.rejected }
                completed.insert(id)
                if model.apply(id: id, result: result, operation: operation, arguments: arguments, nsfw: app.nsfw) {
                    displaced.insert(id)
                }
            }
        } catch { app.report(error) }
        model.selected.subtract(completed)
        if !displaced.isEmpty {
            removeAnchored(displaced, original: original, oldFrames: oldFrames, oldVisible: oldVisible, oldY: oldY)
        }
    }
}

struct FilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var filter: BrowseFilter
    let apply: (BrowseFilter) -> Void
    @State private var contributors = ""
    @State private var include = ""
    @State private var exclude = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Matches") {
                    TextField("Contributors, comma separated; empty means all", text: $contributors)
                    TextField("Required tags, comma separated", text: $include)
                    TextField("Excluded tags, comma separated", text: $exclude)
                }
                Section("Capture date") {
                    TextField("From YYYY-MM-DD", text: $filter.dateFrom).keyboardType(.numbersAndPunctuation)
                    TextField("Through YYYY-MM-DD", text: $filter.dateTo).keyboardType(.numbersAndPunctuation)
                }
                Section {
                    Text("Search requires its first term. Other terms improve relevance; earlier terms carry more weight.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Browse filters")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        filter.contributors = split(contributors)
                        filter.includeTags = split(include)
                        filter.excludeTags = split(exclude)
                        apply(filter)
                        dismiss()
                    }
                }
            }
            .onAppear {
                contributors = filter.contributors.joined(separator: ", ")
                include = filter.includeTags.joined(separator: ", ")
                exclude = filter.excludeTags.joined(separator: ", ")
            }
        }
    }

    private func split(_ value: String) -> [String] {
        value.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}
