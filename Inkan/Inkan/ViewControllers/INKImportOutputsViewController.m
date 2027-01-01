// INKImportOutputsViewController.m
#import "INKImportOutputsViewController.h"
#import "../Theme/INKTheme.h"
#import "../Utilities/INKScreenAwake.h"
#import "../QR/INKQRScannerController.h"
#import "../Crypto/INKWallet.h"
#import "../Storage/INKWalletStore.h"
#import <objc/runtime.h>

static const void *kOverlayKey = &kOverlayKey;

@interface INKImportOutputsViewController () <INKQRScannerDelegate>
@property (nonatomic, strong) INKQRScannerController *scanner;
@property (nonatomic, strong) UIView                 *targetingFrame;
@property (nonatomic, strong) UILabel                *instructionLabel;
@property (nonatomic, strong) UIProgressView         *progressBar;
@property (nonatomic, strong) UILabel                *statusLabel;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, assign) BOOL                    completed;
@end

@implementation INKImportOutputsViewController

+ (NSString *)messageForImportError:(NSString *)error {
    if ([error rangeOfString:@"export_outputs all"].length > 0) {
        return @"In Cake Wallet, choose Outputs (all), then scan again.";
    }
    NSString *message = [INKWallet scanningAgainMayHelpAfter:error]
        ? @"Could not import outputs. Please try scanning again." : @"Could not import outputs.";
    return error.length > 0 ? [NSString stringWithFormat:@"%@\n\n%@", message, error] : message;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"Import Outputs";
    self.view.backgroundColor = [UIColor blackColor];

    // Child scanner
    self.scanner = [[INKQRScannerController alloc] init];
    self.scanner.delegate = self;
    [self addChildViewController:self.scanner];
    self.scanner.view.frame = self.view.bounds;
    [self.view addSubview:self.scanner.view];
    [self.scanner didMoveToParentViewController:self];

    CGRect bounds = self.view.bounds;
    CGFloat width  = bounds.size.width;
    CGFloat height = bounds.size.height;
    CGFloat margin = 20.0;
    // The status and navigation bars take 64 points, but only after this.
    CGFloat usableH = height - 64.0;

    // Targeting frame overlay
    CGFloat frameSize = width * 0.65;
    CGFloat frameX = (width - frameSize) / 2.0;
    CGFloat frameY = (height - frameSize) / 2.0 - 30.0;
    self.targetingFrame = [[UIView alloc] initWithFrame:
        CGRectMake(frameX, frameY, frameSize, frameSize)];
    self.targetingFrame.backgroundColor = [UIColor clearColor];
    self.targetingFrame.layer.borderColor = [INKTheme accentColor].CGColor;
    self.targetingFrame.layer.borderWidth = 2.5;
    self.targetingFrame.layer.cornerRadius = 6.0;
    [self.view addSubview:self.targetingFrame];

    // Instruction label
    self.instructionLabel = [[UILabel alloc] init];
    self.instructionLabel.font = [UIFont systemFontOfSize:14.0];
    self.instructionLabel.textAlignment = NSTextAlignmentCenter;
    self.instructionLabel.numberOfLines = 2;
    self.instructionLabel.frame = CGRectMake(margin,
                                             CGRectGetMinY(self.targetingFrame.frame) - 52.0,
                                             width - margin * 2.0, 40.0);
    [self.view addSubview:self.instructionLabel];
    [self showInstruction];

    // Progress bar
    self.progressBar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    self.progressBar.progress = 0.0;
    self.progressBar.progressTintColor = [INKTheme accentColor];
    self.progressBar.trackTintColor = [[UIColor whiteColor] colorWithAlphaComponent:0.2];
    self.progressBar.frame = CGRectMake(margin, usableH - 60.0, width - margin * 2.0, 4.0);
    [self.view addSubview:self.progressBar];

    // Status label
    self.statusLabel = [[UILabel alloc] init];
    self.statusLabel.text = @"Scanning…";
    self.statusLabel.font = [UIFont systemFontOfSize:12.0];
    self.statusLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.6];
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusLabel.frame = CGRectMake(0.0, CGRectGetMaxY(self.progressBar.frame) + 6.0, width, 18.0);
    [self.view addSubview:self.statusLabel];

    // While the outputs are imported
    self.spinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhiteLarge];
    self.spinner.center = self.targetingFrame.center;
    [self.view addSubview:self.spinner];
}

