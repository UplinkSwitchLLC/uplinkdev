import AppKit
import Core
import SwiftUI

struct VisualCheckPictureFrame: View {
    let path: String?
    let placeholder: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.cornerSmall, style: .continuous)
        ZStack {
            shape.fill(Palette.surfaceSunken)
            if let path, let image = NSImage(contentsOfFile: path) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(Metrics.spacingTight)
            } else {
                Text(placeholder)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textTertiary)
                    .multilineTextAlignment(.center)
                    .padding(Metrics.spacingSmall)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Palette.border, lineWidth: Metrics.outline))
    }
}
