// INKBackgroundTime.m
#import "INKBackgroundTime.h"

@implementation INKBackgroundTime

+ (void (^)(void))beginIn:(UIApplication *)application {
    __block BOOL ended = NO;
    __block UIBackgroundTaskIdentifier task = 0;
    void (^end)(void) = ^{  // on the main thread, as is the handler
        if (ended) return;
        ended = YES;
        [application endBackgroundTask:task];
    };
    task = [application beginBackgroundTaskWithExpirationHandler:end];
    return [^{ dispatch_async(dispatch_get_main_queue(), end); } copy];
}

@end
