// swift-tools-version:5.9
import PackageDescription

// Spine's iOS player (https://player-docs.spinectrl.com/native-sdks). Each tag of this
// repository is a release.
let package = Package(
  name: "SpineCtrlPlayer",
  platforms: [.iOS(.v15), .macOS(.v12)],
  products: [
    .library(name: "SpineCtrlPlayer", targets: ["SpineCtrlPlayer"]),
    .library(name: "SpineCtrlPlayerCore", targets: ["SpineCtrlPlayerCore"]),
  ],
  dependencies: [
    .package(url: "https://github.com/THEOplayer/theoplayer-sdk-apple", exact: "11.17.0")
  ],
  targets: [
    // Its privacy manifest declares the device ID it keeps and sends, for the apps that ship it.
    .target(name: "SpineCtrlPlayerCore", resources: [.copy("PrivacyInfo.xcprivacy")]),
    .target(
      name: "SpineCtrlPlayer",
      dependencies: [
        "SpineCtrlPlayerCore",
        // iOS only: on macOS the target compiles to nothing, so `swift test` runs the core's tests.
        .product(
          name: "THEOplayerSDK", package: "theoplayer-sdk-apple",
          condition: .when(platforms: [.iOS])),
        .product(
          name: "THEOplayerTHEOliveIntegration", package: "theoplayer-sdk-apple",
          condition: .when(platforms: [.iOS])),
      ]
    ),
  ]
)
