// INKSettingsViewController.h
// Wallet settings: view seed, export view key, change passphrase, wipe.
#import <UIKit/UIKit.h>

@class INKWallet;

@interface INKSettingsViewController : UIViewController
@property (nonatomic, copy) NSString *walletAddress;
/// The live wallet, from which the pairing screen reads the view key.
@property (nonatomic, strong) INKWallet *wallet;
/// The wallet's stored restore height, for the pairing QR code.
@property (nonatomic, assign) uint64_t restoreHeight;
/// YES if the stored height could not be read. restoreHeight is then 0, and the
/// pairing screen says that it is not the stored one.
@property (nonatomic, assign) BOOL restoreHeightUnknown;
/// YES while a passphrase is checked or a changed one is saved.
@property (nonatomic, readonly) BOOL isWorking;
@end
