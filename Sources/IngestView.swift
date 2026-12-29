import SwiftUI

struct IngestView: View {
    @EnvironmentObject private var app: AppModel
    @StateObject private var backup = BackupCoordinator.shared
    @State private var data: JSON = .null
    @State private var pending: [JSON] = []
    @State private var loading = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        List {
            Section("Device backup") {
                Text(backup.status).accessibilityIdentifier("backup-status")
                if backup.running {
                    ProgressView()
                    Button("Cancel current scan") { backup.cancel() }
                } else {
                    Button("Scan now") { Task { _ = await backup.scan(app.configuration) } }
                }
                Text(app.configuration.paused ? "Automatic uploads paused" : "Background scans enabled")
                    .foregroundStyle(.secondary)
            }
            Section("Server") {
                if loading && data == .null { ProgressView() }
                if let error { Text(error).foregroundStyle(.secondary); Button("Retry") { Task { await load() } } }
                LabeledContent("Ingest", value: data["state"].string)
                LabeledContent("Stored files", value: "\(data["archived_files"].int)")
                LabeledContent("Waiting for analysis", value: "\(data["queued_analysis"].int)")
                LabeledContent("Duplicate files discarded", value: "\(data["duplicate_files"].int)")
                if data["archived_files"].int > 0 {
                    ProgressView(value: Double(data["processed_files"].int), total: Double(data["archived_files"].int))
                }
                HStack {
                    ForEach(["running", "paused", "stopped"], id: \.self) { state in
                        Button(state == "running" ? "Resume" : state == "paused" ? "Pause" : "Stop") {
                            Task { await change(state) }
                        }.buttonStyle(.bordered)
                    }
                }.disabled(busy)
            }
            Section("Recent jobs") {
                ForEach(data["recent_jobs"].array + data["recent_submissions"].array, id: \.self) { job in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(job["name"].string).font(.headline)
                        Text(job["status"].string).foregroundStyle(.secondary)
                        if !job["error"].string.isEmpty { Text(job["error"].string).font(.footnote) }
                        if job["status"].string == "failed" {
                            Button("Retry job") { Task { await retry(job["id"]) } }
                        }
                    }
                }
            }
            Section("Inbox approval") {
                ForEach(pending, id: \.self) { job in
                    VStack(alignment: .leading) {
                        Text(job["name"].string)
                        Button("Approve as \(app.configuration.contributor)") {
                            Task {
                                do {
                                    _ = try await app.api().call("inbox-approve", [
                                        "job_id": job["id"], "contributor": .string(app.configuration.contributor),
                                    ])
                                    await load()
                                } catch { app.report(error) }
                            }
                        }
                    }
                }
                if pending.isEmpty { Text("No jobs awaiting approval.").foregroundStyle(.secondary) }
            }
            Section("Analysis workers") {
                LabeledContent("Connected workers", value: "\(data["connected_workers"].int)")
                ForEach(data["remote_worker_statistics"]["workers"].array, id: \.self) { worker in
                    Text(worker["name"].string.isEmpty ? worker["id"].string : worker["name"].string)
                }
                if !data["analysis_eta_reason"].string.isEmpty { Text(data["analysis_eta_reason"].string).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Ingest")
        .refreshable { await load() }
        .task {
            while !Task.isCancelled {
                await load()
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
            }
        }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let api = try app.api()
            let result = try await api.call("status")
            let approvals = try await api.call("inbox-pending")
            try Task.checkCancellation()
            data = result
            pending = approvals["jobs"].array
            error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    private func change(_ state: String) async {
        busy = true
        defer { busy = false }
        do { _ = try await app.api().call("ingest", ["state": .string(state)]); await load() }
        catch { app.report(error) }
    }
    private func retry(_ id: JSON) async {
        do { _ = try await app.api().call("retry", ["job_id": id]); await load() }
        catch { app.report(error) }
    }
}