- (void)showInstruction {
    self.instructionLabel.text = @"Point at animated QR code from Cake Wallet";
    self.instructionLabel.textColor = [UIColor whiteColor];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [INKScreenAwake startFor:self];
    if (!self.completed) {
        [self.scanner startScanning];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [INKScreenAwake stopFor:self];
    [self.scanner stopScanning];
}

#pragma mark - INKQRScannerDelegate

- (void)scannerDidDetectQRCode:(NSString *)content {
    (void)content;
}

- (void)scannerDidCompleteURPayload:(NSString *)fullPayload {
    [self.scanner stopScanning];
    self.completed = YES;
    self.statusLabel.text = @"Importing outputs…";
    [self.spinner startAnimating];

    // Run importOutputsUR: on a 4MB-stack thread (monero_c overflows the 512KB default)
    NSThread *t = [[NSThread alloc] initWithTarget:self
                                          selector:@selector(importOutputsWork:)
                                            object:fullPayload];
    t.stackSize = 4 * 1024 * 1024;
    [t start];
}

- (void)importOutputsWork:(NSString *)payload {
    @autoreleasepool {
    BOOL success = [self.wallet importOutputsUR:payload];
    NSString *error = success ? nil : [self.wallet lastError];

    dispatch_async(dispatch_get_main_queue(), ^{
        [self.spinner stopAnimating];
        if (success) {
            // Record sync timestamp only on success
            [[NSUserDefaults standardUserDefaults] setObject:[NSDate date] forKey:INKLastSyncedTimestampKey];
            [[NSUserDefaults standardUserDefaults] synchronize];
            [self showSuccessMessage];
        } else {
            [self showFailureMessage:error];
        }
    });
    }
}

- (void)scannerDidRefuseTooManyParts {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.instructionLabel.text = INKTooManyPartsMessage;
        self.instructionLabel.textColor = [INKTheme accentColor];
    });
}

- (void)scannerDidUpdateProgress:(float)progress {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self showInstruction]; // in place of INKTooManyPartsMessage
        [self.progressBar setProgress:progress animated:YES];
    });
}

#pragma mark - Success UI

- (void)showSuccessMessage {
    CGFloat width  = self.view.bounds.size.width;
    CGFloat height = self.view.bounds.size.height;
    CGFloat margin = 20.0;
    CGFloat usableW = width - margin * 2.0;

    UIView *overlay = [[UIView alloc] initWithFrame:self.view.bounds];
    overlay.backgroundColor = [INKTheme backgroundColor];
    overlay.alpha = 0.0;
    [self.view addSubview:overlay];

    UILabel *checkLabel = [[UILabel alloc] init];
    checkLabel.text = @"✓";
    checkLabel.font = [UIFont systemFontOfSize:64.0];
    checkLabel.textColor = [INKTheme accentColor];
    checkLabel.textAlignment = NSTextAlignmentCenter;
    checkLabel.frame = CGRectMake(0.0, height * 0.28, width, 80.0);
    [overlay addSubview:checkLabel];

    UILabel *successLabel = [[UILabel alloc] init];
    successLabel.text = @"Outputs Imported";
    successLabel.font = [UIFont boldSystemFontOfSize:22.0];
    successLabel.textColor = [INKTheme textColor];
    successLabel.textAlignment = NSTextAlignmentCenter;
    successLabel.frame = CGRectMake(0.0, CGRectGetMaxY(checkLabel.frame) + 12.0, width, 32.0);
    [overlay addSubview:successLabel];

    UILabel *noteLabel = [[UILabel alloc] init];
    noteLabel.text = @"Now export key images back to Cake Wallet.";
    noteLabel.font = [INKTheme bodyFont];
    noteLabel.textColor = [INKTheme subtitleColor];
    noteLabel.textAlignment = NSTextAlignmentCenter;
    noteLabel.numberOfLines = 0;
    CGSize noteSize = [noteLabel sizeThatFits:CGSizeMake(usableW, CGFLOAT_MAX)];
    noteLabel.frame = CGRectMake(margin,
                                  CGRectGetMaxY(successLabel.frame) + 10.0,
                                  usableW, noteSize.height);
    [overlay addSubview:noteLabel];

    UIButton *doneBtn = [INKTheme primaryButtonWithTitle:@"Done"];
    doneBtn.frame = CGRectMake(margin, height - 80.0, usableW, 50.0);
    [doneBtn addTarget:self action:@selector(doneTapped) forControlEvents:UIControlEventTouchUpInside];
    [overlay addSubview:doneBtn];

    [UIView animateWithDuration:0.3 animations:^{
        overlay.alpha = 1.0;
    }];
}

