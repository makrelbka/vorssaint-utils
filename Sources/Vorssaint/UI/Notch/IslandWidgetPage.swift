// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct IslandWidgetPage: View {
    let id: String
    let size: CGSize
    var onSize: ((CGFloat?, CGFloat?) -> Void)?
    @ObservedObject private var store = IslandWidgetStore.shared

    init(id: String, size: CGSize, onSize: ((CGFloat?, CGFloat?) -> Void)? = nil) {
        self.id = id
        self.size = size
        self.onSize = onSize
    }

    var body: some View {
        if let widget = store[id] {
            IslandWidgetView(widget: widget, size: size, onSize: onSize)
                .id(widget.id)
                .id(store.revision)
        }
    }
}
