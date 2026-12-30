import Foundation

enum TestApp {
    private final class BundleMarker {}

    static let bundleID: String = {
        guard let id = Bundle(for: BundleMarker.self).object(forInfoDictionaryKey: "HMAppBundle") as? String,
              !id.isEmpty else {
            preconditionFailure("HMAppBundle is missing from the UI test bundle")
        }
        return id
    }()
}
