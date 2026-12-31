// INKWelcomeViewController.m
#import "INKWelcomeViewController.h"
#import "INKCreateWalletViewController.h"
#import "INKImportMnemonicViewController.h"
#import "../Theme/INKTheme.h"
#import "../Logo/INKSealView.h"

@implementation INKWelcomeViewController

- (void)viewDidLoad {
    [super viewDidLoad];

    self.view.backgroundColor = [INKTheme backgroundColor];
    self.navigationItem.title = @"";

    CGRect bounds = self.view.bounds;
    CGFloat width = bounds.size.width;
    CGFloat height = bounds.size.height;

    // Seal — at the top, so that the text below it ends above the buttons
    INKSealView *seal = [[INKSealView alloc] initWithSize:INKSealSizeLarge];
    CGFloat sealDim = 100.0;
    seal.frame = CGRectMake((width - sealDim) / 2.0, 24.0, sealDim, sealDim);
    [self.view addSubview:seal];

    // "INKAN" title
    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.text = @"INKAN";
    titleLabel.font = [UIFont boldSystemFontOfSize:34.0];
    titleLabel.textColor = [INKTheme textColor];
    titleLabel.textAlignment = NSTextAlignmentCenter;
    // Letter spacing via attributed string
    NSMutableAttributedString *attrTitle =
        [[NSMutableAttributedString alloc] initWithString:@"INKAN"];
    if (attrTitle.length > 1) {
        [attrTitle addAttribute:NSKernAttributeName
                          value:@8.0
                          range:NSMakeRange(0, attrTitle.length - 1)];
    }
    [attrTitle addAttribute:NSFontAttributeName
                      value:[UIFont boldSystemFontOfSize:34.0]
                      range:NSMakeRange(0, attrTitle.length)];
    [attrTitle addAttribute:NSForegroundColorAttributeName
                      value:[INKTheme textColor]
                      range:NSMakeRange(0, attrTitle.length)];
    titleLabel.attributedText = attrTitle;
    titleLabel.frame = CGRectMake(0.0, CGRectGetMaxY(seal.frame) + 24.0, width, 44.0);
    [self.view addSubview:titleLabel];

    // Subtitle
    UILabel *subtitleLabel = [[UILabel alloc] init];
    subtitleLabel.text = @"Air-gapped Monero signer";
    subtitleLabel.font = [INKTheme bodyFont];
    subtitleLabel.textColor = [INKTheme subtitleColor];
    subtitleLabel.textAlignment = NSTextAlignmentCenter;
    subtitleLabel.frame = CGRectMake(0.0, CGRectGetMaxY(titleLabel.frame) + 8.0, width, 30.0);
    [self.view addSubview:subtitleLabel];

    // Buttons anchored near bottom
    CGFloat buttonH = 50.0;
    CGFloat margin = 20.0;
    CGFloat buttonW = width - margin * 2.0;
    // Account for nav bar (44) + status bar (20) = 64pt of chrome
    CGFloat bottomAnchor = height - 80.0;

    UIButton *importBtn = [INKTheme secondaryButtonWithTitle:@"Import from Mnemonic"];
    importBtn.frame = CGRectMake(margin, bottomAnchor - buttonH, buttonW, buttonH);
    [importBtn addTarget:self
                  action:@selector(importTapped)
        forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:importBtn];

    UIButton *createBtn = [INKTheme primaryButtonWithTitle:@"Create New Wallet"];
    createBtn.frame = CGRectMake(margin, CGRectGetMinY(importBtn.frame) - buttonH - 12.0, buttonW, buttonH);
    [createBtn addTarget:self
                  action:@selector(createTapped)
        forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:createBtn];
}

- (void)createTapped {
    INKCreateWalletViewController *vc = [[INKCreateWalletViewController alloc] init];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)importTapped {
    INKImportMnemonicViewController *vc = [[INKImportMnemonicViewController alloc] init];
    [self.navigationController pushViewController:vc animated:YES];
}

@end
