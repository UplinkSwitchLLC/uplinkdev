import AppKit
import Core
import SwiftUI

struct VisualCheckViewer: View {
    let request: VisualCheckViewerRequest
    var onDone: @MainActor () -> Void

    @State private var viewing: VisualCheckViewing
    @State private var split = 0.5

    init(request: VisualCheckViewerRequest, onDone: @escaping @MainActor () -> Void) {
        self.request = request
        self.onDone = onDone
        _viewing = State(initialValue: request.opening)
    }

    private var available: [VisualCheckViewing] {
        VisualCheckViewing.available(for: request.check, comparison: request.comparison)
    }

    private var verdict: VisualCheckVerdict {
        request.comparison?.verdict ?? VisualCheckVerdict.missing(in: request.check) ?? .missing([])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacingWide) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                    Text(request.check.name)
                        .font(Typo.title)
                    Text(request.check.subject.label)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: Metrics.gutter)
                Picker("Show", selection: $viewing) {
                    ForEach(available) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            picture
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if viewing == .slider {
                Slider(value: $split, in: 0...1) {
                    Text("Before and after")
                } minimumValueLabel: {
                    Text("Before").font(Typo.caption)
                } maximumValueLabel: {
                    Text("After").font(Typo.caption)
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(verdict.sentence)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Metrics.gutter)
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Metrics.pane)
        .frame(minWidth: 720, idealWidth: 960, minHeight: 540, idealHeight: 720)
    }

    @ViewBuilder
    private var picture: some View {
        switch viewing {
        case .before:
            VisualCheckPictureFrame(path: path(.before), placeholder: "No before picture")
        case .after:
            VisualCheckPictureFrame(path: path(.after), placeholder: "No after picture")
        case .diff:
            VisualCheckPictureFrame(path: request.comparison?.diffPath, placeholder: "No diff picture")
        case .slider:
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    VisualCheckPictureFrame(path: path(.after), placeholder: "No after picture")
                    VisualCheckPictureFrame(path: path(.before), placeholder: "No before picture")
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: proxy.size.width * split)
                        }
                    Rectangle()
                        .fill(Palette.controlAccent)
                        .frame(width: 2)
                        .offset(x: proxy.size.width * split - 1)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func path(_ phase: VisualCheckPhase) -> String? {
        request.check.shot(phase).map { VisualCheckShelf.path(of: $0.file, worktree: request.worktree) }
    }
}
