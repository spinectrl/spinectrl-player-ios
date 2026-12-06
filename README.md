# Spine Media player for iOS

Spine Media's live player for iOS apps, with UIKit or SwiftUI, on the Dolby OptiView Player. It plays your Spine Media channels in your app's own views, with the same controls, states and protected playback as Spine's web player.

This repository holds the library's releases: each tag is one. The integration guide is at [player-docs.spinectrl.com](https://player-docs.spinectrl.com/native-sdks) ([Türkçe](https://player-docs.spinectrl.com/tr/native-sdks)). Ask Spine for an app site before you start.

## Install

**Swift Package Manager:** add `https://github.com/spinectrl/spinectrl-player-ios` from version 0.1.2, and the `SpineCtrlPlayer` library to your app target. It brings the Dolby OptiView Player's package with it.

**CocoaPods:** the Dolby OptiView Player's pods are in its own spec repo, so list it first in your `Podfile`:

```ruby
source 'https://github.com/THEOplayer/cocoapods-specs'
source 'https://cdn.cocoapods.org/'

platform :ios, '15.0'

target 'YourApp' do
  use_frameworks!
  pod 'SpineCtrlPlayer', :git => 'https://github.com/spinectrl/spinectrl-player-ios.git', :tag => '0.1.2'
end
```

## Use

```swift
import SpineCtrlPlayer

let options = SpinePlayerOptions(host: "https://player.spinectrl.com", embedId: "emb_…")

// SwiftUI
SpinePlayer(options: options).aspectRatio(16 / 9, contentMode: .fit)

// UIKit
let player = SpinePlayerView()
player.start(options: options)
```

The guide covers the options, the player's states and commands, protected playback with your backend's grants, picture-in-picture and background audio.
