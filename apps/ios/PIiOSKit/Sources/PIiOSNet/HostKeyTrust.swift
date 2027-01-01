import Foundation
import NIOSSH
import PIiOSCore

extension SSHHostKey {
    /// 直接由 NIOSSH 在握手时给出的公钥构造。
    public init(nioKey: NIOSSHPublicKey) throws {
        try self.init(openSSHPublicKey: String(openSSHPublicKey: nioKey))
    }
}
