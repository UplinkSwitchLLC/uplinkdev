import Core
import SwiftUI

struct NativeWebToolsSection: View {
    @Environment(AppModel.self) private var app

    @State private var isOn = false
    @State private var provider = NativeWebProviderChoice.none
    @State private var key = ""
    @State private var address = ""
    @State private var hasKey = false
    @State private var isLoaded = false
    @State private var failure: String?
    @State private var saving: Task<Void, Never>?

    private let secrets = GatewaySecrets.keychain()

    var body: some View {
        NativeWebToolsRows(
            isOn: switchBinding,
            provider: providerBinding,
            key: $key,
            address: $address,
            hasKey: hasKey,
            isEnabled: isLoaded,
            failure: failure,
            onSaveKey: saveKey,
            onRemoveKey: removeKey,
            onSaveAddress: saveAddress
        )
        .task { await load() }
    }

    private func load() async {
        guard let store = app.store else { return }
        isOn = await NativeWebSwitch.isOn(in: store)
        apply(await NativeWebSearchSetting.load(from: store))
        hasKey = secrets.has(NativeWebSearchSetting.braveKeyReference)
        isLoaded = true
    }

    private func apply(_ setting: NativeWebSearchSetting) {
        switch setting {
        case .none: provider = .none
        case .brave: provider = .brave
        case .searXNG(let url):
            provider = .searXNG
            address = url.absoluteString
        }
    }

    private var switchBinding: Binding<Bool> {
        Binding(
            get: { isOn },
            set: { chosen in
                isOn = chosen
                failure = nil
                guard let store = app.store else { return }
                saving = Task { [saving] in
                    await saving?.value
                    do {
                        try await NativeWebSwitch.save(chosen, to: store)
                    } catch {
                        isOn = await NativeWebSwitch.isOn(in: store)
                        failure = NativeWebSwitch.saveFailure
                    }
                }
            }
        )
    }

    private var providerBinding: Binding<NativeWebProviderChoice> {
        Binding(
            get: { provider },
            set: { chosen in
                provider = chosen
                switch chosen {
                case .none: saveSetting(.none)
                case .brave: saveSetting(.brave)
                case .searXNG:
                    if let url = NativeWebSearchSetting.searXNGAddress(address) { saveSetting(.searXNG(url)) }
                }
            }
        )
    }

    private func saveSetting(_ setting: NativeWebSearchSetting) {
        failure = nil
        guard let store = app.store else { return }
        saving = Task { [saving] in
            await saving?.value
            do {
                try await NativeWebSearchSetting.save(setting, to: store)
            } catch {
                apply(await NativeWebSearchSetting.load(from: store))
                failure = NativeWebSwitch.saveFailure
            }
        }
    }

    private func saveAddress() {
        guard let url = NativeWebSearchSetting.searXNGAddress(address) else { return }
        saveSetting(.searXNG(url))
    }

    private func saveKey() {
        do {
            try NativeWebSearchSetting.saveBraveKey(key, in: secrets)
            key = ""
            failure = nil
        } catch {
            failure = error.readableMessage
        }
        hasKey = secrets.has(NativeWebSearchSetting.braveKeyReference)
    }

    private func removeKey() {
        do {
            try NativeWebSearchSetting.saveBraveKey(nil, in: secrets)
            failure = nil
        } catch {
            failure = error.readableMessage
        }
        hasKey = secrets.has(NativeWebSearchSetting.braveKeyReference)
    }
}
