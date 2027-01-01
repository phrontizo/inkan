// INKExportViewKeyViewController.h
#import <UIKit/UIKit.h>

@class INKWallet;

@interface INKExportViewKeyViewController : UIViewController
/// The live wallet to pair. Its view key is read when the screen opens. The string
/// is erased once the QR code has been drawn; the code itself holds the key too.
@property (nonatomic, strong) INKWallet *wallet;
/// Or, for a new wallet that has not been unlocked yet, its 25-word mnemonic. This
/// screen takes it over and overwrites it once the keys are derived.
@property (nonatomic, strong) NSMutableString *mnemonic;
/// The wallet's stored restore height: the block Cake Wallet starts scanning from.
@property (nonatomic, assign) uint64_t restoreHeight;
/// YES if the stored height could not be read. restoreHeight is then 0, and the
/// pairing screen says that it is not the stored one.
@property (nonatomic, assign) BOOL restoreHeightUnknown;
@end
