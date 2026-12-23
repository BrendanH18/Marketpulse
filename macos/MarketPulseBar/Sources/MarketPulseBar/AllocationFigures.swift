import Foundation

// What the Allocation workspace says about a mix and a plan, without a view so
// scripts/check_native_performance.swift can check it.

/// How far a portfolio is from its targets, in percentage points: half of what every class is off by
/// together, which is the share of it that's in the wrong class.
struct OffTarget: Equatable {
  /// To a tenth, as it's shown, so what reads the same is the same.
  private let tenths: Int

  init(_ points: Double) { tenths = Int((points * 10).rounded()) }

  /// `InvestPlan.offTargetPct` for the portfolio as it is.
  init(_ rows: [RebalanceRow]) { self.init(rows.reduce(0) { $0 + abs($1.drift) } / 2) }

  var isNone: Bool { tenths == 0 }
  /// "15.0", in the user's format.
  var points: String { (Double(tenths) / 10).formatted(.number.precision(.fractionLength(1))) }
  /// "15.0%".
  var share: String { (Double(tenths) / 1000).formatted(.percent.precision(.fractionLength(1))) }

  static func signed(_ points: Double) -> String {
    let shown = points.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false)))
    return String(localized: "\(shown) pts")
  }
}

extension [RebalanceRow] {
  /// Nothing is held in any class. The tolerance absorbs rounding left in a cash balance.
  var holdNothing: Bool { allSatisfy { abs($0.value) < 0.005 } }

  /// Whether bars can stand for these. They're shares of a positive whole: a negative balance (overdrawn
  /// cash, a margin loan) puts a class below 0% and others above 100%, and a bar held to 0–100% would hide it.
  var fitBars: Bool {
    holdNothing || reduce(0) { $0 + $1.value } > 0 && allSatisfy { (-0.05...100.05).contains($0.weight) }
  }

  /// What the targets add up to, in percent.
  var targeted: Double { reduce(0) { $0 + $1.target } }
}

extension InvestPlan {
  /// What following it would do.
  var outcome: String {
    let (now, after) = (OffTarget(offTargetPct), OffTarget(offTargetAfterPct))
    if after.isNone { return String(localized: "You'd be on target.") }
    if after == now { return String(localized: "You'd still be \(after.points) points off target.") }
    return String(localized: "You'd be \(after.points) points off target instead of \(now.points).")
  }

  /// Why some of the money has no class to go to, or nil when all of it does.
  var leftOver: String? {
    guard unassigned > 0 else { return nil }
    let money = Format.money(unassigned, baseCurrency, privacy: false)
    let total = (targetsTotal / 100).formatted(.percent.precision(.fractionLength(0...1)))
    return fromCash
      ? String(localized: "Your targets add up to \(total), so \(money) stays in your cash.")
      : String(localized: "Your targets add up to \(total), so \(money) has no class to go to.")
  }

  /// The rows in the order of another table's classes, so that a class keeps its place.
  func rows(like buckets: [String]) -> [Row] {
    let places = Dictionary(zip(buckets, buckets.indices)) { first, _ in first }
    return rows.enumerated().sorted { a, b in
      (places[a.element.bucket] ?? .max, a.offset) < (places[b.element.bucket] ?? .max, b.offset)
    }.map(\.element)
  }
}
