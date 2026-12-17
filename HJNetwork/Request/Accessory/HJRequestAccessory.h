//
//  HJRequestAccessory.h
//  HJNetwork
//
//  Created by navy on 2018/7/6.
//  Copyright © 2018 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "HJCoreRequest.h"

NS_ASSUME_NONNULL_BEGIN

/// Holds the view and the text of a loading animation. It shows nothing itself: subclasses do that in requestWillStart:
/// and requestWillStop:, and are added with addAccessory: before the request starts.
@interface HJRequestAccessory : NSObject <HJRequestAccessory>
@property (nonatomic, weak, nullable) UIView *animatingView;
@property (nonatomic, copy, nullable) NSString *animatingText;

- (instancetype)initWithAnimatingView:(nullable UIView *)animatingView;
- (instancetype)initWithAnimatingView:(nullable UIView *)animatingView animatingText:(nullable NSString *)animatingText;
+ (instancetype)accessoryWithAnimatingView:(nullable UIView *)animatingView;
+ (instancetype)accessoryWithAnimatingView:(nullable UIView *)animatingView animatingText:(nullable NSString *)animatingText;
@end

NS_ASSUME_NONNULL_END
