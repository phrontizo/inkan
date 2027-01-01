// INKMainViewController.h
// Main menu shown after successful unlock.
#import <UIKit/UIKit.h>

@class INKWallet;

@interface INKMainViewController : UIViewController

/// The primary Monero address for this wallet. Set before pushing.
@property (nonatomic, copy) NSString *walletAddress;

/// The live wallet instance (for signing, key export, etc.). Screens that need
/// the view key read it from here when they need it; this one keeps no copy.
@property (nonatomic, strong) INKWallet *wallet;

/// The wallet's stored restore height, for the pairing QR code.
@property (nonatomic, assign) uint64_t restoreHeight;
/// YES if the stored height could not be read. restoreHeight is then 0, and the
/// pairing screen says that it is not the stored one.
@property (nonatomic, assign) BOOL restoreHeightUnknown;

/// How many wrong or interrupted passphrases were counted before the one that
/// opened the wallet, and no main screen has shown yet. Set before pushing.
@property (nonatomic, assign) NSInteger attemptsBeforeUnlock;
/// Called once, when this screen has appeared with that number.
@property (nonatomic, copy) void (^attemptsWereShown)(void);

@end
