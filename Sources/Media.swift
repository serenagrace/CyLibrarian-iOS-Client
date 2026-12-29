import AVKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

actor PreviewCache {
    static let shared = PreviewCache()
    private let memory = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage, Error>] = [:]
    private var lastPruned = Date.distantPast

    init() { memory.totalCostLimit = 64 * 1024 * 1024 }

    private func directory() throws -> URL {
        let folder = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true)
            .appendingPathComponent("CanalavePreviews", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func image(api: ArchiveAPI, id: String, nsfw: Bool, trash: Bool, full: Bool) async throws -> UIImage {
        let origin = api.origin.absoluteString
        let key = PortalTLS.digest(Data("\(origin)\n\(id)\n\(nsfw)\n\(trash)\n\(full)".utf8))
        if let image = memory.object(forKey: key as NSString) { return image }
        if let existing = inFlight[key] { return try await existing.value }
        let folder = try directory()
        let file = folder.appendingPathComponent(key + ".jpg")
        let task = Task<UIImage, Error> {
            if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               Date().timeIntervalSince(date) < 30 * 86400,
               let image = UIImage(contentsOfFile: file.path) {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
                return image
            }
            var temporary: URL?
            defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
            let source: CGImageSource?
            if full {
                let download = try await api.download(id: id, nsfw: nsfw)
                temporary = download
                source = CGImageSourceCreateWithURL(download as CFURL, nil)
            } else {
                let data = try await api.media(id: id, nsfw: nsfw, preview: true, trash: trash)
                source = CGImageSourceCreateWithData(data as CFData, nil)
            }
            guard let source,
                  let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: full ? 4096 : 900,
                    kCGImageSourceShouldCacheImmediately: true,
                  ] as CFDictionary)
            else { throw CanalaveError.response }
            let image = UIImage(cgImage: decoded)
            if let data = image.jpegData(compressionQuality: full ? 0.96 : 0.88) {
                try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            return image
        }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        let image = try await task.value
        memory.setObject(image, forKey: key as NSString, cost: Int(image.size.width * image.size.height * 4))
        if Date().timeIntervalSince(lastPruned) > 60 {
            lastPruned = Date()
            prune(folder)
        }
        return image
    }

    private func prune(_ folder: URL) {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
        )) ?? []
        let entries = files.compactMap { file -> (URL, Date, Int)? in
            guard file.pathExtension == "jpg",
                  let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            else { return nil }
            return (file, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0)
        }.sorted { $0.1 > $1.1 }
        var total = 0
        for entry in entries {
            total += entry.2
            if total > 512 * 1024 * 1024 || Date().timeIntervalSince(entry.1) > 30 * 86400 {
                try? FileManager.default.removeItem(at: entry.0)
            }
        }
    }

    func clear() throws {
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
        memory.removeAllObjects()
        let folder = try directory()
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            where file.pathExtension == "jpg" {
            try FileManager.default.removeItem(at: file)
        }
    }
}

struct RemoteImage: View {
    @EnvironmentObject private var app: AppModel
    let id: String
    var trash = false
    var full = false
    @State private var image: UIImage?
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        ZStack {
            Color.secondary.opacity(0.08)
            if let image {
                if full { ZoomImage(image: image) }
                else { Image(uiImage: image).resizable().scaledToFill() }
            } else if failed {
                Button { retry += 1 } label: { Label("Retry image", systemImage: "arrow.clockwise") }
                    .labelStyle(.iconOnly)
            } else { ProgressView() }
        }
        .clipped()
        .task(id: "\(id):\(app.revision):\(retry):\(full)") {
            image = nil
            failed = false
            do {
                image = try await PreviewCache.shared.image(api: app.api(), id: id, nsfw: app.nsfw,
                                                           trash: trash, full: full)
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

struct ZoomImage: UIViewRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 8
        scroll.bounces = false
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        let view = UIImageView(image: image)
        view.contentMode = .scaleAspectFit
        view.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(view)
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            view.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            view.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            view.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            view.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
        ])
        context.coordinator.image = view
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        tap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(tap)
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        if context.coordinator.image?.image !== image {
            scroll.setZoomScale(1, animated: false)
            context.coordinator.image?.image = image
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var image: UIImageView?
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { image }
        @objc func doubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scroll = gesture.view as? UIScrollView, let image else { return }
            if scroll.zoomScale > 1 { scroll.setZoomScale(1, animated: true) }
            else {
                let point = gesture.location(in: image)
                let size = CGSize(width: scroll.bounds.width / 3, height: scroll.bounds.height / 3)
                scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                      width: size.width, height: size.height), animated: true)
            }
        }
    }
}

