// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// The app's date formatters, each kept once made: making one takes longer than a hundred uses,
/// and a list of cards writes its times at every drawing. The time zone is part of what one is
/// kept under, so a Mac that moves to another zone gets others.
public enum DateFormats {
    /// A date in `pattern`: "HH:mm", "d MMM". `locale` is the text's own, never the Mac's.
    public static func text(_ date: Date, _ pattern: String, locale: String = "en_US_POSIX", timeZone: TimeZone = .current) -> String {
        formatter(pattern, locale: locale, timeZone: timeZone).string(from: date)
    }

    /// Shared: nothing of it is to be changed.
    public static func formatter(_ pattern: String, locale: String = "en_US_POSIX", timeZone: TimeZone = .current,
                                 calendar: Calendar.Identifier = .gregorian) -> DateFormatter {
        let key = "\(pattern)|\(locale)|\(calendar)|\(timeZone.identifier)" as NSString
        if let kept = kept.object(forKey: key) { return kept }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: locale)
        formatter.calendar = Calendar(identifier: calendar)
        formatter.timeZone = timeZone
        formatter.dateFormat = pattern
        kept.setObject(formatter, forKey: key)
        return formatter
    }

    // The cache locks itself, and a formatter that is not changed may be used by any thread.
    nonisolated(unsafe) private static let kept = NSCache<NSString, DateFormatter>()
}
