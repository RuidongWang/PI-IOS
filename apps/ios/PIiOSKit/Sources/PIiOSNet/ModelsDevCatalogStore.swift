import Combine
import Foundation
import PIiOSCore

// MARK: - HTTP 边界

/// models.dev 目录下载的最小 HTTP 能力。测试注入桩实现，生产用 URLSession。
public protocol ModelsDevCatalogHTTP: Sendable {
    func data(for url: URL) async throws -> (Data, Int)
}

public enum ModelsDevCatalogHTTPError: Error, Equatable, Sendable {
    case timedOut
    case cancelled
    case network
    case invalidResponse
}

public struct URLSessionModelsDevCatalogHTTP: ModelsDevCatalogHTTP {
    private let session: URLSession
    private let timeout: TimeInterval

    public init(timeout: TimeInterval = 30) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 1
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: configuration)
        self.timeout = timeout
    }

    public func data(for url: URL) async throws -> (Data, Int) {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("PI-IOS", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw ModelsDevCatalogHTTPError.invalidResponse
            }
            return (data, http.statusCode)
        } catch let error as URLError {
            switch error.code {
            case .timedOut:
                throw ModelsDevCatalogHTTPError.timedOut
            case .cancelled:
                throw ModelsDevCatalogHTTPError.cancelled
            default:
                throw ModelsDevCatalogHTTPError.network
            }
        }
    }
}

// MARK: - 缓存元数据

public struct ModelsDevCatalogMetadata: Codable, Equatable, Sendable {
    public var updatedAt: Date
    public var providerCount: Int
    public var modelCount: Int
    public var sourceURL: String

    public init(updatedAt: Date, providerCount: Int, modelCount: Int, sourceURL: String) {
        self.updatedAt = updatedAt
        self.providerCount = providerCount
        self.modelCount = modelCount
        self.sourceURL = sourceURL
    }
}

public enum ModelsDevCatalogStoreError: Error, Equatable, LocalizedError, Sendable {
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

    public var errorDescription: String? {
        switch self {
        case .alreadyUpdating:
            return "正在更新模型目录，请稍候。"
        case .timedOut:
            return "连接 models.dev 超时，请检查网络后重试。"
        case .cancelled:
            return "更新已取消。"
        case .network:
            return "无法连接 models.dev，请检查网络后重试。"
        case .invalidResponse:
            return "models.dev 返回了无法识别的响应。"
        case let .httpStatus(status):
            return "models.dev 返回 HTTP \(status)。"
        case let .responseTooLarge(maximum):
            return "模型目录超过 \(maximum / 1_024 / 1_024) MB 上限。"
        case .invalidCatalog:
            return "models.dev 返回的内容不是有效的模型目录。"
        case .emptyCatalog:
            return "models.dev 返回的模型目录为空。"
        case let .writeFailed(message):
            return "模型目录写入本机失败：\(message)"
        }
    }
}

// MARK: - 可更新目录

/// models.dev 目录的运行时快照。
///
/// - 启动时优先读取 `Application Support/PIiOS/models.dev.api.json`；
///   没有缓存或缓存损坏时回退到 App 内置的 `models.dev.api.json`。
/// - 设置页手动更新会重新下载、校验并原子写入缓存，成功后立即替换当前目录。
/// - 目录只影响之后获取/导入模型时的默认参数，不改写已经保存的 provider 记录。
@MainActor
public final class ModelsDevCatalogStore: ObservableObject {
    public enum Source: Equatable, Sendable {
        case bundled
        case downloaded
    }

    public struct Snapshot: Equatable, Sendable {
        public var source: Source
        public var updatedAt: Date?
        public var providerCount: Int?
        public var modelCount: Int?
        public var warning: String?

