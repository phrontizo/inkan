// Inkan/Inkan/Logo/INKSealView.h
#import <UIKit/UIKit.h>

typedef NS_ENUM(NSInteger, INKSealSize) {
    INKSealSizeSmall = 28,   // nav bar
    INKSealSizeMedium = 48,  // main screen
    INKSealSizeLarge = 64    // unlock/welcome
};

@interface INKSealView : UIView
- (instancetype)initWithSize:(INKSealSize)size;
@end
