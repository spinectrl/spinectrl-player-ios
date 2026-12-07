# Spine's iOS player for CocoaPods (https://player-docs.spinectrl.com/native-sdks). In your
# Podfile, with THEOplayer's spec repo first:
#
#   source 'https://github.com/THEOplayer/cocoapods-specs'
#   source 'https://cdn.cocoapods.org/'
#   pod 'SpineCtrlPlayer', :git => 'https://github.com/spinectrl/spinectrl-player-ios.git', :tag => '0.1.3'
Pod::Spec.new do |s|
  s.name = 'SpineCtrlPlayer'
  s.version = '0.1.3'
  s.summary = "Spine Media's live-sports player for iOS apps, on THEOplayer."
  s.description = 'Plays Spine Media channels in an iOS app: the same states, commands, settings and words as Spine\'s web player, on THEOplayer iOS.'
  s.homepage = 'https://player-docs.spinectrl.com/native-sdks'
  s.license = { :type => 'Proprietary', :text => 'Copyright Spine Media. All rights reserved.' }
  s.author = 'Spine Media'
  s.source = { :git => 'https://github.com/spinectrl/spinectrl-player-ios.git', :tag => s.version.to_s }
  s.platform = :ios, '15.0'
  s.swift_version = '5.9'
  s.source_files = 'Sources/SpineCtrlPlayerCore/**/*.swift', 'Sources/SpineCtrlPlayer/**/*.swift'
  # The privacy manifest, for the apps that ship it: the device ID it keeps and sends.
  s.resource_bundles = { 'SpineCtrlPlayer_Privacy' => ['Sources/SpineCtrlPlayerCore/PrivacyInfo.xcprivacy'] }
  s.frameworks = 'UIKit', 'AVKit', 'AVFoundation', 'Combine', 'Network', 'SwiftUI'
  s.dependency 'THEOplayerSDK-core', '~> 11.17'
  s.dependency 'THEOplayer-Integration-THEOlive', '~> 11.17'
end
