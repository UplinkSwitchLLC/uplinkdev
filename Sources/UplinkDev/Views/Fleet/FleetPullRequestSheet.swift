import SwiftUI
import Core

struct FleetPullRequestSheet: View {
    let row: FleetRow
    let actions: FleetActions
    let onClose: () -> Void

    @State private var title = ""
    @State private var text = ""
    @State private var isOpening = false
    @State private var trouble: String?
    @State private var url: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacingWide) {
            Text(row.createTitle)
                .font(Typo.title)
            Form {
                TextField("Title", text: $title)
                LabeledContent("Target branch") {
                    Text(row.baseBranch).font(Typo.code)
                }
                LabeledContent("Opens as") {
                    Text("A draft")
                }
            }
            .formStyle(.columns)
            TextEditor(text: $text)
                .font(Typo.codeSmall)
                .frame(minHeight: 220)
                .overlay(RoundedRectangle(cornerRadius: Metrics.cornerSmall).stroke(Palette.border))
            if let trouble {
                Text(trouble)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.negative)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let url {
                Link(url, destination: URL(string: url) ?? URL(filePath: "/"))
                    .font(Typo.caption)
            }
            HStack {
                Spacer()
                Button(url == nil ? "Cancel" : "Done", action: onClose)
                    .keyboardShortcut(.cancelAction)
                if url == nil {
                    Button(row.createTitle) {
                        isOpening = true
                        Task {
                            trouble = await actions.createPullRequest(row, title, text)
                            if trouble == nil { url = FleetModel.shared.opened[row.id] }
                            isOpening = false
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isOpening || title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .padding(Metrics.spacingWide * 2)
        .frame(width: 560)
        .onAppear {
            title = FleetBriefing.pullRequestTitle(row)
            text = FleetBriefing.pullRequestBody(row: row, extra: nil)
        }
        .task {
            guard let checks = await actions.visualChecks(row),
                  text == FleetBriefing.pullRequestBody(row: row, extra: nil)
            else { return }
            text = FleetBriefing.pullRequestBody(row: row, extra: checks)
        }
    }
}
