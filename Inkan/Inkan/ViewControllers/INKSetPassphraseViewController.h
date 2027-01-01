// INKSetPassphraseViewController.h
// Collects and confirms a passphrase then persists the wallet.
#import <UIKit/UIKit.h>

@interface INKSetPassphraseViewController : UIViewController

/// The mnemonic received from the previous screen. This screen takes over the seed
/// and the keys, not copies of them, and overwrites them once the wallet is saved or
/// the screen is left. The backup screen gets the seed of a new wallet.
@property (nonatomic, strong) NSMutableString *mnemonic;

/// Cached derived keys from wallet creation (avoids re-derivation on unlock).
@property (nonatomic, copy) NSString *cachedAddress;
@property (nonatomic, strong) NSMutableString *cachedViewKey;
@property (nonatomic, strong) NSMutableString *cachedSpendKey;

/// The block a paired wallet starts scanning from; saved with the keys.
@property (nonatomic, assign) uint64_t restoreHeight;

/// YES when arriving from INKImportMnemonicViewController,
/// NO when arriving from INKCreateWalletViewController.
@property (nonatomic, assign) BOOL isImporting;

@end
