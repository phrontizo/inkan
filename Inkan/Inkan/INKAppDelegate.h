#import <UIKit/UIKit.h>
#import "Storage/INKWalletStore.h"

/// Posted just before the unlock screen replaces the others because nobody has touched
/// the screen. A screen then does what it does when the app goes to the background.
extern NSString *const INKAppWillLockNotification;

@interface INKAppDelegate : UIResponder <UIApplicationDelegate>
@property (strong, nonatomic) UIWindow *window;
@property (strong, nonatomic) UINavigationController *navigationController;
@property (strong, nonatomic) INKWalletStore *walletStore;

/// Starts the five minutes again after which the app locks.
- (void)somebodyIsThere;

/// Call this after an unlock. Asks the user to check the backup of a new wallet
/// that was never confirmed (see INKBackupUnconfirmedKey).
- (void)askAboutUnconfirmedBackup;
@end
