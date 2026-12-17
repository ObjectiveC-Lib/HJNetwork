//
//  HJNetworkUtility.h
//  HJNetwork
//
//  Helpers shared by the subspecs.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// IPv4 or IPv6, without port or brackets
FOUNDATION_EXPORT BOOL HJNetworkIsIPAddress(NSString *_Nullable string);

/// Lower case hex MD5 for identifiers and file names, not for security; nil for nil
FOUNDATION_EXPORT NSString *_Nullable HJNetworkMD5String(NSString *_Nullable string);
FOUNDATION_EXPORT NSString *_Nullable HJNetworkMD5Data(NSData *_Nullable data);

NS_ASSUME_NONNULL_END
