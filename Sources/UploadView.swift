import CoreTransferable
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct PickedMedia: Transferable {
    let url: URL
    let name: String
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .data) { item in SentTransferredFile(item.url) } importing: { received in
            let name = received.file.lastPathComponent
            let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.copyItem(at: received.file, to: destination)
            return PickedMedia(url: destination, name: name)
        }
    }
}

struct UploadView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var picked: [PhotosPickerItem] = []
    @State private var files = false
    @State private var url = ""
    @State private var busy = false
    @State private var progress = ""
    @State private var work: Task<Void, Never>?
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Form {
                Section("Photos and videos") {
                    PhotosPicker(selection: $picked, maxSelectionCount: 100, matching: .any(of: [.images, .videos]),
                                 preferredItemEncoding: .current) {
                        Label("Select photos or videos", systemImage: "photo.badge.plus")
                    }.disabled(busy)
                    Button("Choose files", systemImage: "folder") { files = true }.disabled(busy)
                    Text("Manual uploads start immediately, even when automatic backup is paused.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("URL") {
                    TextField("https://example.com/item", text: $url)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Submit URL") { work = Task { await submitURL() } }.disabled(busy || url.isEmpty)
                }
                if busy { ProgressView() }
                if !progress.isEmpty { Text(progress).accessibilityIdentifier("upload-progress") }
            }
            .navigationTitle("Upload")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(busy ? "Cancel" : "Done") { work?.cancel(); dismiss() } } }
            .interactiveDismissDisabled(busy)
            .onChange(of: picked) { _, value in
                guard !value.isEmpty else { return }
                work = Task {
                    busy = true
                    defer { busy = false; picked = [] }
                    for (index, item) in value.enumerated() {
                        do {
                            try Task.checkCancellation()
                            guard let media = try await item.loadTransferable(type: PickedMedia.self) else { throw CanalaveError.response }
                            defer { try? FileManager.default.removeItem(at: media.url) }
                            progress = "Uploading \(index + 1) of \(value.count)"
                            try await upload(media.url, name: media.name)
                        } catch {
                            if !(error is CancellationError) { self.error = error.localizedDescription }
                            return
                        }
                    }
                    progress = "\(value.count) uploads accepted."
                }
            }
            .fileImporter(isPresented: $files, allowedContentTypes: [.image, .movie], allowsMultipleSelection: true) { result in
                work = Task {
                    busy = true
                    defer { busy = false }
                    do {
                        let urls = try result.get()
                        for (index, file) in urls.enumerated() {
                            try Task.checkCancellation()
                            let access = file.startAccessingSecurityScopedResource()
                            defer { if access { file.stopAccessingSecurityScopedResource() } }
                            progress = "Uploading \(index + 1) of \(urls.count)"
                            try await upload(file, name: file.lastPathComponent)
                        }
                        progress = "Uploads accepted."
                    } catch { if !(error is CancellationError) { self.error = error.localizedDescription } }
                }
            }
            .alert("Upload failed", isPresented: Binding(
                get: { error != nil }, set: { if !$0 { error = nil } }
            )) { Button("OK") { error = nil } } message: { Text(error ?? "") }
            .onDisappear { work?.cancel() }
        }
    }

    private func upload(_ file: URL, name: String) async throws {
        guard FileDigest.validName(name), !app.configuration.contributor.isEmpty else { throw CanalaveError.configuration }
        let hashing = Task.detached { try FileDigest.sha256(file) }
        let digest = try await withTaskCancellationHandler {
            try await hashing.value
        } onCancel: { hashing.cancel() }
        try Task.checkCancellation()
        let api = try app.api()
        let args: [String: JSON] = ["sha256": .string(digest), "contributor": .string(app.configuration.contributor)]
        if try await api.post(path: "/canalave/mobile/status", args)["found"].bool { return }
        _ = try await api.upload(file: file, name: name, contributor: app.configuration.contributor, digest: digest)
    }

    private func submitURL() async {
        busy = true
        defer { busy = false }
        do {
            guard let parsed = URLComponents(string: url), let scheme = parsed.scheme,
                  ["https", "http"].contains(scheme),
                  parsed.host != nil, parsed.user == nil, parsed.password == nil,
                  !app.configuration.contributor.isEmpty else { throw CanalaveError.address }
            _ = try await app.api().call("submit-url", [
                "url": .string(url), "contributor": .string(app.configuration.contributor),
            ])
            url = ""
            progress = "URL submitted for ingest."
        } catch { self.error = error.localizedDescription }
    }
}
