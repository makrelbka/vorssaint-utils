// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct IslandWidgetPage: View {
    let id: String
    let size: CGSize
    @ObservedObject private var store = IslandWidgetStore.shared

    var body: some View {
        if let widget = store[id] {
            IslandWidgetView(widget: widget, size: size)
                .id(widget.id)
                .id(store.revision)
        }
    }
}
