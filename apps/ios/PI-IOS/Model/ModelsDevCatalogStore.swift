import Foundation
import Observation
import PIiOSCore
import PIiOSNet

enum ModelsDevCatalogStoreError: Error, Equatable, LocalizedError, Sendable {
    case alreadyUpdating
    case timedOut
    case cancelled
    case network
    case invalidResponse
    case httpStatus(Int)
    case responseTooLarge(Int)
    case invalidCatalog
    case emptyCatalog
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .alreadyUpdating:
            return "正在更新模型目录，请稍候。"
        case .timedOut:
            return ModelsDevCatalogFetchError.timedOut.errorDescription
        case .cancelled:
            return ModelsDevCatalogFetchError.cancelled.errorDescription
        case .network:
            return ModelsDevCatalogFetchError.network.errorDescription
        case .invalidResponse:
            return ModelsDevCatalogFetchError.invalidResponse.errorDescription
        case let .httpStatus(status):
            return ModelsDevCatalogFetchError.httpStatus(status).errorDescription
        case let .responseTooLarge(maximum):
            return ModelsDevCatalogFetchError.responseTooLarge(maximum).errorDescription
        case .invalidCatalog:
            return ModelsDevCatalogFetchError.invalidCatalog.errorDescription
        case .emptyCatalog:
            return ModelsDevCatalogFetchError.emptyCatalog.errorDescription
        case let .writeFailed(message):
            return "模型目录写入本机失败：\(message)"
        }
    }
}

/// models.dev 目录的运行时快照。
///
/// - 启动时优先读取 `Application Support/PIiOS/models.dev.api.json`；
///   没有缓存或缓存损坏时才加载 App 内置快照。
/// - 设置页手动更新会重新下载、校验并原子写入缓存，成功后立即替换当前目录。
/// - 目录只影响之后获取/导入模型时的默认参数，不改写已经保存的 provider 记录。
@Observable @MainActor
final class ModelsDevCatalogStore {
    enum Source: Equatable, Sendable {
        case bundled
        case downloaded
    }

    struct Snapshot: Equatable, Sendable {
        var source: Source
        var updatedAt: Date?
        var providerCount: Int?
        var modelCount: Int?
        var warning: String?

        init(
            source: Source,
            updatedAt: Date? = nil,
            providerCount: Int? = nil,
            modelCount: Int? = nil,
            warning: String? = nil
        ) {
            self.source = source
            self.updatedAt = updatedAt
            self.providerCount = providerCount
            self.modelCount = modelCount
            self.warning = warning
        }
    }

    nonisolated static let remoteURL = ModelsDevCatalogFetcher.remoteURL
    nonisolated static let maximumBytes = ModelsDevCatalogFetcher.maximumBytes

    private nonisolated static let cacheFileName = "models.dev.api.json"
    private nonisolated static let metadataFileName = "models.dev.api.meta.json"

    private(set) var snapshot: Snapshot
    private(set) var isUpdating = false

    /// 缓存加载完成前返回空目录，避免在主线程同步解压内置快照。
    var catalog: ModelsDevCatalog {
        loadedCatalog ?? .empty
    }

    private var loadedCatalog: ModelsDevCatalog?
    @ObservationIgnored private var hasLoaded = false
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var loadGeneration: UInt64 = 0
    @ObservationIgnored private let cacheDirectory: URL?
    @ObservationIgnored private let bundledData: Data?
    @ObservationIgnored private let fetcher: ModelsDevCatalogFetcher

