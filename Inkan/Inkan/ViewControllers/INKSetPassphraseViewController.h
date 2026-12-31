// INKSetPassphraseViewController.h
// Collects and confirms a passphrase then persists the wallet.
#import <UIKit/UIKit.h>

@interface INKSetPassphraseViewController : UIViewController

/// The mnemonic received from the previous screen.
@property (nonatomic, copy) NSString *mnemonic;

/// Cached derived keys from wallet creation (avoids re-derivation on unlock).
@property (nonatomic, copy) NSString *cachedAddress;
@property (nonatomic, copy) NSString *cachedViewKey;
@property (nonatomic, copy) NSString *cachedSpendKey;

/// The block a paired wallet starts scanning from; saved with the keys.
@property (nonatomic, assign) uint64_t restoreHeight;

/// YES when arriving from INKImportMnemonicViewController,
/// NO when arriving from INKCreateWalletViewController.
@property (nonatomic, assign) BOOL isImporting;

@end
