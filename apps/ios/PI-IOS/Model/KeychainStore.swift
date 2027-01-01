import Foundation
import Security
import PIiOSCore
import PIiOSNet

/// 凭证与主机指纹的唯一落盘位置（spec AC-G4）。
///
/// 三条约束来自契约与 spec：
/// 1. `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`，不参与 iCloud 同步；
/// 2. 密码、私钥、设备令牌**不写** `state-v1.json`（AC-04.3 / AC-G4）；
/// 3. 任何对外描述都不含凭证内容（AC-G2）。
enum KeychainStore {
    @MainActor static let changes = CredentialChanges()

    private static func notifyChange(service: String) {
        switch service {
        case Service.providerKey:
            Task { @MainActor in changes.providers &+= 1 }
        case Service.credential, Service.deviceToken, Service.hostKey, Service.directTLS:
            Task { @MainActor in changes.hosts &+= 1 }
        default: break
        }
    }

    /// 服务名按用途分开，便于单独撤销。
    private enum Service {
        static let credential = "dev.piios.credential"
        static let deviceToken = "dev.piios.devicetoken"
        static let hostKey = "dev.piios.hostkey"
        static let providerKey = "dev.piios.providerkey"
        static let directTLS = "dev.piios.directtls"
    }

    /// 存储键：未配对时用 `ssh://user@host:port` 的 SHA256（契约 §2.4 `hostKey` 规则）。
    static func account(username: String, host: String, port: Int) -> String {
        HostKeyAccount.identifier(username: username, host: host, port: port)
    }

    // MARK: - 通用读写

    private static func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    @discardableResult
    static func set(_ value: Data, service: String, account: String) -> Bool {
        write(value, service: service, account: account) == errSecSuccess
    }

