// INKSeedOnScreen.h — What the two screens that show the 25 words have in common.
#import <UIKit/UIKit.h>

@interface INKSeedOnScreen : NSObject

/// Leaves neither the text of the label nor the picture that is drawn of it. What
/// UIKit has copied elsewhere is out of reach.
+ (void)eraseLabel:(UILabel *)label;

/// For a screen on which the words are when the user takes a screenshot. iOS keeps it
/// among the photos, where a wipe does not reach it.
+ (void)warnAboutScreenshot;

@end
