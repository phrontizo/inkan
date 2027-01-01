// INKMainViewController.m
#import "INKMainViewController.h"
#import "INKScanTransactionViewController.h"
#import "INKSyncMenuViewController.h"
#import "INKSettingsViewController.h"
#import "INKExportViewKeyViewController.h"
#import "../Crypto/INKWallet.h"
#import "../Theme/INKTheme.h"
#import "../Logo/INKSealView.h"
#import "../Storage/INKWalletStore.h"

@interface INKMainViewController ()
@property (nonatomic, strong) UIButton *connectBtn, *syncBtn;
@end

@implementation INKMainViewController

#pragma mark - Lifecycle

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"";
    self.view.backgroundColor = [INKTheme backgroundColor];
    // Hide the back button so users can't accidentally pop to unlock
    self.navigationItem.hidesBackButton = YES;

    CGRect bounds = self.view.bounds;
    CGFloat width  = bounds.size.width;
    CGFloat margin = 20.0;
    CGFloat usableW = width - margin * 2.0;

    // Top: Inkan seal logo
    INKSealView *seal = [[INKSealView alloc] initWithSize:INKSealSizeLarge];
    CGFloat sealDim = 64.0;
    seal.frame = CGRectMake((width - sealDim) / 2.0, 16, sealDim, sealDim);
    [self.view addSubview:seal];

    // Buttons centered below the seal
    CGFloat buttonH = 50.0;
    CGFloat buttonSpacingSecondary = 10.0;
    CGFloat groupTop = CGRectGetMaxY(seal.frame) + 24.0;

    UIButton *signBtn = [INKTheme primaryButtonWithTitle:@"Sign Transaction"];
    signBtn.frame = CGRectMake(margin, groupTop, usableW, buttonH);
    [signBtn addTarget:self action:@selector(signTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:signBtn];

    // "Connect to Cake Wallet" until the wallet is paired, then "Sync", in the
    // same place. This screen stays on the stack while the user pairs.
    CGRect frame = CGRectMake(margin, CGRectGetMaxY(signBtn.frame) + buttonSpacingSecondary + 8.0,
                              usableW, buttonH);
    self.connectBtn = [INKTheme primaryButtonWithTitle:@"Connect to Cake Wallet"];
    self.connectBtn.frame = frame;
    [self.connectBtn addTarget:self action:@selector(connectTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.connectBtn];

    self.syncBtn = [INKTheme secondaryButtonWithTitle:@"Sync with Cake Wallet"];
    self.syncBtn.frame = frame;
    [self.syncBtn addTarget:self action:@selector(syncTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.syncBtn];
    [self showConnectOrSync];

    UIButton *settingsBtn = [INKTheme secondaryButtonWithTitle:@"Settings"];
    settingsBtn.frame = CGRectMake(margin, CGRectGetMaxY(frame) + buttonSpacingSecondary, usableW, buttonH);
    [settingsBtn addTarget:self action:@selector(settingsTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:settingsBtn];

    if (self.attemptsBeforeUnlock > 0) {
        UILabel *label = [[UILabel alloc] init];
        label.text = [self textAboutEarlierAttempts];
        label.font = [UIFont boldSystemFontOfSize:13.0];
        label.textColor = [INKTheme dangerColor];
        label.textAlignment = NSTextAlignmentCenter;
        label.numberOfLines = 0;
        label.frame = CGRectMake(margin, CGRectGetMaxY(settingsBtn.frame) + 16.0, usableW, 68.0);
        [self.view addSubview:label];
    }
}

/// The unlock has just cleared the count, so nothing else tells the owner.
- (NSString *)textAboutEarlierAttempts {
    BOOL one = (self.attemptsBeforeUnlock == 1);
    return [NSString stringWithFormat:@"%ld wrong or interrupted passphrase attempt%@ before this unlock. "
        @"If %@ not yours, somebody has had this phone.",
        (long)self.attemptsBeforeUnlock, one ? @"" : @"s", one ? @"it was" : @"they were"];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self showConnectOrSync];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // For the first import or transaction, which would have to wait for it.
    [self.wallet completeSubaddressTableInBackground];
    if (self.attemptsWereShown) self.attemptsWereShown();
    self.attemptsWereShown = nil;
}

- (void)showConnectOrSync {
    BOOL hasConnected = [[NSUserDefaults standardUserDefaults] boolForKey:INKCakeConnectedKey];
    self.connectBtn.hidden = hasConnected;
    self.syncBtn.hidden = !hasConnected;
}

#pragma mark - Navigation

- (void)signTapped {
    INKScanTransactionViewController *vc = [[INKScanTransactionViewController alloc] init];
    vc.wallet = self.wallet;
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)connectTapped {
    INKExportViewKeyViewController *vc = [[INKExportViewKeyViewController alloc] init];
    vc.wallet = self.wallet;
    vc.restoreHeight = self.restoreHeight;
    vc.restoreHeightUnknown = self.restoreHeightUnknown;
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)syncTapped {
    INKSyncMenuViewController *vc = [[INKSyncMenuViewController alloc] init];
    vc.wallet = self.wallet;
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)settingsTapped {
    INKSettingsViewController *vc = [[INKSettingsViewController alloc] init];
    vc.walletAddress = self.walletAddress;
    vc.wallet = self.wallet;
    vc.restoreHeight = self.restoreHeight;
    vc.restoreHeightUnknown = self.restoreHeightUnknown;
    [self.navigationController pushViewController:vc animated:YES];
}

@end