    /// 写入失败时保留原始 `OSStatus`，让界面能区分「未签名」「锁屏」这类
    /// 用户可自行处理的原因；旧的 `Bool` 接口只用于不需要诊断的调用点。
    private static func write(_ value: Data, service: String, account: String) -> OSStatus {
        let query = baseQuery(service: service, account: account)
        let attributes: [String: Any] = [
            kSecValueData as String: value,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let result = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        let status: OSStatus
        if result == errSecItemNotFound {
            var insert = query
            attributes.forEach { insert[$0.key] = $0.value }
            status = SecItemAdd(insert as CFDictionary, nil)
        } else {
            status = result
        }
        if status == errSecSuccess { notifyChange(service: service) }
        return status
    }

    /// 把 Keychain 状态码翻译成可执行的提示；不回显任何凭证内容。
    static func describe(_ status: OSStatus) -> String {
        switch status {
        case errSecMissingEntitlement:
            // 典型场景：模拟器里装的是 `CODE_SIGNING_ALLOWED=NO` 的
            // linker-signed 包，没有 application-identifier，Keychain 拒绝写入。
            return "当前安装包缺少 Keychain 权限（未签名），请用 Xcode 重新安装后再试"
        case errSecInteractionNotAllowed:
            return "设备当前处于锁屏状态，解锁后再保存凭证"
        case errSecNotAvailable:
            return "Keychain 暂不可用，请稍后重试"
        case errSecAuthFailed:
            return "Keychain 鉴权失败，请解锁设备后重试"
        default:
            return "凭证写入 Keychain 失败（错误码 \(status)），请检查设备锁与签名后重试"
        }
    }

    static func get(service: String, account: String) -> Data? {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    @discardableResult
    static func delete(service: String, account: String) -> Bool {
        let status = SecItemDelete(baseQuery(service: service, account: account) as CFDictionary)
        if status == errSecSuccess { notifyChange(service: service) }
        return status == errSecSuccess || status == errSecItemNotFound
    }

    // MARK: - 凭证

    /// 凭证按 `authKind` 序列化；只进 Keychain，不进 JSON（spec AC-G4）。
    /// 私钥口令与私钥分开存放，但同一条 Keychain 记录里，访问级别同样是
    /// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`。
    private struct StoredCredential: Codable {
        var kind: String
        var secret: String
        /// 私钥口令；`nil` 表示私钥未加密。旧记录没有这个字段，解码后为 `nil`。
        var passphrase: String?
    }

    @discardableResult
    static func saveCredential(_ credential: SSHCredential, kind: AuthKind, account: String) -> Bool {
        saveCredentialStatus(credential, kind: kind, account: account) == errSecSuccess
    }

    /// 与 `saveCredential` 相同，但返回原始状态码，供界面给出可行动的失败原因。
    static func saveCredentialStatus(
        _ credential: SSHCredential,
        kind: AuthKind,
        account: String
    ) -> OSStatus {
        let stored: StoredCredential
        switch credential {
        case .password(let value):
            stored = StoredCredential(kind: AuthKind.password.rawValue, secret: value)
        case .privateKey(let text, let passphrase):
            stored = StoredCredential(
                kind: AuthKind.privateKey.rawValue,
                secret: text,
                passphrase: (passphrase?.isEmpty == false) ? passphrase : nil
            )
        }
        _ = kind
        guard let data = try? JSONEncoder().encode(stored) else { return errSecParam }
        return write(data, service: Service.credential, account: account)
    }

    static func loadCredential(account: String) -> SSHCredential? {
        guard let data = get(service: Service.credential, account: account),
              let stored = try? JSONDecoder().decode(StoredCredential.self, from: data)
        else { return nil }
        switch AuthKind(rawValue: stored.kind) {
        case .password: return .password(stored.secret)
        case .privateKey: return .privateKey(openSSHText: stored.secret, passphrase: stored.passphrase)
        case nil: return nil
        }
    }

    @discardableResult
    static func deleteCredential(account: String) -> Bool {
        delete(service: Service.credential, account: account)
    }

    private struct StoredPairing: Codable {
        let deviceId: String
        let deviceToken: String
        var pendingInstall: BootstrapPairingCommit? = nil
        var pendingRevocations: [PairingRevocation]? = nil
        var adaptorHostId: String? = nil
    }

    struct PairingRevocation: Codable, Equatable {
        let deviceId: String
        let adaptorHostId: String
    }

    struct PairingCredential: Equatable {
        let deviceId: String
        let deviceToken: String
    }

    /// Device tokens are scoped by the host record UUID, not only its SSH
    /// endpoint. Two Hosts may intentionally point at the same SSH server with
    /// different PI-adaptor ports and must not overwrite each other.
    private static func deviceTokenAccount(hostID: UUID) -> String {
        "host-token:\(hostID.uuidString.lowercased())"
    }

    private static func validPairing(hostID: UUID) -> StoredPairing? {
        let data = get(service: Service.deviceToken, account: deviceTokenAccount(hostID: hostID))
        guard let data,
              let pairing = try? JSONDecoder().decode(StoredPairing.self, from: data),
              !pairing.deviceId.isEmpty,
              (pairing.deviceToken.hasPrefix("pdt1.") || pairing.deviceToken.hasPrefix("pdt2."))
        else { return nil }
        return pairing
    }

    /// 单条 Keychain 记录同时保存设备 ID 与令牌，避免部分写入。
    @discardableResult
    static func savePairing(
        deviceId: String,
        deviceToken: String,
        hostID: UUID,
        pendingInstall: BootstrapPairingCommit? = nil
    ) -> Bool {
        guard !deviceId.isEmpty,
              (deviceToken.hasPrefix("pdt1.") || deviceToken.hasPrefix("pdt2.")) else { return false }
        let pairing = StoredPairing(
            deviceId: deviceId,
            deviceToken: deviceToken,
            pendingInstall: pendingInstall,
            pendingRevocations: validPairing(hostID: hostID)?.pendingRevocations
        )
        return writePairing(pairing, hostID: hostID)
    }

    private static func writePairing(_ pairing: StoredPairing, hostID: UUID) -> Bool {
        guard let data = try? JSONEncoder().encode(pairing) else { return false }
        return set(data, service: Service.deviceToken, account: deviceTokenAccount(hostID: hostID))
    }

    /// Persists the device credential issued by the current reinstall attempt.
    /// The active host token remains untouched until `promoteStagedPairing`
    /// has verified that the runtime is the configured PI-adaptor release.
    @discardableResult
    static func saveStagedPairing(
        deviceId: String,
        deviceToken: String,
        hostID: UUID,
        attemptId: String,
        targetPort: Int,
        sshAccount: String? = nil,
        sshFingerprint: String? = nil
    ) -> Bool {
        guard let staged = BootstrapStagedCredential(
            hostID: hostID,
            attemptId: attemptId,
            targetPort: targetPort,
            deviceId: deviceId,
            deviceToken: deviceToken,
            sshAccount: sshAccount,
            sshFingerprint: sshFingerprint
        ),
        let data = try? JSONEncoder().encode(staged)
        else { return false }
        return set(
            data,
            service: Service.deviceToken,
            account: BootstrapStagedCredential.account(
                hostID: hostID,
                attemptId: attemptId
            )
        )
    }

    static func loadStagedPairing(hostID: UUID, attemptId: String) -> PairingCredential? {
        let account = BootstrapStagedCredential.account(
            hostID: hostID,
            attemptId: attemptId
        )
        guard let data = get(service: Service.deviceToken, account: account),
              let staged = BootstrapStagedCredential.decode(
                account: account,
                data: data,
                expectedHostID: hostID
              )
        else { return nil }
        return PairingCredential(
            deviceId: staged.deviceId,
            deviceToken: staged.deviceToken
        )
    }

    /// Enumerates only attempt-scoped accounts for this PI-adaptor. Primary
    /// `host-token:` records are excluded before decoding, so recovery can
    /// never select or overwrite the currently active credential.
    static func loadAllStagedPairings(hostID: UUID) -> [BootstrapStagedCredential] {
        let prefix = "\(BootstrapStagedCredential.accountPrefix)"
            + "\(hostID.uuidString.lowercased()):"
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Service.deviceToken,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]]
        else { return [] }
        let candidates: [(account: String, data: Data)] = items.compactMap { item in
            guard let account = item[kSecAttrAccount as String] as? String,
                  account.hasPrefix(prefix),
                  let data = item[kSecValueData as String] as? Data
            else { return nil }
            return (account, data)
        }
        return BootstrapStagedCredential.recoverable(
            from: candidates,
            expectedHostID: hostID
        )
    }

