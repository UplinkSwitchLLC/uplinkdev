import Foundation

extension GatewayService {
    static func credentials(key: String?, of provider: GatewayProvider) -> [String] {
        [key].compactMap(\.self) + provider.headers.map(\.value)
    }
}
