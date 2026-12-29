import HdWalletKit

/// Supplies the account-level extended public keys (`m/purpose'/coin'/account'`) of a wallet whose private keys the kit never sees.
/// `accountPublicKey(account:)` is called from the kit's sync queues, and from the thread that builds the kit or calls
/// `BitcoinCore.publicKeysUpdated()`; it must be thread-safe and must not block on user interaction. The key of account 0 must be
/// available when the kit is built.
public protocol IHDPublicKeySource: AnyObject, Sendable {
    /// The extended public key of `account`, or nil when it is not known yet.
    func accountPublicKey(account: Int) -> HDPublicKey?
    /// Fire-and-forget: the kit needs the key of `account` and does not have it. It is called on a queue of its own, possibly
    /// repeatedly for the same account. Call `BitcoinCore.publicKeysUpdated()` once `accountPublicKey(account:)` returns the key.
    func requestAccountPublicKey(account: Int)
}
