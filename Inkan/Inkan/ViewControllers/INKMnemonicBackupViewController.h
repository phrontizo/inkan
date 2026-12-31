// INKMnemonicBackupViewController.h
// Shows the 25-word mnemonic for the user to write down before proceeding.
#import <UIKit/UIKit.h>

@interface INKMnemonicBackupViewController : UIViewController

/// The mnemonic to display.  Backed by NSMutableData so the UTF-8 bytes
/// can be securely zeroed when no longer needed.
@property (nonatomic, readonly) NSString *mnemonic;

/// Set the mnemonic (copies UTF-8 bytes into a zeroable buffer).
- (void)setMnemonic:(NSString *)mnemonic;

/// The wallet's restore height, passed on to the pairing screen.
@property (nonatomic, assign) uint64_t restoreHeight;

@end
