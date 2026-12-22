import Foundation

extension Decimal {
    /// The amount at two places, rounding half to even: the processor's rule, which the reader charges a card at.
    var roundedAsCharged: Decimal {
        var given = self
        var charged = Decimal()
        NSDecimalRound(&charged, &given, 2, .bankers)
        return charged
    }

    /// The value at six places, rounding half up, for a log record: a `Decimal` made from a `Double` carries binary
    /// digits past them, enough to fill the record's 12-digit check.
    var roundedForRecord: Decimal {
        var given = self
        var rounded = Decimal()
        NSDecimalRound(&rounded, &given, 6, .plain)
        return rounded
    }
}