    static func loadActivePairing(hostID: UUID) -> PairingCredential? {
        guard let pairing = validPairing(hostID: hostID) else { return nil }
        return PairingCredential(
            deviceId: pairing.deviceId,
            deviceToken: pairing.deviceToken
        )
    }

    /// Commits the staged credential only after runtime identity, version, and
    /// ping have all passed. Writing the primary record first means a failed
    /// staging cleanup can only leave redundant data; it can never replace a
    /// valid active token with a half-promoted value.
    @discardableResult
    static func promoteStagedPairing(
        hostID: UUID,
        attemptId: String,
        pendingInstall: BootstrapPairingCommit? = nil,
        verifiedAdaptorHostId: String? = nil,
        previousAdaptorHostId: String? = nil
    ) -> Bool {
        guard let staged = loadStagedPairing(hostID: hostID, attemptId: attemptId) else { return false }
        let previous = validPairing(hostID: hostID)
        let adaptorHostId = pendingInstall?.adaptorHostId ?? verifiedAdaptorHostId
        let previousHostIds = [previous?.adaptorHostId, previousAdaptorHostId].compactMap { $0 }.filter { !$0.isEmpty }
        var revocations = previous?.pendingRevocations ?? []
        if let previous, previous.deviceId != staged.deviceId,
           previous.deviceToken.hasPrefix("pdt2."),
           let adaptorHostId, previousHostIds.allSatisfy({ $0 == adaptorHostId }) {
            let retired = PairingRevocation(deviceId: previous.deviceId, adaptorHostId: adaptorHostId)
            if !revocations.contains(retired) { revocations.append(retired) }
        }
        let promoted = StoredPairing(
            deviceId: staged.deviceId,
            deviceToken: staged.deviceToken,
            pendingInstall: pendingInstall,
            pendingRevocations: revocations.isEmpty ? nil : revocations,
            adaptorHostId: adaptorHostId
        )
        // Retiring the previous device is only possible after promotion. Persist
        // its identity atomically with the new token before returning success.
        guard writePairing(promoted, hostID: hostID) else { return false }
        _ = clearStagedPairing(hostID: hostID, attemptId: attemptId)
        return true
    }

    static func pendingInstall(hostID: UUID) -> BootstrapPairingCommit? {
        validPairing(hostID: hostID)?.pendingInstall
    }

    static func clearPendingInstall(hostID: UUID, attemptId: String) {
        guard var pairing = validPairing(hostID: hostID), pairing.pendingInstall?.attemptId == attemptId else { return }
        pairing.pendingInstall = nil
        _ = writePairing(pairing, hostID: hostID)
    }

    static func pendingPairingRevocations(hostID: UUID, activeToken: String) -> [PairingRevocation] {
        guard let pairing = validPairing(hostID: hostID),
              pairing.deviceToken == activeToken, pairing.pendingInstall == nil else { return [] }
        return pairing.pendingRevocations?.filter { $0.deviceId != pairing.deviceId } ?? []
    }

    static func confirmPairingRevocation(_ retired: PairingRevocation, hostID: UUID, activeToken: String) {
        guard var pairing = validPairing(hostID: hostID), pairing.deviceToken == activeToken,
              pairing.pendingRevocations?.contains(retired) == true else { return }
        pairing.pendingRevocations?.removeAll { $0 == retired }
        _ = writePairing(pairing, hostID: hostID)
    }

