//
//  HJBatchRequest+Accessory.m
//  HJNetwork
//
//  Created by navy on 2018/7/6.
//  Copyright © 2018 HJNetwork. All rights reserved.
//

#import "HJBatchRequest+Accessory.h"
#import "HJAnimatingAccessory.h"

@implementation HJBatchRequest (Accessory)

- (HJRequestAccessory *)addAnimatingAccessory {
    HJRequestAccessory *accessory = [HJRequestAccessory new];
    [self addAccessory:accessory];
    return accessory;
}

- (UIView *)animatingView {
    return HJFindAnimatingAccessory(self.requestAccessories).animatingView;
}

- (void)setAnimatingView:(UIView *)animatingView {
    HJRequestAccessory *accessory = HJFindAnimatingAccessory(self.requestAccessories);
    if (!accessory && animatingView) accessory = [self addAnimatingAccessory];
    accessory.animatingView = animatingView;
}

- (NSString *)animatingText {
    return HJFindAnimatingAccessory(self.requestAccessories).animatingText;
}

- (void)setAnimatingText:(NSString *)animatingText {
    HJRequestAccessory *accessory = HJFindAnimatingAccessory(self.requestAccessories);
    if (!accessory && animatingText) accessory = [self addAnimatingAccessory];
    accessory.animatingText = animatingText;
}

@end
