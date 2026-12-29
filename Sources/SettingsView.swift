import Photos
import Security
import SwiftUI
import UniformTypeIdentifiers

enum CertificateBootstrap {
    static func download(origin: URL) async throws -> Data {
        let publicURL = URL(string: "https://serenegrace.io/api/canalave-ca-fingerprint")!
        let publicSession = URLSession(configuration: .ephemeral,
                                       delegate: PortalTLS(host: "serenegrace.io", certificate: nil), delegateQueue: nil)
        defer { publicSession.invalidateAndCancel() }
        let (proof, response) = try await publicSession.data(from: publicURL)
        guard proof.count <= 4096 else { throw CanalaveError.response }
        let fingerprint = try ArchiveAPI.response(proof, response)["sha256"].string
        guard fingerprint.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
            throw CanalaveError.response
        }
        let session = URLSession(
            configuration: .ephemeral,
            delegate: PortalTLS(host: origin.host ?? "", certificate: nil, expectedDigest: fingerprint), delegateQueue: nil
        )
        defer { session.invalidateAndCancel() }
        let (data, certificateResponse) = try await session.data(from: origin.appendingPathComponent("canalave/bootstrap/ca-certificate"))
        guard let http = certificateResponse as? HTTPURLResponse, http.statusCode == 200,
              data.count <= 65536, PortalTLS.digest(data) == fingerprint,
              let certificate = SecCertificateCreateWithData(nil, data as CFData),
              SecCertificateCopyData(certificate) as Data == data
        else { throw CanalaveError.response }
        return data
    }
}

