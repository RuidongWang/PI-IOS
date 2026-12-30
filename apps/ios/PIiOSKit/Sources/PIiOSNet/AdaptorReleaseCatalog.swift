import Foundation
import PIiOSCore

// MARK: - HTTP 边界

/// 解析发布所需的最小 HTTP 能力。测试注入桩实现，生产用 `URLSessionAdaptorReleaseHTTP`。
public protocol AdaptorReleaseHTTP: Sendable {
    /// 返回响应体与状态码。网络错误、超时等以 `AdaptorReleaseHTTPError` 抛出。
    func data(for url: URL) async throws -> (Data, Int)
}

public enum AdaptorReleaseHTTPError: Error, Equatable, Sendable {
    case timedOut
    case cancelled
    case network
    case invalidResponse
}

protocol CatalogRequestError: Error {
    static var timedOut: Self { get }
    static var cancelled: Self { get }
    static var network: Self { get }
    static var invalidResponse: Self { get }
}

extension AdaptorReleaseHTTPError: CatalogRequestError {}

struct CatalogSession<Failure: CatalogRequestError>: Sendable {
    private let session: URLSession
    private let timeout: TimeInterval

    init(timeout: TimeInterval) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 1
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
        self.timeout = timeout
    }

    func data(for url: URL, accept: String, githubVersion: String? = nil) async throws -> (Data, Int) {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("PI-IOS", forHTTPHeaderField: "User-Agent")
        if let githubVersion { request.setValue(githubVersion, forHTTPHeaderField: "X-GitHub-Api-Version") }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
            return (data, http.statusCode)
        } catch let error as URLError {
            switch error.code {
            case .timedOut: throw Failure.timedOut
            case .cancelled: throw Failure.cancelled
            default: throw Failure.network
            }
        }
    }
}

/// 只读 GitHub 发布列表与校验文件的短连接会话。
public struct URLSessionAdaptorReleaseHTTP: AdaptorReleaseHTTP {
    private let session: CatalogSession<AdaptorReleaseHTTPError>

    public init(timeout: TimeInterval = 15) {
        session = CatalogSession(timeout: timeout)
    }

    public func data(for url: URL) async throws -> (Data, Int) {
        try await session.data(for: url, accept: "application/vnd.github+json", githubVersion: "2022-11-28")
    }
}

// MARK: - 解析结果

public enum AdaptorReleaseResolutionSource: Equatable, Sendable {
    /// GitHub 上的最新稳定发布。
    case latest
    /// 内置版本；附带固定短语说明原因，可直接展示给用户。
    case fallback(reason: String)

    public var isFallback: Bool {
        if case .fallback = self { return true }
        return false
    }

    public var fallbackReason: String? {
        if case let .fallback(reason) = self { return reason }
        return nil
    }

    /// 一句话来源描述，供界面直接展示。
    public var displayName: String {
        switch self {
        case .latest:
            return "最新兼容发布"
        case let .fallback(reason):
            return "内置版本（\(reason)）"
        }
    }
}

public struct AdaptorReleaseResolution: Equatable, Sendable {
    public let release: PIAdaptorRelease
    public let source: AdaptorReleaseResolutionSource

    public init(release: PIAdaptorRelease, source: AdaptorReleaseResolutionSource) {
        self.release = release
        self.source = source
    }

    public var usedFallback: Bool {
        if case .fallback = source { return true }
        return false
    }

    public var fallbackReason: String? {
        if case let .fallback(reason) = source { return reason }
        return nil
    }
}

/// 供 `ConnectionModel` 注入的解析能力。
public protocol AdaptorReleaseResolving: Sendable {
    func resolve(
        target: BootstrapArtifactTarget,
        fallbackBaseURL: String
    ) async -> AdaptorReleaseResolution?
}

// MARK: - 发布目录

