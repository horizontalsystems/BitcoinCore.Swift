import Foundation

extension BitcoinCoreErrors {
    /// Thrown when a sum or difference of output values / fees doesn't fit in `Int`.
    /// Only possible with invalid (e.g. maliciously crafted) data; never for real coin amounts.
    enum ValueOverflow: Error {
        case overflow
    }
}

extension Int {
    /// `self + other`, throwing `BitcoinCoreErrors.ValueOverflow` instead of trapping.
    func checkedAdding(_ other: Int) throws -> Int {
        let (result, overflow) = addingReportingOverflow(other)
        guard !overflow else {
            throw BitcoinCoreErrors.ValueOverflow.overflow
        }
        return result
    }

    /// `self - other`, throwing `BitcoinCoreErrors.ValueOverflow` instead of trapping.
    func checkedSubtracting(_ other: Int) throws -> Int {
        let (result, overflow) = subtractingReportingOverflow(other)
        guard !overflow else {
            throw BitcoinCoreErrors.ValueOverflow.overflow
        }
        return result
    }

    /// `self * other`, throwing `BitcoinCoreErrors.ValueOverflow` instead of trapping.
    func checkedMultiplying(by other: Int) throws -> Int {
        let (result, overflow) = multipliedReportingOverflow(by: other)
        guard !overflow else {
            throw BitcoinCoreErrors.ValueOverflow.overflow
        }
        return result
    }

    /// Clamps to `Int.max` / `Int.min` instead of trapping. Identical to `+` unless the stored data is invalid.
    func saturatingAdding(_ other: Int) -> Int {
        let (result, overflow) = addingReportingOverflow(other)
        guard overflow else {
            return result
        }
        return other > 0 ? Int.max : Int.min
    }
}

extension Sequence<Int> {
    /// Sum that throws `BitcoinCoreErrors.ValueOverflow` instead of trapping. Used on paths that build or price a transaction.
    func checkedSum() throws -> Int {
        try reduce(0) { try $0.checkedAdding($1) }
    }

    /// Sum clamped to `Int.max` / `Int.min`. Identical to `reduce(0, +)` unless the stored data is invalid.
    /// Only used for displayed totals whose (non-throwing) signature the app depends on.
    func saturatingSum() -> Int {
        reduce(0) { $0.saturatingAdding($1) }
    }
}