struct SettingsView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft = Configuration()
    @State private var password = ""
    @State private var albums: [PhotoAlbum] = []
    @State private var busy = false
    @State private var importing = false
    @State private var certificateStatus = ""
    @State private var release: URL?
    @State private var releaseStatus = ""

    var body: some View {
        Form {
            Section("Private portal") {
                TextField("https://canalave.example", text: $draft.origin)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                TextField("Contributor", text: $draft.contributor).textInputAutocapitalization(.words)
                Toggle("Password-free portal", isOn: $draft.passwordFree)
                if !draft.passwordFree { SecureField("Portal password", text: $password) }
                Text("Use the existing WireGuard tunnel or network connection. This app does not configure or replace a VPN.")
                    .font(.footnote).foregroundStyle(.secondary)
                Link("WireGuard for iOS", destination: URL(string: "https://apps.apple.com/app/wireguard/id1441195209")!)
            }
            Section("Appearance") {
                Picker("Theme", selection: $draft.appearance) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                Picker("Accent", selection: $draft.accent) {
                    ForEach(["indigo", "blue", "green", "orange", "pink"], id: \.self) { Text($0.capitalized).tag($0) }
                }
            }
            Section("Photo backup") {
                Toggle("Pause automatic uploads", isOn: $draft.paused)
                Toggle("Include videos", isOn: $draft.includeVideos)
                Toggle("Allow cellular uploads", isOn: $draft.allowCellular)
                LabeledContent("Delay after discovery (hours)") {
                    TextField("24", value: $draft.delayHours, format: .number)
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 65)
                }
                LabeledContent("Scan interval (hours)") {
                    TextField("6", value: $draft.intervalHours, format: .number)
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 65)
                }
                Button("Grant or update Photos access") { Task { await loadAlbums(request: true) } }
                Toggle("Back up all accessible photos", isOn: $draft.allAlbums)
                if !draft.allAlbums {
                    ForEach(albums) { album in
                        Toggle("\(album.name) (\(album.count))", isOn: Binding(
                            get: { draft.albumIDs.contains(album.id) },
                            set: { chosen in
                                if chosen { draft.albumIDs.append(album.id) }
                                else { draft.albumIDs.removeAll { $0 == album.id } }
                            }
                        ))
                    }
                    if albums.isEmpty { Text("Grant Photos access to choose albums.").foregroundStyle(.secondary) }
                }
                Text("Only locally available originals are backed up. iCloud-only assets are skipped. iOS schedules background work opportunistically; force-quitting the app can stop it. Scan now also works while automatic backup is paused.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Certificates") {
                Button("Download verified portal CA") { Task { await certificate() } }
                Button("Import trusted CA certificate") { importing = true }
                Button("Remove imported CA", role: .destructive) {
                    do { try Vault.save(nil, account: Vault.account("certificate", origin: draft.origin)); certificateStatus = "Certificate removed. Save to reconnect." }
                    catch { app.report(error) }
                }
                if !certificateStatus.isEmpty { Text(certificateStatus).font(.footnote) }
                Text("System trust remains enabled. A private CA is verified against the independently authenticated fingerprint on serenegrace.io, or explicitly imported. Certificate checks are never disabled.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Advanced") {
                Toggle("Developer mode", isOn: $draft.developer)
                if draft.developer { Toggle("NSFW-only library", isOn: $draft.nsfw) }
                Button("Clear preview cache") {
                    Task { do { try await PreviewCache.shared.clear() } catch { app.report(error) } }
                }
            }
            Section("CyLibrarian \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""))") {
                Button("Check for updates") { Task { await checkUpdate() } }
                if let release { Link("Open latest release", destination: release) }
                if !releaseStatus.isEmpty { Text(releaseStatus).font(.footnote) }
                Link("Source and releases", destination: URL(string: "https://github.com/serenagrace/CyLibrarian-iOS-Client")!)
                Text("Device installation requires Apple signing. GitHub simulator builds cannot be installed on an iPhone.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if busy { ProgressView().frame(maxWidth: .infinity) }
        }
        .navigationTitle("Settings")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    Task {
                        busy = true
                        defer { busy = false }
                        do {
                            BackupCoordinator.shared.cancel()
                            try await app.save(draft, password: password)
                            dismiss()
                        } catch { app.report(error) }
                    }
                }.disabled(busy)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 65537) <= 65536 else {
                    throw CanalaveError.response
                }
                let data = try Data(contentsOf: url)
                guard data.count <= 65536, let certificate = SecCertificateCreateWithData(nil, data as CFData),
                      SecCertificateCopyData(certificate) as Data == data else { throw CanalaveError.response }
                let origin = try PortalAddress.validate(draft.origin)
                try Vault.save(data, account: Vault.account("certificate", origin: origin.absoluteString))
                certificateStatus = "CA imported. Save to reconnect."
            } catch { app.report(error) }
        }
        .task {
            draft = app.configuration
            password = String(data: Vault.read(Vault.account("password", origin: draft.origin)) ?? Data(), encoding: .utf8) ?? ""
            await loadAlbums(request: false)
        }
        .onChange(of: draft.origin) { _, origin in
            password = String(data: Vault.read(Vault.account("password", origin: origin)) ?? Data(), encoding: .utf8) ?? ""
            certificateStatus = ""
        }
    }

    private func loadAlbums(request: Bool) async {
        let permission = request ? await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            : PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if permission == .authorized || permission == .limited {
            albums = await Task.detached { PhotoLibrary.albums() }.value
        }
    }
    private func certificate() async {
        busy = true
        defer { busy = false }
        do {
            let origin = try PortalAddress.validate(draft.origin)
            let data = try await CertificateBootstrap.download(origin: origin)
            try Vault.save(data, account: Vault.account("certificate", origin: origin.absoluteString))
            certificateStatus = "Verified CA saved. Save settings to reconnect."
        } catch { app.report(error) }
    }
    private func checkUpdate() async {
        do {
            let url = URL(string: "https://api.github.com/repos/serenagrace/CyLibrarian-iOS-Client/releases/latest")!
            let (data, response) = try await URLSession.shared.data(from: url)
            if (response as? HTTPURLResponse)?.statusCode == 404 { releaseStatus = "No published release yet."; return }
            let result = try ArchiveAPI.response(data, response)
            releaseStatus = "Latest release: \(result["tag_name"].string)"
            if let url = URL(string: result["html_url"].string), url.scheme == "https", url.host == "github.com" { release = url }
        } catch { app.report(error) }
    }
}