    init(
        cacheDirectory: URL?,
        bundledData: Data? = nil,
        http: any ModelsDevCatalogHTTP = URLSessionModelsDevCatalogHTTP(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.cacheDirectory = cacheDirectory
        self.bundledData = bundledData
        self.fetcher = ModelsDevCatalogFetcher(http: http, now: now)
        self.snapshot = Snapshot(source: .bundled)
    }

    /// 读取本机缓存或内置快照。由根视图启动时调用；重复调用复用同一加载任务。
    func loadIfNeeded() async {
        if hasLoaded {
            if let loadTask { await loadTask.value }
            return
        }
        hasLoaded = true

        let generation = loadGeneration
        let cacheDirectory = cacheDirectory
        let bundledData = bundledData
        let task = Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .utility) {
                Self.load(cacheDirectory: cacheDirectory, bundledData: bundledData)
            }.value
            guard let self, !Task.isCancelled, generation == self.loadGeneration else { return }
            self.apply(result)
        }
        loadTask = task
        await task.value
        if loadTask == task { loadTask = nil }
    }

    /// 从 models.dev 下载并替换本机目录。成功后立即对新解析生效。
    func refresh() async throws {
        guard !isUpdating else { throw ModelsDevCatalogStoreError.alreadyUpdating }
        isUpdating = true
        defer { isUpdating = false }

        let fetched: ModelsDevCatalogFetchResult
        do {
            fetched = try await fetcher.fetch(from: Self.remoteURL)
        } catch let error as ModelsDevCatalogFetchError {
            throw ModelsDevCatalogStoreError(error)
        } catch is CancellationError {
            throw ModelsDevCatalogStoreError.cancelled
        } catch {
            throw ModelsDevCatalogStoreError.network
        }

        if let cacheDirectory {
            do {
                try await Task.detached(priority: .utility) {
                    try Self.write(data: fetched.data, metadata: fetched.metadata, to: cacheDirectory)
                }.value
            } catch {
                throw ModelsDevCatalogStoreError.writeFailed(error.localizedDescription)
            }
        }

        loadGeneration &+= 1
        apply(
            LoadResult(
                catalog: fetched.catalog,
                source: .downloaded,
                updatedAt: fetched.metadata.updatedAt,
                warning: nil
            )
        )
    }

    /// 删除本机下载的目录并恢复 App 内置快照。
    func resetToBundled() async throws {
        guard !isUpdating else { throw ModelsDevCatalogStoreError.alreadyUpdating }
        isUpdating = true
        defer { isUpdating = false }

        if let cacheDirectory {
            do {
                try await Task.detached(priority: .utility) {
                    try Self.removeCache(at: cacheDirectory)
                }.value
            } catch {
                throw ModelsDevCatalogStoreError.writeFailed(error.localizedDescription)
            }
        }

        let bundledData = bundledData
        let result = await Task.detached(priority: .utility) {
            Self.loadBundled(bundledData)
        }.value

        loadGeneration &+= 1
        apply(result)
    }

    // MARK: - 加载

    private struct LoadResult: Sendable {
        var catalog: ModelsDevCatalog
        var source: Source
        var updatedAt: Date?
        var warning: String?
    }

    private nonisolated static func load(
        cacheDirectory: URL?,
        bundledData: Data?
    ) -> LoadResult {
        guard let cacheDirectory else { return loadBundled(bundledData) }
        let cacheURL = cacheDirectory.appendingPathComponent(cacheFileName, isDirectory: false)
        guard let data = try? Data(contentsOf: cacheURL) else { return loadBundled(bundledData) }
        guard let catalog = try? ModelsDevCatalog(data: data), !catalog.isEmpty else {
            var fallback = loadBundled(bundledData)
            fallback.warning = "本机模型目录缓存不可用，已使用内置快照。"
            return fallback
        }

        let metadata = readMetadata(from: cacheDirectory)
        let modifiedAt = (try? cacheURL.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
        return LoadResult(
            catalog: catalog,
            source: .downloaded,
            updatedAt: metadata?.updatedAt ?? modifiedAt,
            warning: nil
        )
    }

    private nonisolated static func loadBundled(_ injected: Data?) -> LoadResult {
        guard let data = injected ?? ModelsDevCatalog.bundledData() else {
            return LoadResult(catalog: .empty, source: .bundled, warning: "内置模型目录不可用。")
        }
        guard let catalog = try? ModelsDevCatalog(data: data), !catalog.isEmpty else {
            return LoadResult(catalog: .empty, source: .bundled, warning: "内置模型目录无法解析。")
        }
        return LoadResult(catalog: catalog, source: .bundled)
    }

    private nonisolated static func readMetadata(
        from directory: URL
    ) -> ModelsDevCatalogMetadata? {
        let url = directory.appendingPathComponent(metadataFileName, isDirectory: false)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ModelsDevCatalogMetadata.self, from: data)
    }

    private nonisolated static func write(
        data: Data,
        metadata: ModelsDevCatalogMetadata,
        to directory: URL
    ) throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        try data.write(
            to: directory.appendingPathComponent(cacheFileName, isDirectory: false),
            options: .atomic
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let metadataData = try encoder.encode(metadata)
        try metadataData.write(
            to: directory.appendingPathComponent(metadataFileName, isDirectory: false),
            options: .atomic
        )
    }

    private nonisolated static func removeCache(at directory: URL) throws {
        for name in [cacheFileName, metadataFileName] {
            let url = directory.appendingPathComponent(name, isDirectory: false)
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    private func apply(_ result: LoadResult) {
        loadedCatalog = result.catalog
        snapshot = Snapshot(
            source: result.source,
            updatedAt: result.updatedAt,
            providerCount: result.catalog.isEmpty ? nil : result.catalog.providerCount,
            modelCount: result.catalog.isEmpty ? nil : result.catalog.modelCount,
            warning: result.warning
        )
    }
}

private extension ModelsDevCatalogStoreError {
    init(_ error: ModelsDevCatalogFetchError) {
        switch error {
        case .timedOut:
            self = .timedOut
        case .cancelled:
            self = .cancelled
        case .network:
            self = .network
        case .invalidResponse:
            self = .invalidResponse
        case let .httpStatus(status):
            self = .httpStatus(status)
        case let .responseTooLarge(maximum):
            self = .responseTooLarge(maximum)
        case .invalidCatalog:
            self = .invalidCatalog
        case .emptyCatalog:
            self = .emptyCatalog
        }
    }
}
