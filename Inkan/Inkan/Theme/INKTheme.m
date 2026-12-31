// Inkan/Inkan/Theme/INKTheme.m
#import "INKTheme.h"

#define INK_RGB(r, g, b) [UIColor colorWithRed:(r)/255.0 green:(g)/255.0 blue:(b)/255.0 alpha:1.0]

@implementation INKTheme

+ (UIColor *)backgroundColor       { return INK_RGB(0x1a, 0x1a, 0x1a); }
+ (UIColor *)accentColor           { return INK_RGB(0xff, 0x66, 0x00); }
+ (UIColor *)sealColor             { return INK_RGB(0xc0, 0x39, 0x2b); }
+ (UIColor *)dangerColor           { return INK_RGB(0xc0, 0x39, 0x2b); }
+ (UIColor *)textColor             { return INK_RGB(0xee, 0xee, 0xee); }
+ (UIColor *)subtitleColor         { return INK_RGB(0x88, 0x88, 0x88); }
+ (UIColor *)inputBackgroundColor  { return INK_RGB(0x2a, 0x2a, 0x2a); }
+ (UIColor *)navBarColor           { return INK_RGB(0x22, 0x22, 0x22); }
+ (UIColor *)validWordColor        { return INK_RGB(0x4c, 0xd9, 0x64); }
+ (UIColor *)invalidWordColor      { return INK_RGB(0xff, 0x70, 0x70); }

+ (UIFont *)titleFont  { return [UIFont boldSystemFontOfSize:18]; }
+ (UIFont *)bodyFont   { return [UIFont systemFontOfSize:14]; }
+ (UIFont *)monoFont   { return [UIFont fontWithName:@"Courier" size:12]; }

+ (void)styleNavigationBar:(UINavigationBar *)navBar {
    navBar.barStyle = UIBarStyleBlack; // makes the text of the status bar white
    navBar.barTintColor = [self navBarColor];
    navBar.tintColor = [self accentColor];
    navBar.titleTextAttributes = @{NSForegroundColorAttributeName: [self accentColor]};
    navBar.translucent = NO;
}

+ (UIButton *)primaryButtonWithTitle:(NSString *)title {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    [btn setTitle:title forState:UIControlStateNormal];
    [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    btn.backgroundColor = [self accentColor];
    btn.layer.cornerRadius = 8;
    btn.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    return btn;
}

+ (UIButton *)secondaryButtonWithTitle:(NSString *)title {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    [btn setTitle:title forState:UIControlStateNormal];
    [btn setTitleColor:[self accentColor] forState:UIControlStateNormal];
    btn.backgroundColor = [UIColor clearColor];
    btn.layer.cornerRadius = 8;
    btn.layer.borderColor = [self accentColor].CGColor;
    btn.layer.borderWidth = 1;
    btn.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    return btn;
}

+ (UIButton *)dangerButtonWithTitle:(NSString *)title {
    UIButton *btn = [self secondaryButtonWithTitle:title];
    [btn setTitleColor:[self dangerColor] forState:UIControlStateNormal];
    btn.layer.borderColor = [self dangerColor].CGColor;
    return btn;
}

@end
