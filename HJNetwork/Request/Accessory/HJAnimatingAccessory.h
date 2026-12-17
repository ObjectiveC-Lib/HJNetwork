//
//  HJAnimatingAccessory.h
//  HJNetwork
//
//  Created by navy on 2026/12/16.
//  Copyright © 2026 HJNetwork. All rights reserved.
//

/// Internal, not a public header. Shared by the Accessory categories of the single, batch and chain requests.

#import "HJRequestAccessory.h"

NS_ASSUME_NONNULL_BEGIN

/// The first HJRequestAccessory among them
FOUNDATION_EXTERN HJRequestAccessory *_Nullable HJFindAnimatingAccessory(NSArray<id<HJRequestAccessory>> *_Nullable accessories);

NS_ASSUME_NONNULL_END
