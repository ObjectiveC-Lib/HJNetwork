//
//  HJBatchRequest+Accessory.h
//  HJNetwork
//
//  Created by navy on 2018/7/6.
//  Copyright © 2018 HJNetwork. All rights reserved.
//

#import "HJBatchRequest.h"
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Passed on to the first HJRequestAccessory of the request, one is added if there is none
@interface HJBatchRequest (Accessory)
@property (nonatomic, weak, nullable) UIView *animatingView;
@property (nonatomic, copy, nullable) NSString *animatingText;
@end

NS_ASSUME_NONNULL_END
