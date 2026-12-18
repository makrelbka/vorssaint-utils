// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct NotchOrangePiStrip: View {
    @ObservedObject var service: NotchService
    let geometry: NotchGeometry
    let size: CGSize
    @ObservedObject private var l10n = L10n.shared

    var body: some View {
        if let reading = service.orangePiReading {
            Group {
                if geometry.floats {
                    // The capsule's native activation area opens the activity.
                    row(reading)
                        .padding(.horizontal, NotchCapsuleLayout.side(geometry) + NotchCapsuleLayout.endPadding)
                        .frame(width: size.width, height: size.height)
                } else {
                    Button { service.openActivity(.widget("orangePi")) } label: {
                        if geometry.isNotched && !geometry.compactActivityUsesFooter {
                            wings(reading)
                        } else {
                            row(reading)
                                .padding(.horizontal, geometry.compactActivityEdgeInset(boxHeight: 10, radius: 0))
                                .frame(width: size.width, height: geometry.compactActivityContentHeight)
                                .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)
                    .padding(.top, geometry.compactActivityTopPadding)
                }
            }
            .font(Font(NotchCapsuleLayout.levelFont as CTFont))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Orange Pi, CPU \(reading.cpu), \(reading.temperature)")
            .accessibilityHint(FeatureStrings.notch(l10n.language).open)
            .accessibilityIdentifier("notch.orangePi")
        }
    }

    private func wings(_ reading: NotchOrangePiReading) -> some View {
        let inset = geometry.compactActivityEdgeInset(boxHeight: 10, radius: 0)
        let wing = geometry.compactActivityWingWidth
        return HStack(spacing: 0) {
            Text("CPU \(reading.cpu)")
                .padding(.leading, inset)
                .frame(width: wing)
            Color.clear.frame(width: geometry.compactActivityCameraGap)
            Text(reading.temperature).foregroundStyle(.orange)
                .padding(.trailing, inset)
                .frame(width: wing)
        }
        .frame(height: geometry.compactActivityContentHeight)
        .contentShape(Rectangle())
    }

    private func row(_ reading: NotchOrangePiReading) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: NotchCapsuleLayout.groupSpacing) {
                Text("CPU \(reading.cpu)")
                Text(reading.temperature).foregroundStyle(.orange)
            }
            HStack(spacing: NotchCapsuleLayout.spacing) {
                Text(reading.cpu)
                Text(reading.temperature).foregroundStyle(.orange)
            }
        }
    }
}