        public init(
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

    public nonisolated static let remoteURL = URL(string: "https://models.dev/api.json")!
    public nonisolated static let maximumBytes = 32 * 1_024 * 1_024

    private nonisolated static let cacheFileName = "models.dev.api.json"
    private nonisolated static let metadataFileName = "models.dev.api.meta.json"

    @Published public private(set) var snapshot: Snapshot
    @Published public private(set) var isUpdating = false

    /// 缓存加载完成前回退到内置快照；此时不会阻塞首屏。
    public var catalog: ModelsDevCatalog {
        loadedCatalog ?? ModelsDevCatalog.shared
    }

    private var loadedCatalog: ModelsDevCatalog?
    private var hasLoaded = false
    private var loadGeneration: UInt64 = 0
    private let cacheDirectory: URL?
    private let bundledData: Data?
    private let http: any ModelsDevCatalogHTTP
    private let now: @Sendable () -> Date

    public init(
        cacheDirectory: URL?,
        bundledData: Data? = nil,
        http: any ModelsDevCatalogHTTP = URLSessionModelsDevCatalogHTTP(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.cacheDirectory = cacheDirectory
        self.bundledData = bundledData
        self.http = http
        self.now = now
        self.snapshot = Snapshot(source: .bundled)
    }

    /// 读取本机缓存或内置快照。由根视图启动时调用；重复调用无副作用。
    public func loadIfNeeded() async {
        guard !hasLoaded else { return }
        hasLoaded = true

        let generation = loadGeneration
        let cacheDirectory = cacheDirectory
        let bundledData = bundledData
        let result = await Task.detached(priority: .utility) {
            Self.load(cacheDirectory: cacheDirectory, bundledData: bundledData)
        }.value

        guard !Task.isCancelled, generation == loadGeneration else { return }
        apply(result)
    }

    /// 从 models.dev 下载并替换本机目录。成功后立即对新解析生效。
    public func refresh() async throws {
        guard !isUpdating else { throw ModelsDevCatalogStoreError.alreadyUpdating }
        isUpdating = true
        defer { isUpdating = false }

        let response: (Data, Int)
        do {
            response = try await http.data(for: Self.remoteURL)
        } catch let error as ModelsDevCatalogHTTPError {
            throw ModelsDevCatalogStoreError(error)
        } catch is CancellationError {
            throw ModelsDevCatalogStoreError.cancelled
        } catch {
            throw ModelsDevCatalogStoreError.network
        }

        guard response.1 == 200 else {
            throw ModelsDevCatalogStoreError.httpStatus(response.1)
        }
        guard response.0.count <= Self.maximumBytes else {
            throw ModelsDevCatalogStoreError.responseTooLarge(Self.maximumBytes)
        }

        let data = response.0
        let catalog: ModelsDevCatalog
        do {
            catalog = try await Task.detached(priority: .userInitiated) {
                try ModelsDevCatalog(data: data)
            }.value
        } catch {
            throw ModelsDevCatalogStoreError.invalidCatalog
        }
        guard !catalog.isEmpty else {
            throw ModelsDevCatalogStoreError.emptyCatalog
        }

        let updatedAt = now()
        if let cacheDirectory {
            let metadata = ModelsDevCatalogMetadata(
                updatedAt: updatedAt,
                providerCount: catalog.providerCount,
                modelCount: catalog.modelCount,
                sourceURL: Self.remoteURL.absoluteString
            )
            do {
                try await Task.detached(priority: .utility) {
                    try Self.write(data: data, metadata: metadata, to: cacheDirectory)
                }.value
            } catch {
                throw ModelsDevCatalogStoreError.writeFailed(error.localizedDescription)
            }
        }

        loadGeneration &+= 1
        apply(
            LoadResult(
                catalog: catalog,
                source: .downloaded,
                updatedAt: updatedAt,
                warning: nil
            )
        )
    }

    /// 删除本机下载的目录并恢复 App 内置快照。
    public func resetToBundled() async throws {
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
        apply(
            LoadResult(
                catalog: result.catalog,
                source: .bundled,
                updatedAt: nil,
                warning: result.warning
            )
        )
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
        let bundled = loadBundled(bundledData)
        guard let cacheDirectory else {
            return LoadResult(
                catalog: bundled.catalog,
                source: .bundled,
                updatedAt: nil,
                warning: bundled.warning
            )
        }

        let cacheURL = cacheDirectory.appendingPathComponent(cacheFileName, isDirectory: false)
        guard let data = try? Data(contentsOf: cacheURL) else {
            return LoadResult(
                catalog: bundled.catalog,
                source: .bundled,
                updatedAt: nil,
                warning: bundled.warning
            )
        }
        guard let catalog = try? ModelsDevCatalog(data: data), !catalog.isEmpty else {
            return LoadResult(
                catalog: bundled.catalog,
                source: .bundled,
                updatedAt: nil,
                warning: "本机模型目录缓存不可用，已使用内置快照。"
            )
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

    private nonisolated static func loadBundled(
        _ injected: Data?
    ) -> (catalog: ModelsDevCatalog, warning: String?) {
        let data: Data?
        if let injected {
            data = injected
        } else {
            data = ModelsDevCatalog.bundledData()
        }

        guard let data else {
            return (ModelsDevCatalog.empty, "内置模型目录不可用。")
        }
        guard let catalog = try? ModelsDevCatalog(data: data), !catalog.isEmpty else {
            return (ModelsDevCatalog.empty, "内置模型目录无法解析。")
        }
        return (catalog, nil)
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
    init(_ error: ModelsDevCatalogHTTPError) {
        switch error {
        case .timedOut:
            self = .timedOut
        case .cancelled:
            self = .cancelled
        case .network:
            self = .network
        case .invalidResponse:
            self = .invalidResponse
        }
    }
}
