import SwiftUI

@main
@MainActor
struct CyLibrarianApp: App {
    @StateObject private var model: AppModel
    @Environment(\.scenePhase) private var phase

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") { FixtureProtocol.configure() }
        #endif
        _model = StateObject(wrappedValue: AppModel())
        BackupCoordinator.register()
    }

    var body: some Scene {
        WindowGroup {
            AppNavigation()
                .id(model.revision)
                .environmentObject(model)
                .preferredColorScheme(model.colorScheme)
                .tint(model.accent)
                .alert("Canalave", isPresented: Binding(
                    get: { model.error != nil },
                    set: { if !$0 { model.error = nil } }
                )) { Button("OK") { model.error = nil } } message: { Text(model.error ?? "") }
                .onChange(of: phase) { _, value in
                    if value == .background { BackupCoordinator.schedule(model.configuration) }
                }
        }
    }
}

private enum Page: String, CaseIterable, Identifiable {
    case photos = "Photos", collections = "Collections", tags = "Tags", contributors = "Contributors"
    case faces = "Faces", texts = "Text", textCollections = "Text collections", trash = "Trash"
    case textTrash = "Text trash", ingest = "Ingest", pending = "Pending analysis", review = "Tag review"
    case faceReview = "Face review", deletions = "Suggested deletions", settings = "Settings"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .photos: "photo.on.rectangle"
        case .collections, .textCollections: "folder"
        case .tags: "tag"
        case .contributors: "person.crop.circle"
        case .faces, .faceReview: "person.crop.rectangle"
        case .texts: "books.vertical"
        case .trash, .textTrash, .deletions: "trash"
        case .ingest: "tray.and.arrow.down"
        case .pending: "clock"
        case .review: "checkmark.seal"
        case .settings: "gearshape"
        }
    }
}

struct AppNavigation: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var path: [Page] = []
    @State private var drawer: CGFloat = 0
    @State private var dragStart: CGFloat?
    @State private var uploading = false

    var body: some View {
        GeometryReader { proxy in
            let width = min(300.0, proxy.size.width * 0.86)
            ZStack(alignment: .leading) {
                NavigationStack(path: $path) {
                    page(.photos)
                        .navigationDestination(for: Page.self) { target in page(target) }
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Open sidebar", systemImage: "line.3.horizontal") { setDrawer(1) }
                                    .accessibilityIdentifier("open-sidebar")
                            }
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Upload", systemImage: "plus") { uploading = true }
                            }
                        }
                }
                .accessibilityHidden(drawer > 0.5)
                if drawer > 0 {
                    Color.black.opacity(0.35 * drawer).ignoresSafeArea()
                        .onTapGesture { setDrawer(0) }.accessibilityLabel("Close sidebar")
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("CyLibrarian", systemImage: "books.vertical.fill")
                            .font(.title2.bold()).padding(.vertical, 24)
                        ForEach(Page.allCases) { target in
                            Button {
                                if target == .photos { path = [] } else { path = [target] }
                                setDrawer(0)
                            } label: {
                                Label(target.rawValue, systemImage: target.icon)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(11)
                                    .background((path.last ?? .photos) == target ? app.accent.opacity(0.12) : .clear,
                                                in: RoundedRectangle(cornerRadius: 10))
                            }.buttonStyle(.plain)
                        }
                    }.padding(.horizontal, 18)
                }
                .frame(width: width)
                .background(.regularMaterial)
                .offset(x: -width * (1 - drawer))
                .accessibilityHidden(drawer == 0)
                .accessibilityIdentifier("sidebar")
            }
            .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { value in
                guard drawer > 0 || dragStart != nil else { return }
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                if dragStart == nil { dragStart = drawer }
                drawer = min(1, max(0, (dragStart ?? drawer) + value.translation.width / width))
            }.onEnded { value in
                guard let start = dragStart else { return }
                let predicted = start + value.predictedEndTranslation.width / width
                dragStart = nil
                setDrawer(predicted > 0.5 ? 1 : 0)
            })
        }
        .sheet(isPresented: $uploading) { UploadView() }
    }

    @ViewBuilder private func page(_ value: Page) -> some View {
        switch value {
        case .photos:
            BrowseView(filter: BrowseFilter(contributors: app.configuration.contributor.isEmpty ? [] : [app.configuration.contributor]))
        case .texts: BrowseView(title: "Text", filter: BrowseFilter(kind: "text"))
        case .trash: BrowseView(title: "Trash", filter: BrowseFilter(trash: true))
        case .textTrash: BrowseView(title: "Text trash", filter: BrowseFilter(kind: "text", trash: true))
        case .collections: DirectoryView(mode: "collections")
        case .textCollections: DirectoryView(mode: "collections", kind: "text")
        case .contributors: DirectoryView(mode: "contributors")
        case .tags: DirectoryView(mode: "tags")
        case .faces: FacesView()
        case .ingest: IngestView()
        case .pending: ReviewView(mode: "pending")
        case .review: ReviewView(mode: "tags")
        case .faceReview: ReviewView(mode: "faces")
        case .deletions: ReviewView(mode: "deletions")
        case .settings: SettingsView()
        }
    }

    private func setDrawer(_ value: CGFloat) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.88)) { drawer = value }
    }
}

