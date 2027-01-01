import SwiftUI

@main
struct PIIOSApp: App {
    @State private var model = AppModel()
    @State private var appearanceStore = AppearanceStore()
    @State private var catalogStore: ModelsDevCatalogStore

    init() {
        #if DEBUG
        // UI 测试使用内置快照，避免模拟器上残留的下载缓存让断言不确定。
        // 必须包在 DEBUG 里：夹具环境变量名一旦进了 Release 二进制，
        // build-unsigned-ipa.sh 的「Release 不含 UI fixture 标记」校验就会失败。
        let isUITest = ProcessInfo.processInfo.environment["PI_IOS_UI_FIXTURE_SCENARIO"] != nil
        let cacheDirectory = isUITest ? nil : (try? StateFile.directoryURL())
        #else
        let cacheDirectory = try? StateFile.directoryURL()
        #endif
        _catalogStore = State(
            initialValue: ModelsDevCatalogStore(cacheDirectory: cacheDirectory)
        )
    }

    var body: some Scene {
        WindowGroup {
            AppRootView()
                .environment(model)
                .environment(model.connection)
                .environment(appearanceStore)
                .environment(catalogStore)
                .tint(PIColor.accent)
                .preferredColorScheme(appearanceStore.mode.colorScheme)
        }
    }
}
