import SwiftUI

struct ReviewView: View {
    @EnvironmentObject private var app: AppModel
    let mode: String
    @State private var item: JSON = .null
    @State private var entries: [JSON] = []
    @State private var excluded: Set<String> = []
    @State private var offset = 0
    @State private var more = true
    @State private var loading = false
    @State private var busy = false
    @State private var error: String?
    @State private var tags = ""
    @State private var name = ""
    @State private var tagPrompt = false
    @State private var facePrompt = false
    @State private var destructive: JSON?

    private var title: String {
        switch mode {
        case "pending": "Pending analysis"
        case "faces": "Face review"
        case "deletions": "Suggested deletions"
        default: "Tag review"
        }
    }

    var body: some View {
        List {
            if loading && item == .null && entries.isEmpty { ProgressView() }
            if let error { Text(error); Button("Retry") { Task { await load(reset: entries.isEmpty) } } }
            if mode == "tags" || mode == "faces" {
                if item["found"].bool { singleReview }
                else if !loading && error == nil { ContentUnavailableView("Review complete", systemImage: "checkmark.seal") }
            } else {
                ForEach(entries, id: \.self) { entry in
                    VStack(alignment: .leading, spacing: 10) {
                        RemoteImage(id: entry["id"].string).frame(height: 220).clipped()
                        Text(entry["name"].string).font(.headline)
                        NavigationLink("View item") {
                            let value = entry.object.merging(["kind": .string("file")]) { _, new in new }
                            ItemView(items: [LibraryItem(value: .object(value))], initial: entry["id"].string)
                        }
                        if mode == "deletions" {
                            Text(entry["reason"].string).foregroundStyle(.secondary)
                            HStack {
                                Button("Keep") { Task { await decide(entry, "keep") } }
                                Button("Archive") { Task { await decide(entry, "archive") } }
                                Button("Trash", role: .destructive) { destructive = entry }
                            }.buttonStyle(.bordered)
                        } else { Button("Move to Trash", role: .destructive) { destructive = entry } }
                    }.padding(.vertical, 8)
                }
                if loading { ProgressView() }
                else if more { Button("Load more") { Task { await load() } } }
                else if entries.isEmpty && error == nil {
                    ContentUnavailableView("Nothing to review", systemImage: "checkmark.seal")
                }
            }
        }
        .navigationTitle(title)
        .disabled(busy)
        .overlay { if busy { ProgressView().padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
        .refreshable { await load(reset: true) }
        .task { await load(reset: true) }
        .alert("Add tags", isPresented: $tagPrompt) {
            TextField("Comma-separated tags", text: $tags)
            Button("Cancel", role: .cancel) {}
            Button("Apply") { Task { await singleAction("tag", ["tag_name": .string(tags)]); tags = "" } }
        }
        .alert("Name or correct person", isPresented: $facePrompt) {
            TextField("Person name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Assign") { Task { await singleAction("face-assign", ["person_name": .string(name)], advance: true) } }
        }
        .confirmationDialog("Move this item to Trash?", isPresented: Binding(
            get: { destructive != nil }, set: { if !$0 { destructive = nil } }
        )) {
            Button("Move to Trash", role: .destructive) {
                guard let entry = destructive else { return }
                destructive = nil
                Task {
                    if mode == "deletions" { await decide(entry, "delete") }
                    else { await trashPending(entry) }
                }
            }
        }
    }

    @ViewBuilder private var singleReview: some View {
        Section {
            EncodedPreview(value: item["preview"].string)
            Text(item["name"].string).font(.headline)
            Text(item["classification"].string).foregroundStyle(.secondary)
            if item["kind"].string == "text" { Text(item["excerpt"].string).textSelection(.enabled) }
        }
        if mode == "faces" {
            Section("Person") {
                if !item["suggested"].string.isEmpty {
                    Button("Confirm \(item["suggested"].string)") {
                        Task { await singleAction("face-assign", ["person_name": item["suggested"]], advance: true) }
                    }
                }
                Button("Name or correct") { name = ""; facePrompt = true }
                Button("Skip") { Task { skip(); await load(reset: true) } }
            }
        } else {
            Section("Tags") {
                Text(item["tags"].strings.joined(separator: ", ")).textSelection(.enabled)
                Button("Add tags") { tagPrompt = true }
                Button("Confirm all tags") { Task { await singleAction("confirm-all", [:]) } }
                Button("Mark NSFW") { Task { await singleAction("classify", ["nsfw": .bool(true)], advance: true) } }
                Button("Mark safe") { Task { await singleAction("classify", ["nsfw": .bool(false)]) } }
            }
            Section("Suggestions") {
                ForEach(item["suggestions"].array, id: \.self) { suggestion in
                    Button("Accept \(suggestion["suggestion"].string)") {
                        Task { await singleAction("accept", ["review_id": suggestion["id"]]) }
                    }
                }
            }
            ForEach(item["tag_conflicts"].array, id: \.self) { conflict in
                Section("Resolve \(conflict["incoming"].string)") {
                    ForEach(conflict["candidates"].strings, id: \.self) { candidate in
                        Button(candidate) {
                            Task { await singleAction("tag-resolve", ["conflict_id": conflict["id"], "candidate_name": .string(candidate)]) }
                        }
                    }
                }
            }
            Section {
                Button("Finish review") {
                    Task { await singleAction("finish", ["review_ids": .array(item["suggestions"].array.map { $0["id"] })]) }
                }
                Button("Skip") { Task { skip(); await load(reset: true) } }
            }
        }
    }

    private func skip() {
        let id = mode == "faces" ? item["face_id"].string : item["item_id"].string
        if !id.isEmpty { excluded.insert(id) }
        item = .null
    }

    private func singleAction(_ operation: String, _ arguments: [String: JSON], advance: Bool = false) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let id = mode == "faces" ? item["face_id"].string : item["item_id"].string
            let args = arguments.merging([
                mode == "faces" ? "face_id" : "item_id": .string(id),
                "include_nsfw": .bool(app.nsfw),
            ]) { _, new in new }
            let result = try await app.api().call(operation, args)
            guard result["found"].bool else { throw CanalaveError.rejected }
            if advance || (operation == "finish" && !result["remaining_tags"].bool) { skip() }
            await load(reset: true)
        } catch { app.report(error) }
    }

