#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint nearby_tracker.podspec` to validate before publishing.
#
Pod::Spec.new do |s|
  s.name             = 'nearby_tracker'
  s.version          = '0.1.0'
  s.summary          = 'Battery-efficient background location tracking with native uploads.'
  s.description      = <<-DESC
Tracks location in the background using significant-change monitoring and
uploads it from native code to a configurable HTTPS endpoint.
                       DESC
  s.homepage         = 'http://example.com'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Your Company' => 'email@example.com' }
  s.source           = { :path => '.' }
  s.source_files = 'nearby_tracker/Sources/nearby_tracker/**/*'
  s.dependency 'Flutter'
  s.frameworks = 'CoreLocation', 'Network', 'Security'
  s.platform = :ios, '13.0'

  # Flutter.framework does not contain a i386 slice.
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version = '5.0'

  # If your plugin requires a privacy manifest, for example if it uses any
  # required reason APIs, update the PrivacyInfo.xcprivacy file to describe your
  # plugin's privacy impact, and then uncomment this line. For more information,
  # see https://developer.apple.com/documentation/bundleresources/privacy_manifest_files
  s.resource_bundles = {'nearby_tracker_privacy' => ['nearby_tracker/Sources/nearby_tracker/PrivacyInfo.xcprivacy']}
end