    @discardableResult
    static func clearStagedPairing(hostID: UUID, attemptId: String) -> Bool {
        delete(
            service: Service.deviceToken,
            account: BootstrapStagedCredential.account(
                hostID: hostID,
                attemptId: attemptId
            )
        )
    }

    @discardableResult
    static func clearStagedPairing(_ staged: BootstrapStagedCredential) -> Bool {
        delete(
            service: Service.deviceToken,
            account: BootstrapStagedCredential.account(
                hostID: staged.hostID,
                attemptId: staged.attemptId
            )
        )
    }

    static func loadDeviceId(hostID: UUID) -> String? {
        validPairing(hostID: hostID)?.deviceId
    }

    // MARK: - 设备令牌（契约 §2.3）

    static func loadDeviceToken(hostID: UUID) -> String? {
        validPairing(hostID: hostID)?.deviceToken
    }

    static func hasScopedDeviceToken(hostID: UUID) -> Bool {
        validPairing(hostID: hostID) != nil
    }

    /// One-way migration from the old endpoint-scoped account. The raw bytes are
    /// copied so legacy `StoredPairing` and bare-token formats stay readable.
    @discardableResult
    static func migrateLegacyDeviceToken(hostID: UUID, legacyAccount: String) -> Bool {
        let scopedAccount = deviceTokenAccount(hostID: hostID)
        if validPairing(hostID: hostID) != nil {
            return true
        }
        guard let legacy = get(service: Service.deviceToken, account: legacyAccount) else {
            return false
        }
        guard let pairing = try? JSONDecoder().decode(StoredPairing.self, from: legacy),
              !pairing.deviceId.isEmpty,
              (pairing.deviceToken.hasPrefix("pdt1.") || pairing.deviceToken.hasPrefix("pdt2."))
        else { return false }
        return set(legacy, service: Service.deviceToken, account: scopedAccount)
    }

    @discardableResult
    static func deleteLegacyDeviceToken(account: String) -> Bool {
        delete(service: Service.deviceToken, account: account)
    }

    @discardableResult
    static func deleteDeviceToken(
        hostID: UUID,
        legacyAccount: String,
        deleteLegacy: Bool
    ) -> Bool {
        let scoped = delete(service: Service.deviceToken, account: deviceTokenAccount(hostID: hostID))
        let legacy = deleteLegacy
            ? delete(service: Service.deviceToken, account: legacyAccount)
            : true
        return scoped && legacy
    }

    // MARK: - 主机指纹固定记录（TOFU，AC-02.1 / AC-02.2 / AC-02.3）

    static func saveHostKey(_ key: SSHHostKey, account: String) -> Bool {
        let stored = HostKeyPin(algorithm: key.algorithm, blobBase64: key.blobBase64, fingerprint: key.fingerprint)
        guard let data = try? JSONEncoder().encode(stored) else { return false }
        return set(data, service: Service.hostKey, account: account)
    }

    static func loadHostKey(account: String) -> SSHHostKey? {
        guard let data = get(service: Service.hostKey, account: account),
              let stored = try? JSONDecoder().decode(HostKeyPin.self, from: data)
        else { return nil }
        return SSHHostKey(algorithm: stored.algorithm, blobBase64: stored.blobBase64)
    }

    @discardableResult
    static func deleteHostKey(account: String) -> Bool {
        delete(service: Service.hostKey, account: account)
    }

    // MARK: - Direct TLS 证书 pin（独立 service，不改变 device/SSH account）

    static func directTLSAccount(hostID: UUID) -> String {
        "host-direct-tls:\(hostID.uuidString.lowercased())"
    }

    private static func isValidDirectPin(_ pin: DirectTLSTrustPin) -> Bool {
        !pin.hostId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && pin.certificateSHA256.count == 64
            && pin.certificateSHA256 == pin.certificateSHA256.lowercased()
            && pin.certificateSHA256.allSatisfy(\.isHexDigit)
    }

    @discardableResult
    static func saveDirectTLSTrustPin(_ pin: DirectTLSTrustPin, hostID: UUID) -> Bool {
        guard isValidDirectPin(pin), let data = try? JSONEncoder().encode(pin) else { return false }
        return set(data, service: Service.directTLS, account: directTLSAccount(hostID: hostID))
    }

