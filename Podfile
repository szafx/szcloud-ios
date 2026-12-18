platform :ios, '16.0'
use_frameworks!

target 'SZcloud' do
  # mpv 播放引擎（AVFoundation vo，支持 MKV/TS/字幕/倍速；与家庭网盘 iOS 同款 podspec）
  pod 'MPVKit', :podspec => 'https://raw.githubusercontent.com/mpv-ios/MPVKit/0.41.0-av/MPVKit.podspec'
  # 解压：zip（SSZipArchive：ZipCrypto/AES 密码）+ 7z（PLzmaSDK：支持密码）
  pod 'SSZipArchive', '~> 2.6'
  pod 'PLzmaSDK', '~> 1.5'
end

post_install do |installer|
  installer.pods_project.targets.each do |target|
    target.build_configurations.each do |config|
      config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '16.0'
      config.build_settings['CODE_SIGNING_ALLOWED'] = 'NO'
      config.build_settings['CODE_SIGNING_REQUIRED'] = 'NO'
      config.build_settings['CODE_SIGN_IDENTITY'] = ''
    end
  end
end
