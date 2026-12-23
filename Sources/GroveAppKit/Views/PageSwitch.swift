// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SwiftUI

/// The page in front of a section of the panel, and the slide from one to the next: the new one
/// comes 16 pt in from its side with a fade, a fade only under Reduce Motion.
///
/// Each page has its own size, not the room's: the one that leaves keeps the size it had while
/// the panel takes the next one's, and the panel's black clips both. Nothing is laid out again
/// on the way.
public struct PageSwitch<Page: Hashable, Content: View>: View {
    let page: Page
    let forward: Bool
    let width: CGFloat
    /// nil: as tall as the room. A page the panel takes the whole stage for needs its own.
    let height: CGFloat?
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.pageScrolls) private var scrolls

    public init(page: Page, forward: Bool, width: CGFloat, height: CGFloat? = nil,
                @ViewBuilder content: @escaping () -> Content) {
        self.page = page
        self.forward = forward
        self.width = width
        self.height = height
        self.content = content
    }

    public var body: some View {
        ZStack(alignment: .top) {
            content()
                .environment(\.pageScroll, scrolls.map { PageScroll(scrolls: $0, page: AnyHashable(page)) })
                .frame(width: width, height: height, alignment: .top)
                .frame(maxWidth: .infinity, maxHeight: height == nil ? .infinity : nil, alignment: .top)
                .id(page)
                .transition(transition)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.easeOut(duration: reduceMotion ? 0.15 : 0.22), value: page)
        .onChange(of: page) { left, _ in
            if !forward { scrolls?.forget(left) }
        }
    }

    private var transition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let edge: CGFloat = forward ? 16 : -16
        return .asymmetric(insertion: .opacity.combined(with: .offset(x: edge)),
                           removal: .opacity.combined(with: .offset(x: -edge)))
    }
}
