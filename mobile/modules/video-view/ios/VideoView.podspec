require 'json'

package = JSON.parse(File.read(File.join(__dir__, '..', 'package.json')))

Pod::Spec.new do |s|
  s.name           = 'VideoView'
  s.version        = package['version']
  s.summary        = package['description']
  s.description    = package['description']
  s.license        = package['license']
  s.author         = package['author']
  s.homepage       = package['homepage']
  s.platforms      = { :ios => '16.4' }
  s.swift_version  = '5.9'
  s.source         = { git: 'https://github.com/mrafieefard/opencord.git' }
  s.static_framework = true

  s.dependency 'ExpoModulesCore'

  # Core/ is also a Swift package (Package.swift), so CI's Mac runs its
  # tests (Tests/) with `swift test`; neither goes into the app.
  s.source_files = '*.swift', 'Core/*.swift'
  s.exclude_files = 'Package.swift', 'Tests/**', 'Broadcast/**'
  s.frameworks = 'AVFoundation', 'CoreMedia', 'CoreVideo', 'ReplayKit', 'VideoToolbox'
  # opencord_video.h as the Clang module OpencordVideoC (cpp/module.modulemap),
  # for Bridge.swift. Its functions are the core's, from CoreNative's
  # xcframework, resolved when the app links: no pod dependency on
  # CoreNative, so Expo doesn't change how that pod is built.
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'SWIFT_COMPILATION_MODE' => 'wholemodule',
    'SWIFT_INCLUDE_PATHS' => '$(inherited) "$(PODS_TARGET_SRCROOT)/../cpp"'
  }
end
