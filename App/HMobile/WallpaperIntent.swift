import AppIntents
import HMSDK
import UniformTypeIdentifiers
import ImageIO

struct GetHMWallpaper: AppIntent {
    static let title: LocalizedStringResource = "Get HM Wallpaper"
    static let description = IntentDescription("Get the next wallpaper from your signed-in HMC as an image.")
    static let openAppWhenRun = false

    @Parameter(title: "Width")
    var width: Int?

    @Parameter(title: "Height")
    var height: Int?

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        guard let account = WidgetAccount.current else { throw WallpaperError.signIn }
        guard width.map({ (64...8192).contains($0) }) ?? true, height.map({ (64...8192).contains($0) }) ?? true else {
            throw WallpaperError.size
        }
        let client = try await account.verifiedClient()
        let data = try await client.wallpaper(width: width, height: height)
        guard WidgetAccount.current == account else { throw WallpaperError.signIn }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source),
              let type = UTType(identifier as String), type.conforms(to: .image) else {
            throw WallpaperError.image
        }
        let file = IntentFile(data: data, filename: "HM Wallpaper.\(type.preferredFilenameExtension ?? "image")",
                              type: type)
        return .result(value: file)
    }
}

private enum WallpaperError: LocalizedError {
    case signIn, size, image

    var errorDescription: String? {
        switch self {
        case .signIn: translated("Sign in to HMC to get a wallpaper.")
        case .size: translated("Wallpaper dimensions must be between 64 and 8192 pixels.")
        case .image: translated("HMC did not return a wallpaper image.")
        }
    }
}