    static func loadDirectTLSTrustPin(hostID: UUID) -> DirectTLSTrustPin? {
        guard let data = get(service: Service.directTLS, account: directTLSAccount(hostID: hostID)),
              let pin = try? JSONDecoder().decode(DirectTLSTrustPin.self, from: data),
              isValidDirectPin(pin)
        else { return nil }
        return pin
    }

    @discardableResult
    static func deleteDirectTLSTrustPin(hostID: UUID) -> Bool {
        delete(service: Service.directTLS, account: directTLSAccount(hostID: hostID))
    }

    // MARK: - Provider API keys（模型服务密钥）

    /// The model-provider API key is the only place a provider credential lives
    /// on device. It is sealed by the Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`,
    /// never synced, never written to `state-v1.json`) and scoped by
    /// (host, provider) so the same provider id on two Hosts does not collide.
    ///
    /// Kept locally so a provider imported over the legacy SSH path can be
    /// mirrored into the v2 store (or re-imported) without asking the user to
    /// retype the key.
    private static func providerKeyAccount(hostID: UUID, providerId: String) -> String {
        "provider-key:\(hostID.uuidString.lowercased()):\(providerId)"
    }

    struct ProviderKeyRecord: Codable, Sendable {
        var value: String
        var baseURL: String?
    }

    @discardableResult
    static func saveProviderKey(_ key: String, hostID: UUID, providerId: String, baseURL: String) -> Bool {
        guard !key.isEmpty, !baseURL.isEmpty,
              let data = try? JSONEncoder().encode(ProviderKeyRecord(value: key, baseURL: baseURL))
        else { return false }
        return set(
            data,
            service: Service.providerKey,
            account: providerKeyAccount(hostID: hostID, providerId: providerId)
        )
    }

    static func loadProviderKey(hostID: UUID, providerId: String) -> String? {
        loadProviderKeyRecord(hostID: hostID, providerId: providerId)?.value
    }

    static func loadProviderKeyRecord(hostID: UUID, providerId: String) -> ProviderKeyRecord? {
        guard let data = get(
            service: Service.providerKey,
            account: providerKeyAccount(hostID: hostID, providerId: providerId)
        ) else { return nil }
        if let scoped = try? JSONDecoder().decode(ProviderKeyRecord.self, from: data) {
            return scoped
        }
        return String(data: data, encoding: .utf8).map { ProviderKeyRecord(value: $0, baseURL: nil) }
    }

    /// 区分「确实不存在」和「读取失败」。仅凭 `loadProviderKey` 的 nil 无法判断
    /// Keychain 是否暂时不可用，删除流程会误以为已经清理干净。
    static func providerKeyStatus(hostID: UUID, providerId: String) -> OSStatus {
        var query = baseQuery(
            service: Service.providerKey,
            account: providerKeyAccount(hostID: hostID, providerId: providerId)
        )
        query[kSecReturnData as String] = false
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(query as CFDictionary, nil)
    }

    @discardableResult
    static func deleteProviderKey(hostID: UUID, providerId: String) -> Bool {
        delete(
            service: Service.providerKey,
            account: providerKeyAccount(hostID: hostID, providerId: providerId)
        )
    }

    /// 枚举并删除某个 Host UUID 下的全部 Provider 密钥。
    ///
    /// 改绑 Host（换服务器 / 换 adaptor 端口）或删除 Host 时，Host UUID 可能被
    /// 复用；只删除当前 `modelProviders` 里记录的 providerId 会漏掉 legacy ID 和
    /// 早已从本机投影中移除的密钥，导致新端点复用同名 providerId 时取到旧密钥。
    /// 因此这里按账号前缀枚举，覆盖所有历史 ID。
    ///
    /// 返回 false 表示至少一条密钥删除失败（或 Keychain 无法枚举），调用方必须
    /// 提示用户而不是宣称清理完成。
    @discardableResult
    static func deleteAllProviderKeys(hostID: UUID) -> Bool {
        let prefix = "provider-key:\(hostID.uuidString.lowercased()):"
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Service.providerKey,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return true }
        guard status == errSecSuccess, let entries = item as? [[String: Any]] else { return false }
        var allDeleted = true
        for entry in entries {
            guard let account = entry[kSecAttrAccount as String] as? String,
                  account.hasPrefix(prefix) else { continue }
            if !delete(service: Service.providerKey, account: account) {
                allDeleted = false
            }
        }
        return allDeleted
    }
}

/// Keychain 里的固定记录形态（`SSHHostKey` 的 `Codable` 投影）。
struct HostKeyPin: Codable, Equatable {
    var algorithm: String
    var blobBase64: String
    var fingerprint: String
}
