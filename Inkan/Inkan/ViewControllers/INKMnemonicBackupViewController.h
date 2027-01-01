// INKMnemonicBackupViewController.h
// Shows the 25-word mnemonic for the user to write down before proceeding.
#import <UIKit/UIKit.h>

@interface INKMnemonicBackupViewController : UIViewController

/// The mnemonic to display. This screen takes it over: it hands it on to the pairing
/// screen, or overwrites it when it is left.
@property (nonatomic, strong) NSMutableString *mnemonic;

/// The wallet's restore height, passed on to the pairing screen.
@property (nonatomic, assign) uint64_t restoreHeight;

@end
