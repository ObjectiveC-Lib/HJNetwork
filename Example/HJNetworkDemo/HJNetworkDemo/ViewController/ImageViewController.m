//
//  ImageViewController.m
//  HJNetworkDemo
//
//  Created by navy on 2022/8/4.
//

#import "ImageViewController.h"
#import <SDWebImage/SDWebImage.h>
#import "DMDemoServer.h"
#import "UIImageView+DM.h"

@implementation ImageViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"图片";
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    
    NSURL *url = [NSURL URLWithString:[DMDemoServer urlWithPath:@"image"]];
    UILabel *status = [self labelWithText:@""];
    
    UIImageView *imageView = [UIImageView new];
    [imageView sd_setImageWithURL:url completed:^(UIImage *image, NSError *error, SDImageCacheType cacheType, NSURL *imageURL) {
        status.text = [status.text stringByAppendingFormat:@"SDWebImage：%@\n", error.localizedDescription ?: @"成功"];
    }];
    UIImageView *storeImageView = [UIImageView new];
    [storeImageView dm_setImageWithURL:url completed:^(UIImage *image, NSError *error, SDImageCacheType cacheType, NSURL *imageURL) {
        status.text = [status.text stringByAppendingFormat:@"HJCache：%@\n", error.localizedDescription ?: @"成功"];
    }];
    
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[
        [self labelWithText:@"SDWebImage，用 HJProtocolManager 的 session 下载"], imageView,
        [self labelWithText:@"DMSDWebImageManager，用 HJCache 缓存"], storeImageView, status,
    ]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];
    UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
    NSMutableArray *constraints = [@[[stack.topAnchor constraintEqualToAnchor:guide.topAnchor constant:20],
                                     [stack.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor constant:20],
                                     [stack.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-20]] mutableCopy];
    for (UIImageView *view in @[imageView, storeImageView]) {
        view.contentMode = UIViewContentModeScaleAspectFit;
        [constraints addObject:[view.heightAnchor constraintEqualToConstant:160]];
        [constraints addObject:[view.widthAnchor constraintEqualToConstant:240]];
    }
    [NSLayoutConstraint activateConstraints:constraints];
}

- (UILabel *)labelWithText:(NSString *)text {
    UILabel *label = [UILabel new];
    label.text = text;
    label.numberOfLines = 0;
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    return label;
}

@end