    private func decide(_ entry: JSON, _ decision: String) async {
        busy = true
        defer { busy = false }
        do {
            let result = try await app.api().call("deletion-decide", [
                "item_id": entry["id"], "decision": .string(decision), "include_nsfw": .bool(app.nsfw),
            ])
            guard result["found"].bool else { throw CanalaveError.rejected }
            entries.removeAll { $0["id"] == entry["id"] }
            offset = max(0, offset - 1)
        } catch { app.report(error) }
    }

    private func trashPending(_ entry: JSON) async {
        busy = true
        defer { busy = false }
        do {
            let result = try await app.api().call("pending-trash", [
                "item_ids": .array([entry["id"]]), "include_nsfw": .bool(app.nsfw),
            ])
            guard result["moved"].int == 1 else { throw CanalaveError.rejected }
            entries.removeAll { $0["id"] == entry["id"] }
            offset = max(0, offset - 1)
        } catch { app.report(error) }
    }

    private func load(reset: Bool = false) async {
        guard !loading else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            var args: [String: JSON] = ["include_nsfw": .bool(app.nsfw)]
            let operation: String
            if mode == "tags" || mode == "faces" {
                operation = mode == "tags" ? "review" : "face"
                args["excluded"] = .strings(Array(excluded))
                if mode == "tags" && item["found"].bool { args["item_id"] = item["item_id"] }
                item = try await app.api().call(operation, args)
            } else {
                operation = mode == "pending" ? "pending-images" : "deletion-list"
                args["offset"] = .integer(reset ? 0 : offset)
                if mode == "pending" { args["nsfw_only"] = .bool(app.nsfw) }
                let result = try await app.api().call(operation, args)
                let incoming = result["items"].array
                if reset { entries = incoming; offset = incoming.count }
                else { entries += incoming; offset += incoming.count }
                more = result["more"].bool
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}
