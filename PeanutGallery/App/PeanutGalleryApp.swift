import SwiftData
import SwiftUI

@main
struct PeanutGalleryApp: App {
    @Environment(\.scenePhase) private var scenePhase
    private let library: Result<PhotoLibrary, Error>

    init() {
        library = Result {
            let storage = SessionStorage.live
            try storage.prepare()
            let container = try ModelContainer(
                for: ImportSession.self, Shot.self,
                configurations: ModelConfiguration(url: storage.databaseURL, cloudKitDatabase: .none)
            )
            let library = PhotoLibrary(container: container, storage: storage)
            library.reconcile()
            return library
        }
    }

    var body: some Scene {
        WindowGroup {
            switch library {
            case .success(let library):
                SessionsHomeView()
                    .environment(library)
                    .modelContext(library.context)
                    .onChange(of: scenePhase) {
                        if scenePhase != .active { try? library.context.save() }
                    }
            case .failure(let error):
                // Never reset storage automatically: the photos may exist nowhere else.
                ContentUnavailableView(
                    "Can’t Open Library", systemImage: "externaldrive.badge.exclamationmark",
                    description: Text("Your photos have not been changed.\n\(error.localizedDescription)")
                )
            }
        }
    }
}
