# The `opencord/web_area` channel on macOS (web apps plan Task 7): WKWebView.
Pod::Spec.new do |s|
  s.name             = 'opencord_web_area'
  s.version          = '0.0.1'
  s.summary          = "Shows a plugin's web app in WKWebView."
  s.description      = "Shows an Opencord plugin's web app in WKWebView."
  s.homepage         = 'https://opencord.invalid'
  s.license          = { :type => 'MPL-2.0', :file => '../LICENSE' }
  s.author           = { 'Opencord' => 'noreply@opencord.invalid' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*.swift'
  s.dependency 'FlutterMacOS'
  s.frameworks       = 'WebKit'
  s.platform         = :osx, '13.0'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
  s.swift_version    = '5.0'
end
