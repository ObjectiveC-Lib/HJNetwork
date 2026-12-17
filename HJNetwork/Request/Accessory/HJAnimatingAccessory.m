//
//  HJAnimatingAccessory.m
//  HJNetwork
//
//  Created by navy on 2026/12/16.
//  Copyright © 2026 HJNetwork. All rights reserved.
//

#import "HJAnimatingAccessory.h"

HJRequestAccessory *HJFindAnimatingAccessory(NSArray<id<HJRequestAccessory>> *accessories) {
    for (id accessory in accessories) {
        if ([accessory isKindOfClass:[HJRequestAccessory class]]) return accessory;
    }
    return nil;
}