/// 解析「当前最新稳定版 PI-adaptor」。
///
/// 数据来源都是公开 GET：
/// 1. `https://api.github.com/repos/<repo>/releases?per_page=20`
/// 2. 仅当发布列表没给出资产 `digest` 时，读取选中发布里的 `<artifact>.sha256`
///
/// 查询失败时回退到兼容的内置发布，提示使用固定文案。
public actor AdaptorReleaseCatalog: AdaptorReleaseResolving {
    public static let defaultRepository = PIAdaptorRelease.releaseRepository
    public static let releasesPageSize = 20
    public static let listCacheLifetime: TimeInterval = 600
    public static let maximumListBytes = 512 * 1_024
    public static let maximumChecksumBytes = 4 * 1_024
    private static let bundledMinimumKey = "PIAdaptor.bundledMinimumClient.\(PIAdaptorRelease.releaseTag)"

    private struct ListCacheEntry {
        let entries: [GitHubReleaseListEntry]
        let storedAt: Date
        let requestID: UInt64
    }

    private let http: any AdaptorReleaseHTTP
    private let repository: String
    private let clientVersion: String
    private let listCacheLifetime: TimeInterval
    private let now: @Sendable () -> Date
    private let compatibilityDefaults: UserDefaults?

    private var listCache: ListCacheEntry?
    private var publishedBundledMinimum: String?
    private var nextListRequestID: UInt64 = 0

    private enum HTTPStatusError: Error {
        case status(Int)
    }

    public init(
        http: any AdaptorReleaseHTTP = URLSessionAdaptorReleaseHTTP(),
        repository: String = AdaptorReleaseCatalog.defaultRepository,
        clientVersion: String = PIAdaptorRelease.clientReleaseVersion,
        listCacheLifetime: TimeInterval = AdaptorReleaseCatalog.listCacheLifetime,
        now: @escaping @Sendable () -> Date = { Date() },
        compatibilityDefaults: UserDefaults? = nil
    ) {
        self.http = http
        self.repository = repository
        self.clientVersion = clientVersion
        self.listCacheLifetime = listCacheLifetime
        self.now = now
        self.compatibilityDefaults = compatibilityDefaults
        if repository == Self.defaultRepository {
            self.publishedBundledMinimum = compatibilityDefaults?.string(forKey: Self.bundledMinimumKey)
        }
    }

    public func resolve(
        target: BootstrapArtifactTarget,
        fallbackBaseURL: String = PIAdaptorRelease.defaultPatchedBaseURL
    ) async -> AdaptorReleaseResolution? {
        do {
            return try await resolveLatest(target: target, fallbackBaseURL: fallbackBaseURL)
        } catch let HTTPStatusError.status(code) {
            return fallback(target: target, baseURL: fallbackBaseURL, reason: Self.statusReason(code))
        } catch {
            return fallback(
                target: target,
                baseURL: fallbackBaseURL,
                reason: Self.reason(for: error)
            )
        }
    }

    // MARK: 主流程

    private func resolveLatest(
        target: BootstrapArtifactTarget,
        fallbackBaseURL: String
    ) async throws -> AdaptorReleaseResolution? {
        let list = try await releasesList()
        let entries = list.entries
        guard let candidate = AdaptorReleaseSelection.latest(
            from: entries,
            target: target,
            repository: repository,
            clientVersion: clientVersion
        ) else {
            return fallback(
                target: target,
                baseURL: fallbackBaseURL,
                reason: noCandidateReason(in: entries, target: target)
            )
        }

        // GitHub API 已给出资产摘要时直接使用，少一次 github.com 请求；
        // 旧接口或 GitHub Enterprise 没有该字段时再读取 adjacent `.sha256`。
        let digest: String
        if let pinned = candidate.pinnedChecksum {
            digest = pinned
        } else {
            guard let checksumURL = URL(string: candidate.checksumURL) else {
                return fallback(target: target, baseURL: fallbackBaseURL, reason: "校验摘要无效")
            }
            let (checksumData, status) = try await http.data(for: checksumURL)
            if let latest = listCache, latest.requestID != list.requestID,
               AdaptorReleaseSelection.latest(
                   from: latest.entries, target: target, repository: repository, clientVersion: clientVersion
               ) != candidate {
                return fallback(target: target, baseURL: fallbackBaseURL, reason: "发布列表已更新，请重新查询")
            }
            guard status == 200 else {
                return fallback(
                    target: target,
                    baseURL: fallbackBaseURL,
                    reason: Self.statusReason(status)
                )
            }
            guard checksumData.count <= Self.maximumChecksumBytes else {
                return fallback(target: target, baseURL: fallbackBaseURL, reason: "校验摘要无效")
            }
            let text = String(decoding: checksumData, as: UTF8.self)
            guard let parsed = PIAdaptorRelease.parseChecksumFile(text, artifactName: candidate.artifactName) else {
                return fallback(target: target, baseURL: fallbackBaseURL, reason: "校验摘要无效")
            }
            digest = parsed
        }

        if repository == Self.defaultRepository, candidate.releaseTag == PIAdaptorRelease.releaseTag,
           !acceptsBundledRelease { return nil }
        guard let release = PIAdaptorRelease(
            version: candidate.version,
            target: target,
            baseURL: candidate.baseURL,
            pinnedChecksum: digest
        ) else {
            return fallback(target: target, baseURL: fallbackBaseURL, reason: "校验摘要无效")
        }
        return AdaptorReleaseResolution(release: release, source: .latest)
    }

    private func releasesList() async throws -> ListCacheEntry {
        if let cached = listCache,
           now().timeIntervalSince(cached.storedAt) < listCacheLifetime {
            return cached
        }

        guard let url = URL(
            string: "https://api.github.com/repos/\(repository)/releases?per_page=\(Self.releasesPageSize)"
        ) else {
            throw AdaptorReleaseHTTPError.invalidResponse
        }
        nextListRequestID += 1
        let requestID = nextListRequestID
        let (data, status) = try await http.data(for: url)
        if let cached = listCache, cached.requestID > requestID { return cached }
        guard status == 200 else {
            throw HTTPStatusError.status(status)
        }
        guard data.count <= Self.maximumListBytes,
              let entries = try? JSONDecoder().decode([GitHubReleaseListEntry].self, from: data) else {
            throw AdaptorReleaseHTTPError.invalidResponse
        }
        let fresh = ListCacheEntry(entries: entries, storedAt: now(), requestID: requestID)
        listCache = fresh
        if repository == Self.defaultRepository,
           let bundled = entries.first(where: { !$0.draft && !$0.prerelease && $0.tagName == PIAdaptorRelease.releaseTag }) {
            // An explicit malformed declaration blocks the bundled release as well.
            let minimum = AdaptorReleaseSelection.minimumClientVersion(for: bundled, hostVersion: PIAdaptorRelease.releaseVersion) ?? ""
            publishedBundledMinimum = minimum
            compatibilityDefaults?.set(minimum, forKey: Self.bundledMinimumKey)
        }
        return fresh
    }

    // MARK: 回退

    private var acceptsBundledRelease: Bool {
        guard AdaptorReleaseSelection.meetsMinimum(
            version: clientVersion, minimum: PIAdaptorRelease.minimumBundledClientVersion
        ) else { return false }
        guard let minimum = publishedBundledMinimum else { return true }
        return AdaptorReleaseSelection.meetsMinimum(version: clientVersion, minimum: minimum)
    }

    private func fallback(
        target: BootstrapArtifactTarget,
        baseURL: String,
        reason: String
    ) -> AdaptorReleaseResolution? {
        guard acceptsBundledRelease,
              let release = PIAdaptorRelease.patched(target: target, baseURL: baseURL) else {
            return nil
        }
        return AdaptorReleaseResolution(release: release, source: .fallback(reason: reason))
    }

    // MARK: 固定原因文案

    private static func reason(for error: Error) -> String {
        guard let error = error as? AdaptorReleaseHTTPError else {
            return "无法连接 GitHub"
        }
        switch error {
        case .timedOut:
            return "查询 GitHub 超时"
        case .cancelled:
            return "已取消查询 GitHub"
        case .network:
            return "无法连接 GitHub"
        case .invalidResponse:
            return "GitHub 返回的信息无法识别"
        }
    }

    private static func statusReason(_ status: Int) -> String {
        switch status {
        case 403, 429:
            return "GitHub 请求次数受限"
        default:
            return "GitHub 返回状态 \(status)"
        }
    }

    /// 列表能解析但没有可用发布时，尽量给出更具体的原因。
    private func noCandidateReason(in entries: [GitHubReleaseListEntry], target: BootstrapArtifactTarget) -> String {
        var sawStableTag = false
        var sawArtifact = false
        var sawIncompatible = false
        for entry in entries where !entry.draft && !entry.prerelease {
            guard entry.tagName.hasPrefix(AdaptorReleaseSelection.tagPrefix) else { continue }
            let rawVersion = String(entry.tagName.dropFirst(AdaptorReleaseSelection.tagPrefix.count))
            guard AdaptorReleaseSelection.isStableVersion(rawVersion) else { continue }
            sawStableTag = true
            guard let release = PIAdaptorRelease(
                version: rawVersion,
                target: target,
                repository: repository
            ) else { continue }
            let assetNames = Set(entry.assets.map(\.name))
            if assetNames.contains(release.artifactName) {
                sawArtifact = true
                if assetNames.contains(release.artifactName + ".sha256"),
                   !AdaptorReleaseSelection.isCompatible(entry, hostVersion: rawVersion, clientVersion: clientVersion) {
                    sawIncompatible = true
                }
            }
        }
        if sawIncompatible {
            return "没有与当前 PI-IOS 兼容的发布"
        }
        if sawArtifact {
            return "发布缺少校验文件"
        }
        if sawStableTag {
            return "发布缺少目标架构的安装包"
        }
        return "没有找到可用的稳定发布"
    }
}
