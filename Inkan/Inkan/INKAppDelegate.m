// INKAppDelegate.m
#import "INKAppDelegate.h"
#import "Theme/INKTheme.h"
#import "Utilities/INKBackgroundTime.h"
#import "Utilities/INKScreenAwake.h"
#import "Storage/INKWalletStore.h"
#import "ViewControllers/INKWelcomeViewController.h"
#import "ViewControllers/INKUnlockViewController.h"
#import "ViewControllers/INKMainViewController.h"
#import "ViewControllers/INKMnemonicBackupViewController.h"
#import "ViewControllers/INKSettingsViewController.h"
#import "ViewControllers/INKNavigationController.h"
#import "Crypto/INKWallet.h"

NSString *const INKAppWillLockNotification = @"INKAppWillLockNotification";

static NSTimeInterval const kIdleTimeBeforeLock = 5.0 * 60.0;
static NSTimeInterval const kLookEvery = 5.0;

@interface INKAppDelegate () <UIAlertViewDelegate>
@property (nonatomic, strong) NSTimer *idleTimer;
/// When the app last had a reason not to lock, as -now has it.
@property (nonatomic, assign) NSTimeInterval idleSince;
/// The question about an unconfirmed backup, until it has been answered.
@property (nonatomic, strong) UIAlertView *backupQuestion;
@end

@implementation INKAppDelegate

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

    // Shaking the phone would offer to bring back words that have been deleted.
    application.applicationSupportsShakeToEdit = NO;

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

    self.idleTimer = [NSTimer timerWithTimeInterval:kLookEvery target:self selector:@selector(lockIfIdle)
                                           userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.idleTimer forMode:NSRunLoopCommonModes];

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
    [self somebodyIsThere];
}

- (void)applicationDidEnterBackground:(UIApplication *)application {
    [INKScreenAwake stopAll]; // an unlock screen will replace what needed it
    [self closeBackupQuestion];
    [self closeTheWallet:application];
}

- (void)closeTheWallet:(UIApplication *)application {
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
    [self showTheUnlockScreen];
}

- (void)showTheUnlockScreen {
    if ([self.walletStore walletExists]) {
        INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
        self.navigationController.viewControllers = @[unlock];
    }
}

#pragma mark - The lock after five minutes without a touch

- (NSTimeInterval)now {
    return [NSProcessInfo processInfo].systemUptime; // no clock can change it
}

- (void)somebodyIsThere {
    self.idleSince = [self now];
}

/// Called every few seconds. Without this, a phone whose Auto-Lock is off would leave
/// the wallet open to anybody, or the words of a new one on the screen.
- (void)lockIfIdle {
    if (![self hasSomethingToLock] || [self isBusy]) {
        [self somebodyIsThere]; // the five minutes begin when that ends
        return;
    }
    if ([self now] - self.idleSince < kIdleTimeBeforeLock) return;
    [[NSNotificationCenter defaultCenter] postNotificationName:INKAppWillLockNotification object:self];
    [self closeBackupQuestion];
    [self closeTheWallet:[UIApplication sharedApplication]];
    [self showTheUnlockScreen];
}

/// The main screen stays below all that an unlocked app shows, and the screen with the
/// words of a new wallet below its first pairing code. That wallet is stored already.
/// Before that a lock would lose it, or the words the user has typed.
- (BOOL)hasSomethingToLock {
    for (UIViewController *vc in self.navigationController.viewControllers) {
        if ([vc isKindOfClass:[INKMainViewController class]]
            || [vc isKindOfClass:[INKMnemonicBackupViewController class]]) return YES;
    }
    return NO;
}

/// Whether there is something that a lock would interrupt.
- (BOOL)isBusy {
    // The camera, a code or the 25 words: for 10 minutes at most, unless it is work.
    if ([INKScreenAwake isAwake] || [INKWallet isWorking]) return YES;
    for (UIViewController *vc in self.navigationController.viewControllers) {
        if ([vc isKindOfClass:[INKSettingsViewController class]] && [(INKSettingsViewController *)vc isWorking]) return YES;
    }
    return NO;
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
    self.backupQuestion = alert;
    [alert show];
}

/// Nobody but the owner may answer it, so it must not stay above the unlock screen.
/// The next unlock asks again.
- (void)closeBackupQuestion {
    UIAlertView *alert = self.backupQuestion;
    self.backupQuestion = nil;
    alert.delegate = nil;
    [alert dismissWithClickedButtonIndex:alert.cancelButtonIndex animated:NO];
}

- (void)alertView:(UIAlertView *)alertView clickedButtonAtIndex:(NSInteger)buttonIndex {
    self.backupQuestion = nil;
    if (buttonIndex == alertView.cancelButtonIndex) return;
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:INKBackupUnconfirmedKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

@end
