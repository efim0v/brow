// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// An account's usage credits, as the reply with its limits has them: whether it goes on for
/// money once a limit is full, and how much of the month's limit is spent. Brow shows them, and
/// never switches them on or sets their limit.
public struct UsageCredits: Codable, Sendable, Equatable {
    public let isOn: Bool
    /// On, and nothing left: the month's limit is reached, or the money has run out.
    public let isUsedUp: Bool
    /// This month, in `currency`; nil: not said.
    public let spent: Double?
    /// For a month; nil: there is none, or it is not said.
    public let limit: Double?
    /// "USD"
    public let currency: String?

    public init(isOn: Bool, isUsedUp: Bool = false, spent: Double? = nil, limit: Double? = nil, currency: String? = nil) {
        self.isOn = isOn
        self.isUsedUp = isUsedUp
        self.spent = spent
        self.limit = limit
        self.currency = currency
    }

    /// Whether a full account goes on for money now.
    public var canPay: Bool { isOn && !isUsedUp }

    /// As the account queue's rule takes them.
    public var state: AccountQueue.Reading.Credits { !isOn ? .off : isUsedUp ? .spent(until: nil) : .on }

    /// From the reply's `extra_usage` and `spend`; nil when neither says whether they are on.
    init?(reply: [String: Any]) {
        let extra = reply["extra_usage"] as? [String: Any] ?? [:], spend = reply["spend"] as? [String: Any] ?? [:]
        guard let isEnabled = extra["is_enabled"] as? Bool ?? spend["enabled"] as? Bool else { return nil }
        let reason = extra["disabled_reason"] as? String ?? spend["disabled_reason"] as? String
        let isOutOfMoney = reason == "out_of_credits"
        // Any other reason is one why they do not work, whatever the switch says.
        let isOn = isEnabled && extra["user_disabled"] as? Bool != true && (reason == nil || isOutOfMoney)
        // `extra_usage` counts in the smallest coin of its currency, `spend` says so of each amount.
        func amount(_ key: String, _ old: String) -> Double? {
            if let money = spend[key] as? [String: Any], let minor = money["amount_minor"] as? Double {
                return minor / pow(10, money["exponent"] as? Double ?? 2)
            }
            return (extra[old] as? Double).map { $0 / pow(10, extra["decimal_places"] as? Double ?? 2) }
        }
        self.init(isOn: isOn, isUsedUp: isOn && (isOutOfMoney || extra["spend_limit_reached"] as? Bool == true),
                  spent: isOn ? amount("used", "used_credits") : nil, limit: isOn ? amount("limit", "monthly_limit") : nil,
                  currency: isOn ? (spend["used"] as? [String: Any])?["currency"] as? String ?? extra["currency"] as? String : nil)
    }

    /// "12 of 50 USD spent", "12.40 USD spent"; nil when no amount is known.
    public var amounts: String? {
        guard let spent, let currency else { return nil }
        func text(_ amount: Double) -> String {
            amount == amount.rounded() ? String(format: "%.0f", amount) : String(format: "%.2f", amount)
        }
        return text(spent) + (limit.map { " of \(text($0))" } ?? "") + " \(currency) spent"
    }
}
