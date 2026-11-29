import Core
import SwiftUI

enum NativeWebProviderChoice: String, CaseIterable, Identifiable {
    case none
    case brave
    case searXNG

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: NativeWebSearchSetting.none.title
        case .brave: NativeWebSearchSetting.brave.title
        case .searXNG: "SearXNG"
        }
    }
}

struct NativeWebToolsRows: View {
    @Binding var isOn: Bool
    @Binding var provider: NativeWebProviderChoice
    @Binding var key: String
    @Binding var address: String
    let hasKey: Bool
    let isEnabled: Bool
    let failure: String?
    let onSaveKey: () -> Void
    let onRemoveKey: () -> Void
    let onSaveAddress: () -> Void

    var body: some View {
        Section {
            Toggle(NativeWebSwitch.settingTitle, isOn: $isOn)
                .toggleStyle(.switch)
                .accessibilityHint(NativeWebSwitch.caveat)
            Text(NativeWebSwitch.caveat).settingsFootnote()
            if isOn {
                Picker("Search provider", selection: $provider) {
                    ForEach(NativeWebProviderChoice.allCases) { Text($0.title).tag($0) }
                }
                switch provider {
                case .none:
                    Text("With no provider, only web_fetch is offered.").settingsFootnote()
                case .brave:
                    braveRows
                case .searXNG:
                    searXNGRows
                }
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.negative)
            }
        } header: {
            Text("UplinkDev Agent on the web")
        }
        .disabled(!isEnabled)
    }

    private var braveRows: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing) {
            SecureField(
                "Brave Search API key", text: $key,
                prompt: Text(hasKey ? "Saved in the Keychain. Type to replace it." : "Paste the key")
            )
            HStack(spacing: Metrics.gutter) {
                Button("Save Key", action: onSaveKey).disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Remove Key", action: onRemoveKey).disabled(!hasKey)
                Spacer()
                Label(
                    hasKey ? "Key saved in the Keychain" : "No key yet, so web_search is not offered",
                    systemImage: hasKey ? "key.fill" : "key"
                )
                .font(Typo.caption)
                .foregroundStyle(hasKey ? Palette.textSecondary : Palette.negative)
            }
        }
    }

    private var searXNGRows: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing) {
            TextField("SearXNG address", text: $address, prompt: Text("https://search.example.org"))
            HStack(spacing: Metrics.gutter) {
                Button("Save Address", action: onSaveAddress)
                    .disabled(NativeWebSearchSetting.searXNGAddress(address) == nil)
                Spacer()
                Text("Its JSON format must be turned on.").font(Typo.caption).foregroundStyle(Palette.textSecondary)
            }
        }
    }
}
