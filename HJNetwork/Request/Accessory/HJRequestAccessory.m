//
//  HJRequestAccessory.m
//  HJNetwork
//
//  Created by navy on 2018/7/6.
//  Copyright © 2018 HJNetwork. All rights reserved.
//

#import "HJRequestAccessory.h"

@implementation HJRequestAccessory

- (instancetype)initWithAnimatingView:(UIView *)animatingView animatingText:(NSString *)animatingText {
    self = [super init];
    if (self) {
        _animatingView = animatingView;
        _animatingText = [animatingText copy];
    }
    return self;
}

- (instancetype)initWithAnimatingView:(UIView *)animatingView {
    return [self initWithAnimatingView:animatingView animatingText:nil];
}

+ (instancetype)accessoryWithAnimatingView:(UIView *)animatingView {
    return [[self alloc] initWithAnimatingView:animatingView];
}

+ (instancetype)accessoryWithAnimatingView:(UIView *)animatingView animatingText:(NSString *)animatingText {
    return [[self alloc] initWithAnimatingView:animatingView animatingText:animatingText];
}

- (void)requestWillStart:(id)request {
}

- (void)requestWillStop:(id)request {
}

@end
