import SwiftUI

struct DirectoryView: View {
    @EnvironmentObject private var app: AppModel
    let mode: String
    var kind = "media"
    @State private var entries: [JSON] = []
    @State private var offset = 0
    @State private var more = true
    @State private var loading = false
    @State private var error: String?
    @State private var create = false
    @State private var name = ""
    @State private var dissolving: JSON?

    var body: some View {
        List {
            ForEach(entries, id: \.self) { entry in
                let title = mode == "contributors" ? entry.string : entry["name"].string
                NavigationLink {
                    BrowseView(title: title, filter: filter(entry))
                } label: {
                    HStack {
                        Label(title, systemImage: mode == "collections" ? "folder" : mode == "tags" ? "tag" : "person")
                        Spacer()
                        if mode != "contributors" { Text("\(entry["item_count"].int)").foregroundStyle(.secondary) }
                    }
                }
                .contextMenu {
                    if mode == "collections" && entry["system_role"] == .null {
                        Button("Dissolve collection", role: .destructive) { dissolving = entry }
                    }
                }
            }
            if loading { ProgressView() }
            else if let error { Text(error); Button("Retry") { Task { await load(reset: entries.isEmpty) } } }
            else if more { Button("Load more") { Task { await load() } } }
            else if entries.isEmpty { ContentUnavailableView("No \(mode)", systemImage: "folder") }
        }
        .navigationTitle(mode.capitalized)
        .toolbar {
            if mode == "collections" {
                ToolbarItem(placement: .topBarTrailing) { Button("Create collection", systemImage: "plus") { create = true } }
            }
        }
        .refreshable { await load(reset: true) }
        .task { if entries.isEmpty { await load(reset: true) } }
        .alert("New collection", isPresented: $create) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                Task {
                    do {
                        _ = try await app.api().call("collection-create", ["name": .string(name), "item_kind": .string(kind)])
                        name = ""
                        await load(reset: true)
                    } catch { app.report(error) }
                }
            }
        }
        .confirmationDialog("Dissolve collection? Its items remain in the library.", isPresented: Binding(
            get: { dissolving != nil }, set: { if !$0 { dissolving = nil } }
        )) {
            Button("Dissolve", role: .destructive) {
                guard let collection = dissolving else { return }
                Task {
                    do {
                        _ = try await app.api().call("collection-dissolve", [
                            "collection_id": collection["id"], "confirmed": .bool(true), "item_kind": .string(kind),
                        ])
                        dissolving = nil
                        await load(reset: true)
                    } catch { app.report(error) }
                }
            }
        }
    }
    private func filter(_ entry: JSON) -> BrowseFilter {
        switch mode {
        case "collections": BrowseFilter(kind: kind, collection: entry["id"].string, collectionRole: entry["system_role"].string)
        case "contributors": BrowseFilter(kind: kind, contributors: [entry.string])
        default: BrowseFilter(kind: kind, tag: entry["name"].string)
        }
    }
    private func load(reset: Bool = false) async {
        guard !loading else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            var args: [String: JSON] = ["include_nsfw": .bool(app.nsfw), "nsfw_only": .bool(app.nsfw)]
            if mode == "tags" { args["offset"] = .integer(reset ? 0 : offset) }
            if mode == "collections" { args["item_kind"] = .string(kind) }
            let result = try await app.api().call(mode, args)
            let incoming = result[mode].array
            if reset { entries = incoming; offset = incoming.count }
            else { entries += incoming; offset += incoming.count }
            more = result["more"].bool
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

struct EncodedPreview: View {
    let value: String
    var body: some View {
        if let data = Data(base64Encoded: value), let image = UIImage(data: data) {
            Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 240)
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }
}

struct FacesView: View {
    @EnvironmentObject private var app: AppModel
    var personID: String?
    var mergeSource: String?
    @State private var faces: [JSON] = []
    @State private var offset = 0
    @State private var more = true
    @State private var loading = false
    @State private var error: String?
    @State private var name = ""
    @State private var naming: JSON?
    @State private var removing: JSON?
    @State private var merging: JSON?
    @State private var mergeSheet: String?
    @State private var query = ""
    @State private var status = ""

    var body: some View {
        List {
            Picker("Status", selection: $status) {
                Text("All").tag("")
                Text("Pending").tag("pending")
                Text("Automatic").tag("automatic")
                Text("Confirmed").tag("confirmed")
            }
            ForEach(faces, id: \.self) { face in
                VStack(alignment: .leading, spacing: 10) {
                    EncodedPreview(value: face["preview"].string)
                    Text(face["person_name"].string.isEmpty ? "Unnamed person" : face["person_name"].string).font(.headline)
                    if personID == nil && !face["person_id"].string.isEmpty {
                        Text("\(face["group_count"].int) faces").foregroundStyle(.secondary)
                        if let mergeSource {
                            if mergeSource != face["person_id"].string {
                                Button("Merge into this person") { merging = face }
                            }
                        } else {
                            NavigationLink("View photos") { FacesView(personID: face["person_id"].string) }
                            Button("Name or rename") { name = face["person_name"].string; naming = face }
                            Button("Merge into another person") { mergeSheet = face["person_id"].string }
                        }
                    } else {
                        NavigationLink("View photo") {
                            let id = face["id"].string.isEmpty ? face["item_id"].string : face["id"].string
                            let values = face.object.merging(["id": .string(id), "kind": .string("file")]) { _, new in new }
                            ItemView(items: [LibraryItem(value: .object(values))], initial: id)
                        }
                        Button("Assign person") { name = ""; naming = face }
                        Button("Remove face record", role: .destructive) { removing = face }
                    }
                }.padding(.vertical, 6)
            }
            if loading { ProgressView() }
            else if let error { Text(error); Button("Retry") { Task { await load(reset: faces.isEmpty) } } }
            else if more { Button("Load more") { Task { await load() } } }
            else if faces.isEmpty { ContentUnavailableView("No faces", systemImage: "person.crop.rectangle") }
        }
        .navigationTitle(mergeSource == nil ? "Faces" : "Choose person to keep")
        .searchable(text: $query, prompt: "Person or photo")
        .onSubmit(of: .search) { Task { await load(reset: true) } }
        .onChange(of: query) { old, value in
            if value.isEmpty && !old.isEmpty { Task { await load(reset: true) } }
        }
        .onChange(of: status) { _, _ in Task { await load(reset: true) } }
        .task { if faces.isEmpty { await load(reset: true) } }
        .refreshable { await load(reset: true) }
        .sheet(isPresented: Binding(get: { mergeSheet != nil }, set: { if !$0 { mergeSheet = nil } })) {
            if let mergeSheet { NavigationStack { FacesView(mergeSource: mergeSheet) } }
        }
        .alert(personID == nil ? "Name person throughout the archive" : "Assign person", isPresented: Binding(
            get: { naming != nil }, set: { if !$0 { naming = nil } }
        )) {
            TextField("Person name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                guard let face = naming else { return }
                Task {
                    if personID == nil && !face["person_id"].string.isEmpty {
                        await action("face-rename", ["person_id": face["person_id"], "person_name": .string(name)])
                    } else { await action("face-assign", ["face_id": face["face_id"], "person_name": .string(name)]) }
                    naming = nil
                }
            }
        } message: { Text("Renaming applies to all photos of this person, including hidden and trashed photos.") }
        .confirmationDialog("Merge these people across the entire archive, including hidden and trashed photos?",
                            isPresented: Binding(get: { merging != nil }, set: { if !$0 { merging = nil } })) {
            Button("Merge people", role: .destructive) {
                guard let target = merging, let mergeSource else { return }
                Task { await action("face-merge", ["source_id": .string(mergeSource), "target_id": target["person_id"]]); merging = nil }
            }
        }
        .confirmationDialog("Remove face record? The photo remains.", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        )) {
            Button("Remove face", role: .destructive) {
                guard let face = removing else { return }
                Task { await action("face-remove", ["face_id": face["face_id"]]); removing = nil }
            }
        }
    }
    private func action(_ operation: String, _ values: [String: JSON]) async {
        do {
            let result = try await app.api().call(operation, values.merging(["include_nsfw": .bool(app.nsfw)]) { _, new in new })
            if result["conflict"].bool { throw CanalaveError.rejected }
            guard result["found"].bool else { throw CanalaveError.rejected }
            await load(reset: true)
        } catch { app.report(error) }
    }
    private func load(reset: Bool = false) async {
        guard !loading else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            var values: [String: JSON] = [
                "include_nsfw": .bool(app.nsfw), "nsfw_only": .bool(app.nsfw), "offset": .integer(reset ? 0 : offset),
                "query": .string(query), "status": .string(status),
            ]
            if let personID { values["person_id"] = .string(personID) }
            let result = try await app.api().call(personID == nil ? "face-groups" : "face-gallery", values)
            let incoming = result["faces"].array
            if reset { faces = incoming; offset = incoming.count }
            else { faces += incoming; offset += incoming.count }
            more = result["more"].bool
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

