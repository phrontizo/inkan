// INKSeedOnScreen.m
#import "INKSeedOnScreen.h"

@implementation INKSeedOnScreen

+ (void)eraseLabel:(UILabel *)label {
    label.text = @"";
    label.layer.contents = nil; // otherwise only replaced when it is next drawn
}

+ (void)warnAboutScreenshot {
    UIAlertView *alert = [[UIAlertView alloc]
        initWithTitle:@"Delete the Screenshot"
              message:@"The phone has saved a picture of your 25 words. Whoever finds it can take your money. "
                      @"Delete it in Photos, and also from Recently Deleted if there is such an album."
             delegate:nil
    cancelButtonTitle:@"OK"
    otherButtonTitles:nil];
    [alert show];
}

@end