- (void)showFailureMessage:(NSString *)error {
    CGFloat width  = self.view.bounds.size.width;
    CGFloat height = self.view.bounds.size.height;
    CGFloat margin = 20.0;
    CGFloat usableW = width - margin * 2.0;

    UIView *overlay = [[UIView alloc] initWithFrame:self.view.bounds];
    overlay.backgroundColor = [INKTheme backgroundColor];
    overlay.alpha = 0.0;
    [self.view addSubview:overlay];

    UILabel *iconLabel = [[UILabel alloc] init];
    iconLabel.text = @"✗";
    iconLabel.font = [UIFont systemFontOfSize:64.0];
    iconLabel.textColor = [UIColor colorWithRed:0.85 green:0.2 blue:0.2 alpha:1.0];
    iconLabel.textAlignment = NSTextAlignmentCenter;
    iconLabel.frame = CGRectMake(0.0, height * 0.08, width, 80.0); // leaves room for a long reason
    [overlay addSubview:iconLabel];

    UILabel *failLabel = [[UILabel alloc] init];
    failLabel.text = @"Import Failed";
    failLabel.font = [UIFont boldSystemFontOfSize:22.0];
    failLabel.textColor = [INKTheme textColor];
    failLabel.textAlignment = NSTextAlignmentCenter;
    failLabel.frame = CGRectMake(0.0, CGRectGetMaxY(iconLabel.frame) + 12.0, width, 32.0);
    [overlay addSubview:failLabel];

    UILabel *noteLabel = [[UILabel alloc] init];
    noteLabel.text = [[self class] messageForImportError:error];
    noteLabel.font = [INKTheme bodyFont];
    noteLabel.textColor = [INKTheme subtitleColor];
    noteLabel.textAlignment = NSTextAlignmentCenter;
    noteLabel.numberOfLines = 0;
    CGSize noteSize = [noteLabel sizeThatFits:CGSizeMake(usableW, CGFLOAT_MAX)];
    noteLabel.frame = CGRectMake(margin,
                                  CGRectGetMaxY(failLabel.frame) + 10.0,
                                  usableW, noteSize.height);
    [overlay addSubview:noteLabel];

    UIButton *retryBtn = [INKTheme primaryButtonWithTitle:@"Try Again"];
    retryBtn.frame = CGRectMake(margin, height - 80.0, usableW, 50.0);
    [retryBtn addTarget:self action:@selector(retryTapped:) forControlEvents:UIControlEventTouchUpInside];
    [overlay addSubview:retryBtn];

    // Keep a strong reference to overlay so we can remove it on retry
    objc_setAssociatedObject(retryBtn, kOverlayKey, overlay, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    [UIView animateWithDuration:0.3 animations:^{
        overlay.alpha = 1.0;
    }];
}

- (void)retryTapped:(UIButton *)sender {
    UIView *overlay = objc_getAssociatedObject(sender, kOverlayKey);
    [overlay removeFromSuperview];
    self.completed = NO;
    [self.progressBar setProgress:0.0 animated:NO];
    self.statusLabel.text = @"Scanning…";
    [self.scanner startScanning];
}

- (void)doneTapped {
    [self.navigationController popViewControllerAnimated:YES];
}

@end
