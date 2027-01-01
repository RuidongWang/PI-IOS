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

extension ModelsDevCatalogHTTPError: CatalogRequestError {}

public struct URLSessionModelsDevCatalogHTTP: ModelsDevCatalogHTTP {
    private let session: CatalogSession<ModelsDevCatalogHTTPError>

    public init(timeout: TimeInterval = 30) {
        session = CatalogSession(timeout: timeout)
    }

    public func data(for url: URL) async throws -> (Data, Int) {
        try await session.data(for: url, accept: "application/json")
    }
}

// MARK: - 目录下载与校验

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

public enum ModelsDevCatalogFetchError: Error, Equatable, LocalizedError, Sendable {
    case timedOut
    case cancelled
    case network
    case invalidResponse
    case httpStatus(Int)
    case responseTooLarge(Int)
    case invalidCatalog
    case emptyCatalog

    public var errorDescription: String? {
        switch self {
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
        }
    }
}

public struct ModelsDevCatalogFetchResult: Sendable {
    public let data: Data
    public let catalog: ModelsDevCatalog
    public let metadata: ModelsDevCatalogMetadata

    public init(data: Data, catalog: ModelsDevCatalog, metadata: ModelsDevCatalogMetadata) {
        self.data = data
        self.catalog = catalog
        self.metadata = metadata
    }
}

/// 纯异步 `Sendable` 目录抓取器：负责下载、大小校验、JSON 解析与元数据构建，不持有任何 UI / 磁盘状态。
public struct ModelsDevCatalogFetcher: Sendable {
    public static let remoteURL = URL(string: "https://models.dev/api.json")!
    public static let maximumBytes = 32 * 1_024 * 1_024

    private let http: any ModelsDevCatalogHTTP
    private let now: @Sendable () -> Date

    public init(
        http: any ModelsDevCatalogHTTP = URLSessionModelsDevCatalogHTTP(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.http = http
        self.now = now
    }

    public func fetch(from url: URL = ModelsDevCatalogFetcher.remoteURL) async throws -> ModelsDevCatalogFetchResult {
        let response: (Data, Int)
        do {
            response = try await http.data(for: url)
        } catch let error as ModelsDevCatalogHTTPError {
            throw ModelsDevCatalogFetchError(error)
        } catch is CancellationError {
            throw ModelsDevCatalogFetchError.cancelled
        } catch {
            throw ModelsDevCatalogFetchError.network
        }

        guard response.1 == 200 else {
            throw ModelsDevCatalogFetchError.httpStatus(response.1)
        }
        guard response.0.count <= Self.maximumBytes else {
            throw ModelsDevCatalogFetchError.responseTooLarge(Self.maximumBytes)
        }

        let data = response.0
        let catalog: ModelsDevCatalog
        do {
            catalog = try await Task.detached(priority: .userInitiated) {
                try ModelsDevCatalog(data: data)
            }.value
        } catch {
            throw ModelsDevCatalogFetchError.invalidCatalog
        }
        guard !catalog.isEmpty else {
            throw ModelsDevCatalogFetchError.emptyCatalog
        }

        let metadata = ModelsDevCatalogMetadata(
            updatedAt: now(),
            providerCount: catalog.providerCount,
            modelCount: catalog.modelCount,
            sourceURL: url.absoluteString
        )
        return ModelsDevCatalogFetchResult(data: data, catalog: catalog, metadata: metadata)
    }
}

private extension ModelsDevCatalogFetchError {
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
