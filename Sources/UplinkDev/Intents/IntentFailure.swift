import AppIntents
import Foundation

enum IntentFailure: Error, CustomLocalizedStringResourceConvertible {
    case unknownProject
    case unknownWorkspace
    case appNeverAppeared

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .unknownProject:
            "That project is no longer one of UplinkDev's. Add its folder in UplinkDev and try again."
        case .unknownWorkspace:
            "That workspace no longer exists in UplinkDev."
        case .appNeverAppeared:
            "UplinkDev did not finish opening, so there was nowhere to send the request."
        }
    }
}
