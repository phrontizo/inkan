#import <UIKit/UIKit.h>
#import "Storage/INKWalletStore.h"

@interface INKAppDelegate : UIResponder <UIApplicationDelegate>
@property (strong, nonatomic) UIWindow *window;
@property (strong, nonatomic) UINavigationController *navigationController;
@property (strong, nonatomic) INKWalletStore *walletStore;

/// Call this whenever Inkan copies data to the system pasteboard.
/// applicationDidEnterBackground: will only clear the clipboard when this flag is set.
+ (void)setDidCopyToClipboard;

/// Returns YES if Inkan has copied to the clipboard since the last clear. Exposed for tests.
+ (BOOL)didCopyToClipboard;

/// Call this after an unlock. Asks the user to check the backup of a new wallet
/// that was never confirmed (see INKBackupUnconfirmedKey).
- (void)askAboutUnconfirmedBackup;
@end
