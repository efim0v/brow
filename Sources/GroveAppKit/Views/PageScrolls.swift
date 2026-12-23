// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI

/// Where the pages of a panel are scrolled to. A page out of view is not in the tree, so its list
/// says here where it was, and Back, the switch and a closed panel opened again find it there. The
/// host keeps it, for as long as it keeps the page itself.
@MainActor
public final class PageScrolls {
    private var offsets: [AnyHashable: CGFloat] = [:]

    public init() {}

    subscript(page: AnyHashable) -> CGFloat {
        get { offsets[page] ?? 0 }
        // Past the top it is only bouncing.
        set { offsets[page] = max(0, newValue) }
    }

    /// The page was left by Back: opened again it starts at its top.
    func forget(_ page: AnyHashable) { offsets[page] = nil }

    public func clear() { offsets.removeAll() }
}

/// One page's own place in them, for the list on it (`FadingScrollView.remembersPlace`).
struct PageScroll {
    let scrolls: PageScrolls
    let page: AnyHashable
}

private struct PageScrollsKey: EnvironmentKey {
    static let defaultValue: PageScrolls? = nil
}

private struct PageScrollKey: EnvironmentKey {
    static let defaultValue: PageScroll? = nil
}

extension EnvironmentValues {
    /// The host's; nil: nothing is remembered.
    public var pageScrolls: PageScrolls? {
        get { self[PageScrollsKey.self] }
        set { self[PageScrollsKey.self] = newValue }
    }

    /// The page's in front, from `PageSwitch`.
    var pageScroll: PageScroll? {
        get { self[PageScrollKey.self] }
        set { self[PageScrollKey.self] = newValue }
    }
}
