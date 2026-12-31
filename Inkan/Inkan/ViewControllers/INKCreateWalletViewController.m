// INKCreateWalletViewController.m
#import "INKCreateWalletViewController.h"
#import "INKSetPassphraseViewController.h"
#import "../Theme/INKTheme.h"
#import "../Crypto/INKWallet.h"
#import "../Utilities/INKBackgroundTime.h"
#import "../Utilities/INKSecurityUtils.h"
// Written by build-app.sh. An Xcode build defines the same macros itself (project.yml).
#if __has_include("../Crypto/INKBuildConfig.h")
#import "../Crypto/INKBuildConfig.h"
#endif

@interface INKCreateWalletViewController ()
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UILabel *statusLabel;
@end

@implementation INKCreateWalletViewController

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"New Wallet";
    self.view.backgroundColor = [INKTheme backgroundColor];

    CGRect bounds = self.view.bounds;
    CGFloat width = bounds.size.width;
    CGFloat midY = bounds.size.height / 2.0;

    self.spinner = [[UIActivityIndicatorView alloc]
                    initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhiteLarge];
    self.spinner.center = CGPointMake(width / 2.0, midY - 30.0);
    self.spinner.hidesWhenStopped = YES;
    [self.view addSubview:self.spinner];

    self.statusLabel = [[UILabel alloc] init];
    self.statusLabel.text = @"Generating wallet…";
    self.statusLabel.font = [INKTheme bodyFont];
    self.statusLabel.textColor = [INKTheme subtitleColor];
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusLabel.frame = CGRectMake(0.0, midY + 10.0, width, 30.0);
    [self.view addSubview:self.statusLabel];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self.spinner startAnimating];
    // Simulate generation delay then advance
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self finishGeneration];
    });
}

- (void)finishGeneration {
    // Run wallet creation on a thread with a larger stack (4MB).
    // monero_c's crypto operations overflow the 512KB a thread gets by default
    // on iPhone 4.
    NSThread *genThread = [[NSThread alloc] initWithTarget:self
                                                  selector:@selector(generateWalletOnThread:)
                                                    object:[INKBackgroundTime beginIn:[UIApplication sharedApplication]]];
    genThread.stackSize = 4 * 1024 * 1024;  // 4MB
    [genThread start];
}

/// `giveTimeBack` is called once the wallet is closed.
- (void)generateWalletOnThread:(void (^)(void))giveTimeBack {
    @autoreleasepool {
    INKWallet *wallet = [[INKWallet alloc] initNewWalletWithPassword:@""];
    // mutableCopy ensures INKZeroString can overwrite the backing buffer.
    // wallet properties return immutable NSString via [NSString stringWithUTF8String:];
    // without mutableCopy, INKZeroString would be a no-op (issue 530).
    NSMutableString *mnemonic = [wallet.mnemonic mutableCopy];
    NSString *address = wallet.primaryAddress;
    NSMutableString *viewKey = [wallet.secretViewKey mutableCopy];
    NSMutableString *spendKey = [wallet.secretSpendKey mutableCopy];
    [wallet close];
    giveTimeBack();

    dispatch_async(dispatch_get_main_queue(), ^{
        [self.spinner stopAnimating];

        if (!mnemonic || mnemonic.length == 0) {
            self.statusLabel.text = @"Error: wallet generation failed";
            self.statusLabel.textColor = [INKTheme dangerColor];
            // Zero any key material that was extracted before the failure check
            INKZeroString(mnemonic);
            INKZeroString(viewKey);
            INKZeroString(spendKey);
            return;
        }

        self.statusLabel.text = @"Done";

        INKSetPassphraseViewController *vc = [[INKSetPassphraseViewController alloc] init];
        vc.mnemonic = mnemonic;       // copy property — makes independent copy
        vc.cachedAddress = address;
        vc.cachedViewKey = viewKey;    // copy property — makes independent copy
        vc.cachedSpendKey = spendKey;  // copy property — makes independent copy
        // Nothing can have been paid to a new wallet before this app was built.
        // Saved with the wallet, so a later app version does not move it.
        vc.restoreHeight = INK_BUILD_RESTORE_HEIGHT;
        vc.isImporting = NO;
        [self.navigationController pushViewController:vc animated:YES];

        // Zero the block-captured key material now that the copy-properties
        // hold independent copies. Prevents sensitive strings from lingering
        // in freed heap memory after the block is released.
        INKZeroString(mnemonic);
        INKZeroString(viewKey);
        INKZeroString(spendKey);
    });
    }
}

@end
