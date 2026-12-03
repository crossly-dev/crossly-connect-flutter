#
# crossly_connect iOS half. The pod installs on iOS 13+ so host apps keep their deployment target; connecting needs
# iOS 17 (WKWebsiteDataStore.proxyConfigurations) and CrosslyConnect.canProxy() answers ios_too_old below it.
# Building needs Xcode 15+ (the iOS 17 SDK).
#
Pod::Spec.new do |s|
  s.name             = 'crossly_connect'
  s.version          = '0.1.0'
  s.summary          = 'Connect a seller marketplace account to Crossly through the seller IP-pinned proxy.'
  s.description      = <<-DESC
Headless WebView login routed through the Crossly relay (WKWebsiteDataStore.proxyConfigurations), cookie hand-over
with the session upload token, OAuth through ASWebAuthenticationSession.
                       DESC
  s.homepage         = 'https://crossly.net'
  s.license          = { :type => 'MIT', :file => '../LICENSE' }
  s.author           = { 'Crossly' => 'support@crossly.net' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  # XCTest for the loopback forwarder's rules (CONNECT parser, host allowlist): `pod lib lint` / a test target.
  s.test_spec 'Tests' do |t|
    t.source_files = 'Tests/**/*.swift'
  end
  s.dependency 'Flutter'
  s.platform         = :ios, '13.0'
  s.frameworks       = 'WebKit', 'Network', 'AuthenticationServices', 'Security', 'CryptoKit'
  s.swift_version    = '5.9'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
end
