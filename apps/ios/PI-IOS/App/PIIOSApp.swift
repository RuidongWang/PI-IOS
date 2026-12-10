import SwiftUI
import PIiOSNet

@main
struct PIIOSApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var appearanceStore = AppearanceStore()
    @StateObject private var catalogStore: ModelsDevCatalogStore

    init() {
        #if DEBUG
        // UI 测试使用内置快照，避免模拟器上残留的下载缓存让断言不确定。
        // 必须包在 DEBUG 里：夹具环境变量名一旦进了 Release 二进制，
        // build-unsigned-ipa.sh 的「Release 不含 UI fixture 标记」校验就会失败。
        let isUITest = ProcessInfo.processInfo.environment["PI_IOS_UI_FIXTURE_SCENARIO"] != nil
        #else
        let isUITest = false
        #endif
        let cacheDirectory = isUITest ? nil : (try? StateFile.directoryURL())
        _catalogStore = StateObject(
            wrappedValue: ModelsDevCatalogStore(cacheDirectory: cacheDirectory)
        )
    }

    var body: some Scene {
        WindowGroup {
            AppRootView()
                .environmentObject(model)
                .environmentObject(model.connection)
                .environmentObject(appearanceStore)
                .environmentObject(catalogStore)
                .tint(PIColor.accent)
                .preferredColorScheme(appearanceStore.mode.colorScheme)
        }
    }
}
