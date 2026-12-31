// INKAppDelegate.m
#import "INKAppDelegate.h"
#import "Theme/INKTheme.h"
#import "Utilities/INKBackgroundTime.h"
#import "Utilities/INKScreenAwake.h"
#import "Storage/INKWalletStore.h"
#import "ViewControllers/INKWelcomeViewController.h"
#import "ViewControllers/INKUnlockViewController.h"
#import "ViewControllers/INKMainViewController.h"
#import "ViewControllers/INKNavigationController.h"
#import "Crypto/INKWallet.h"

static BOOL sInkanDidCopyToClipboard = NO;

@interface INKAppDelegate () <UIAlertViewDelegate>
@end

@implementation INKAppDelegate

+ (void)setDidCopyToClipboard {
    sInkanDidCopyToClipboard = YES;
}

+ (BOOL)didCopyToClipboard {
    return sInkanDidCopyToClipboard;
}

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {

    // Remove the wallet files left by a process that died with a wallet open
    // (a crash inside monero_c, a kill by the system, power loss). This version
    // writes none. Keep this the first thing the launch does.
    [INKWallet removeLeftoverTemporaryWalletFiles];

    // Set up the shared wallet store backed by the app's Documents directory.
    NSString *documents = [NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    self.walletStore = [[INKWalletStore alloc] initWithDirectory:documents];

    // Build the window.
    self.window = [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
    self.window.backgroundColor = [INKTheme backgroundColor];

    // Pick the root view controller based on whether a wallet already exists.
    UIViewController *rootVC;
    if ([self.walletStore walletExists]) {
        rootVC = [[INKUnlockViewController alloc] init];
    } else {
        rootVC = [[INKWelcomeViewController alloc] init];
    }

    self.navigationController =
        [[INKNavigationController alloc] initWithRootViewController:rootVC];

    // A swipe from the edge that is broken off leaves a screen that has already
    // stopped its camera and erased its secrets. Every screen has a Back button.
    self.navigationController.interactivePopGestureRecognizer.enabled = NO;

    // Apply branded navigation-bar styling.
    [INKTheme styleNavigationBar:self.navigationController.navigationBar];

    self.window.rootViewController = self.navigationController;
    [self.window makeKeyAndVisible];

    return YES;
}

- (void)applicationWillResignActive:(UIApplication *)application {
    // Add privacy overlay to hide sensitive content from the task switcher screenshot.
    // On a jailbroken device, these screenshots are stored in a known filesystem path.
    if (self.window) {
        UIView *privacy = [[UIView alloc] initWithFrame:self.window.bounds];
        privacy.backgroundColor = [INKTheme backgroundColor];
        privacy.tag = 9999;
        [self.window addSubview:privacy];
    }
}

- (void)applicationDidBecomeActive:(UIApplication *)application {
    UIView *privacy = [self.window viewWithTag:9999];
    [privacy removeFromSuperview];
}

- (void)applicationDidEnterBackground:(UIApplication *)application {
    [INKScreenAwake stopAll]; // an unlock screen will replace what needed it

    // Clear clipboard only if Inkan placed content there (avoid wiping unrelated items).
    if (sInkanDidCopyToClipboard) {
        [[UIPasteboard generalPasteboard] setItems:@[]];
        sInkanDidCopyToClipboard = NO;
    }

    // Closes the wallet, which erases its secret keys. Otherwise they stay in the memory
    // of the suspended app until somebody comes back to it. A wallet that is still being
    // unlocked is closed by INKUnlockViewController.
    //
    // This must not wait for a monero_c call under way (signing, for example): iOS ends
    // an app that takes more than about five seconds to go to the background. The wallet
    // is closed as soon as that call ends (Issue 504), and iOS is asked not to suspend
    // the app before that.
    for (UIViewController *vc in self.navigationController.viewControllers) {
        if ([vc isKindOfClass:[INKMainViewController class]]) {
            INKWallet *wallet = ((INKMainViewController *)vc).wallet;
            if (wallet) [wallet requestCloseThen:[INKBackgroundTime beginIn:application]];
        }
    }
}

- (void)applicationWillEnterForeground:(UIApplication *)application {
    if ([self.walletStore walletExists]) {
        INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
        self.navigationController.viewControllers = @[unlock];
    }
}

#pragma mark - Unconfirmed backup

- (void)askAboutUnconfirmedBackup {
    if (![[NSUserDefaults standardUserDefaults] boolForKey:INKBackupUnconfirmedKey]) return;
    // This object is the delegate because it outlives every screen (iOS 7 does
    // not clear the delegate of an alert).
    UIAlertView *alert = [[UIAlertView alloc]
        initWithTitle:@"Backup"
              message:@"You have not confirmed that you wrote down the 25 words. "
                      @"They are under Settings, View Mnemonic Seed."
             delegate:self
    cancelButtonTitle:@"Later"
    otherButtonTitles:@"I have them", nil];
    [alert show];
}

- (void)alertView:(UIAlertView *)alertView clickedButtonAtIndex:(NSInteger)buttonIndex {
    if (buttonIndex == alertView.cancelButtonIndex) return;
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:INKBackupUnconfirmedKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

@end
