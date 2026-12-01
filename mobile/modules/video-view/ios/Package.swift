// swift-tools-version:5.9
// The video tiles' logic that needs no phone (H.264 into samples, the feed,
// the tile registry), as a package so CI's Mac runs its XCTests with
// `swift test --package-path mobile/modules/video-view/ios`. The app builds
// the same files (Core/) through VideoView.podspec.
import PackageDescription

let package = Package(
  name: "VideoViewCore",
  platforms: [.macOS(.v13), .iOS("16.4")],
  targets: [
    .target(name: "VideoViewCore", path: "Core"),
    .testTarget(name: "VideoViewCoreTests", dependencies: ["VideoViewCore"], path: "Tests"),
  ]
)
