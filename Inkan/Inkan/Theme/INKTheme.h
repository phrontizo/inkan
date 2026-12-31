// Inkan/Inkan/Theme/INKTheme.h
#import <UIKit/UIKit.h>

@interface INKTheme : NSObject
+ (UIColor *)backgroundColor;       // #1a1a1a
+ (UIColor *)accentColor;           // #ff6600
+ (UIColor *)sealColor;             // #c0392b
+ (UIColor *)dangerColor;           // #c0392b
+ (UIColor *)textColor;             // #eeeeee
+ (UIColor *)subtitleColor;         // #888888
+ (UIColor *)inputBackgroundColor;  // #2a2a2a
+ (UIColor *)navBarColor;           // #222222
+ (UIColor *)validWordColor;        // #4cd964, on the input background
+ (UIColor *)invalidWordColor;      // #ff7070, on the input background; also the import screen's errors
+ (UIFont *)titleFont;
+ (UIFont *)bodyFont;
+ (UIFont *)monoFont;
+ (void)styleNavigationBar:(UINavigationBar *)navBar;
+ (UIButton *)primaryButtonWithTitle:(NSString *)title;
+ (UIButton *)secondaryButtonWithTitle:(NSString *)title;
+ (UIButton *)dangerButtonWithTitle:(NSString *)title;
@end
