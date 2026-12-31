// INKNavigationController.m
#import "INKNavigationController.h"

@implementation INKNavigationController

- (void)pushViewController:(UIViewController *)viewController animated:(BOOL)animated {
    // The Back button belongs to the screen it leads to. It has no target, so
    // pressing it does what it always does.
    UIBarButtonItem *arrow = [[UIBarButtonItem alloc]
        initWithTitle:@"" style:UIBarButtonItemStylePlain target:nil action:nil];
    arrow.accessibilityLabel = @"Back"; // for VoiceOver
    self.topViewController.navigationItem.backBarButtonItem = arrow;
    [super pushViewController:viewController animated:animated];
}

@end