// Delegate callbacks and mutable job bookkeeping share the loader's serial queue.
final class VideoLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "io.serenegrace.cylibrarian.video")
    private let api: ArchiveAPI
    private let id: String
    private let nsfw: Bool
    private var jobs: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(api: ArchiveAPI, id: String, nsfw: Bool) {
        self.api = api
        self.id = id
        self.nsfw = nsfw
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        let key = ObjectIdentifier(request)
        jobs[key] = Task {
            defer { queue.async { self.jobs[key] = nil } }
            do {
                let start = request.dataRequest?.requestedOffset ?? 0
                let offset = max(0, start, request.dataRequest?.currentOffset ?? 0)
                let length = max(0, (request.dataRequest?.requestedLength ?? 2) - Int(offset - start))
                let sum = offset.addingReportingOverflow(Int64(length))
                let all = request.dataRequest?.requestsAllDataToEndOfResource == true || sum.overflow
                let range = all ? "bytes=\(offset)-" : "bytes=\(offset)-\(max(offset, sum.partialValue - 1))"
                let (bytes, response) = try await api.stream(id: id, nsfw: nsfw, range: range)
                defer { bytes.task.cancel() }
                let total = response.value(forHTTPHeaderField: "Content-Range")?
                    .components(separatedBy: "/").last.flatMap(Int64.init) ?? response.expectedContentLength
                request.contentInformationRequest?.contentLength = total
                request.contentInformationRequest?.contentType = UTType(mimeType: response.mimeType ?? "video/mp4")?.identifier
                request.contentInformationRequest?.isByteRangeAccessSupported = true
                if let dataRequest = request.dataRequest {
                    var skip = response.statusCode == 200 ? offset : 0
                    var buffer = Data()
                    var delivered = 0
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        if skip > 0 { skip -= 1; continue }
                        buffer.append(byte)
                        delivered += 1
                        if buffer.count >= 65536 {
                            dataRequest.respond(with: buffer)
                            buffer.removeAll(keepingCapacity: true)
                        }
                        if !all, delivered >= length { break }
                    }
                    if !buffer.isEmpty { dataRequest.respond(with: buffer) }
                }
                if !request.isCancelled { request.finishLoading() }
            } catch {
                if !request.isCancelled { request.finishLoading(with: error) }
            }
        }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        jobs.removeValue(forKey: ObjectIdentifier(loadingRequest))?.cancel()
    }

    deinit { for task in jobs.values { task.cancel() } }
}

struct VideoPage: View {
    @EnvironmentObject private var app: AppModel
    let id: String
    var active: Bool
    @State private var player: AVPlayer?
    @State private var loader: VideoLoader?
    @State private var failed = false

    var body: some View {
        ZStack {
            Color.black
            if let player { VideoPlayer(player: player) }
            else if failed { ContentUnavailableView("Video unavailable", systemImage: "exclamationmark.triangle") }
            else { ProgressView().tint(.white) }
        }
        .task(id: id) {
            do {
                let api = try app.api()
                let delegate = VideoLoader(api: api, id: id, nsfw: app.nsfw)
                let asset = AVURLAsset(url: URL(string: "canalave://media/\(id)")!)
                asset.resourceLoader.setDelegate(delegate, queue: delegate.queue)
                loader = delegate
                let item = AVPlayerItem(asset: asset)
                guard try await asset.load(.isPlayable) else { throw CanalaveError.response }
                player = AVPlayer(playerItem: item)
                if active { player?.play() }
            } catch { if !Task.isCancelled { failed = true } }
        }
        .onChange(of: active) { _, value in if value { player?.play() } else { player?.pause() } }
        .onDisappear { player?.pause() }
    }
}
