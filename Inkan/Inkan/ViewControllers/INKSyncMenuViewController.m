// INKSyncMenuViewController.m
#import "INKSyncMenuViewController.h"
#import "INKExportKeyImagesViewController.h"
#import "INKImportOutputsViewController.h"
#import "../Theme/INKTheme.h"
#import "../Storage/INKWalletStore.h"
#import "../Crypto/INKWallet.h"

@interface INKSyncMenuViewController ()
@property (nonatomic, strong) UIButton *exportBtn;
@end

@implementation INKSyncMenuViewController

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"Sync with Cake Wallet";
    self.view.backgroundColor = [INKTheme backgroundColor];

    CGRect bounds = self.view.bounds;
    CGFloat width  = bounds.size.width;
    CGFloat height = bounds.size.height;
    CGFloat margin = 20.0;
    CGFloat usableW = width - margin * 2.0;

    // Subtitle
    UILabel *subtitleLabel = [[UILabel alloc] init];
    subtitleLabel.text = @"Keep your view-only wallet in sync";
    subtitleLabel.font = [INKTheme bodyFont];
    subtitleLabel.textColor = [INKTheme subtitleColor];
    subtitleLabel.textAlignment = NSTextAlignmentCenter;
    subtitleLabel.numberOfLines = 0;
    subtitleLabel.frame = CGRectMake(margin, 80.0, usableW, 40.0);
    [self.view addSubview:subtitleLabel];

    // Explanation section
    UILabel *stepLabel = [[UILabel alloc] init];
    stepLabel.text =
        @"1. Import Outputs from Cake Wallet\n"
         "2. Export Key Images back to Cake Wallet (after step 1)";
    stepLabel.font = [UIFont systemFontOfSize:13.0];
    stepLabel.textColor = [INKTheme subtitleColor];
    stepLabel.numberOfLines = 0;
    stepLabel.textAlignment = NSTextAlignmentCenter;
    CGSize stepSize = [stepLabel sizeThatFits:CGSizeMake(usableW, CGFLOAT_MAX)];
    stepLabel.frame = CGRectMake(margin,
                                  CGRectGetMaxY(subtitleLabel.frame) + 12.0,
                                  usableW, stepSize.height);
    [self.view addSubview:stepLabel];

    // Buttons
    CGFloat buttonH  = 50.0;
    CGFloat groupTop = height * 0.42;

    UIButton *importBtn = [INKTheme primaryButtonWithTitle:@"Import Outputs"];
    importBtn.frame = CGRectMake(margin, groupTop, usableW, buttonH);
    [importBtn addTarget:self action:@selector(importTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:importBtn];

    self.exportBtn = [INKTheme secondaryButtonWithTitle:@"Export Key Images"];
    self.exportBtn.frame = CGRectMake(margin,
                                      CGRectGetMaxY(importBtn.frame) + 12.0,
                                      usableW, buttonH);
    [self.exportBtn addTarget:self action:@selector(exportTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.exportBtn];

    // Last synced label
    UILabel *syncedLabel = [[UILabel alloc] init];
    syncedLabel.text = [self lastSyncedText];
    syncedLabel.font = [UIFont systemFontOfSize:12.0];
    syncedLabel.textColor = [INKTheme subtitleColor];
    syncedLabel.textAlignment = NSTextAlignmentCenter;
    syncedLabel.frame = CGRectMake(0.0, height - 64.0 - 48.0, width, 24.0);
    [self.view addSubview:syncedLabel];
}

/// After an unlock the wallet knows no outputs, and so no key images either.
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.exportBtn.enabled = self.wallet.outputsImported;
    self.exportBtn.alpha = self.exportBtn.enabled ? 1.0 : 0.4;
}

- (void)exportTapped {
    INKExportKeyImagesViewController *vc = [[INKExportKeyImagesViewController alloc] init];
    vc.wallet = self.wallet;
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)importTapped {
    INKImportOutputsViewController *vc = [[INKImportOutputsViewController alloc] init];
    vc.wallet = self.wallet;
    [self.navigationController pushViewController:vc animated:YES];
}

- (NSString *)lastSyncedText {
    NSDate *lastSync = [[NSUserDefaults standardUserDefaults] objectForKey:INKLastSyncedTimestampKey];
    if (!lastSync) return @"Last synced: Never";

    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateStyle = NSDateFormatterMediumStyle;
    fmt.timeStyle = NSDateFormatterShortStyle;
    return [NSString stringWithFormat:@"Last synced: %@", [fmt stringFromDate:lastSync]];
}

@end
