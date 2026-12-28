Pod::Spec.new do |s|
  s.name            = 'HJNetwork'
  s.version         = '3.0.0'
  
  s.ios.deployment_target = '15.0'
  
  s.summary         = 'HJNetwork is a high level request util based on AFNetworking.'
  s.homepage        = 'https://github.com/ObjectiveC-Lib/HJNetwork'
  s.source          = { :git => 'https://github.com/ObjectiveC-Lib/HJNetwork.git', :tag => s.version }
  s.license         = { :type => 'MIT', :file => 'LICENSE' }
  s.author          = { 'navy' => 'lzxy169@gmail.com' }
  
  s.requires_arc    = true
  s.framework       = 'CFNetwork'
  
  s.source_files    = 'HJNetwork/HJNetwork.h'
  # Cache is optional: Request uses it when it is there
  s.default_subspecs = 'Request', 'Cache'
  
  s.subspec 'Cache' do |ss|
    ss.source_files = 'HJNetwork/Cache/*.{h,m}'
    ss.dependency 'HJNetwork/Common'
    ss.dependency 'HJCache', '~> 3.1'
  end
  
  s.subspec 'Common' do |ss|
    ss.source_files = 'HJNetwork/Common/**/*.{h,m}'
    ss.private_header_files = 'HJNetwork/Common/Internal/*.h'
    ss.framework = 'Security'
    ss.resource_bundles = { 'HJNetworkCommon' => 'HJNetwork/Resources/Common/PrivacyInfo.xcprivacy' }
    ss.dependency 'AFNetworking', '~> 4.0', '>= 4.0.4'
  end
  
  s.subspec 'Default' do |ss|
    ss.source_files = 'HJNetwork/Default/*.{h,m}'
    ss.dependency 'HJNetwork/Common'
  end
  
  s.subspec 'DNS' do |ss|
    ss.source_files = 'HJNetwork/DNS/*.{h,m}'
    ss.private_header_files = 'HJNetwork/DNS/HJDNS{Map,Server}.h'
    ss.dependency 'HJNetwork/Common'
  end
  
  s.subspec 'Download' do |ss|
    ss.source_files = 'HJNetwork/Download/*.{h,m}'
    ss.resource_bundles = { 'HJNetworkDownload' => 'HJNetwork/Resources/Download/PrivacyInfo.xcprivacy' }
    ss.dependency 'HJNetwork/Common'
  end
  
  s.subspec 'Protocol' do |ss|
    ss.source_files = 'HJNetwork/Protocol/*.{h,m}'
    ss.private_header_files = 'HJNetwork/Protocol/HJ{CacheStoragePolicy,CanonicalRequest,CustomScheme,URLProtocolPrivate,URLSessionDemux}.h'
    ss.framework = 'Security'
    ss.dependency 'HJNetwork/Common'
  end
  
  s.subspec 'Request' do |ss|
    ss.source_files = 'HJNetwork/Request/*.{h,m}'
    ss.dependency 'HJNetwork/Common'
    ss.subspec 'Accessory' do |sss|
      sss.source_files = 'HJNetwork/Request/Accessory/**/*.{h,m}'
      sss.private_header_files = 'HJNetwork/Request/Accessory/HJAnimatingAccessory.h'
      sss.dependency 'HJNetwork/Request/Default'
    end
    ss.subspec 'Core' do |sss|
      sss.source_files = 'HJNetwork/Request/Core/**/*.{h,m}'
      sss.private_header_files = 'HJNetwork/Request/Core/HJNetworkPrivate.h'
    end
    ss.subspec 'Default' do |sss|
      sss.source_files = 'HJNetwork/Request/Default/**/*.{h,m}'
      sss.private_header_files = 'HJNetwork/Request/Default/HJRequestGroupRun.h'
      sss.dependency 'HJNetwork/Request/Core'
    end
  end
  
  s.subspec 'RetryRequest' do |ss|
    ss.source_files = 'HJNetwork/RetryRequest/**/*.{h,m}'
    ss.dependency 'HJNetwork/Request'
    ss.dependency 'HJTask', '~> 2.2'
  end
  
  s.subspec 'Upload' do |ss|
    ss.source_files = 'HJNetwork/Upload/**/*.{h,m}'
    ss.private_header_files = 'HJNetwork/Upload/HJUploadPrivate.h'
    ss.framework = 'UniformTypeIdentifiers'
    ss.resource_bundles = { 'HJNetworkUpload' => 'HJNetwork/Resources/Upload/PrivacyInfo.xcprivacy' }
    ss.dependency 'HJNetwork/Request'
    ss.dependency 'HJTask', '~> 2.2'
  end
  
  # Optional WebKit support for app-defined schemes.
  s.subspec 'WebView' do |ss|
    ss.source_files = 'HJNetwork/WebView/*.{h,m}'
    ss.framework = 'WebKit'
    ss.dependency 'HJNetwork/Protocol'
  end
  
  # Private API of WebKit, only for apps that need it. No other subspec depends on it.
  s.subspec 'WebViewIntercept' do |ss|
    ss.source_files = 'HJNetwork/WebViewIntercept/*.{h,m}'
    ss.framework = 'WebKit'
    ss.dependency 'HJNetwork/Protocol'
  end
end
