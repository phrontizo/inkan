#import <UIKit/UIKit.h>

/// Asks iOS not to suspend the app, should it go to the background, until some work
/// is done that leaves secret keys in memory if it is broken off.
@interface INKBackgroundTime : NSObject

/// Call this on the main thread before the work begins, and the block it returns, on
/// any thread, when the work has ended. If iOS says first that the time has run out,
/// it is given back then: iOS ends an app that keeps it. Calling the block again does
/// nothing.
+ (void (^)(void))beginIn:(UIApplication *)application;

@end
