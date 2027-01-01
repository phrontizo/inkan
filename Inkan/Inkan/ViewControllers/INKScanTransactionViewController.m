// INKScanTransactionViewController.m
// Handles the full Cake Wallet send flow: sync (outputs/key images) + sign.
// Auto-detects UR type and guides through both rounds via state machine.
#import "INKScanTransactionViewController.h"
#import "INKReviewTransactionViewController.h"
#import "INKImportOutputsViewController.h"
#import "../Theme/INKTheme.h"
#import "../Utilities/INKScreenAwake.h"
#import "../QR/INKQRScannerController.h"
#import "../QR/INKAnimatedQRView.h"
#import "../Crypto/INKWallet.h"
#import "../Storage/INKWalletStore.h"
#import <QuartzCore/QuartzCore.h>


typedef NS_ENUM(NSInteger, INKSignState) {
    INKSignStateScanAny,
    INKSignStateImportingOutputs,
    INKSignStateShowKeyImages,
    INKSignStateScanTX,
    INKSignStateFailed,          // shows failureMessage until the user goes on
};

@interface INKScanTransactionViewController () <INKQRScannerDelegate>
@property (nonatomic, strong) INKQRScannerController *scanner;
@property (nonatomic, strong) UIView                 *targetingFrame;
@property (nonatomic, strong) UILabel                *instructionLabel;
@property (nonatomic, strong) UILabel                *progressLabel;
@property (nonatomic, strong) CAShapeLayer           *progressRing;
@property (nonatomic, strong) CAShapeLayer           *trackLayer;
// ImportingOutputs state
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
// ShowKeyImages state
@property (nonatomic, strong) INKAnimatedQRView      *keyImagesQRView;
@property (nonatomic, strong) UILabel                *frameCounterLabel;
@property (nonatomic, strong) UIButton               *continueBtn;
@property (nonatomic, strong) NSTimer                *frameUpdateTimer;
// Failed state
@property (nonatomic, copy)   NSString               *failureMessage;
@property (nonatomic, strong) UIButton               *scanAgainBtn;
// State
@property (nonatomic, assign) INKSignState            currentState;
@property (nonatomic, assign) CGFloat                 usableH;
/// The instruction has given way to INKTooManyPartsMessage.
@property (nonatomic, assign) BOOL                    tooManyParts;
@end

@implementation INKScanTransactionViewController

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"Sign Transaction";
    self.view.backgroundColor = [UIColor blackColor];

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
    self.usableH = height - 64.0;

    // Targeting frame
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
    [self addCornerBracketsToView:self.targetingFrame];

    // Progress ring around targeting frame
    CGFloat ringInset = -10;
    CGRect ringRect = CGRectInset(self.targetingFrame.frame, ringInset, ringInset);
    CGPoint ringCenter = CGPointMake(CGRectGetMidX(ringRect), CGRectGetMidY(ringRect));
    CGFloat ringRadius = ringRect.size.width / 2.0;

    self.trackLayer = [CAShapeLayer layer];
    self.trackLayer.path = [UIBezierPath bezierPathWithArcCenter:ringCenter
                                                     radius:ringRadius
                                                 startAngle:-M_PI_2
                                                   endAngle:3 * M_PI_2
                                                  clockwise:YES].CGPath;
    self.trackLayer.fillColor = [UIColor clearColor].CGColor;
    self.trackLayer.strokeColor = [[UIColor whiteColor] colorWithAlphaComponent:0.15].CGColor;
    self.trackLayer.lineWidth = 4.0;
    [self.view.layer addSublayer:self.trackLayer];

    self.progressRing = [CAShapeLayer layer];
    self.progressRing.path = self.trackLayer.path;
    self.progressRing.fillColor = [UIColor clearColor].CGColor;
    self.progressRing.strokeColor = [INKTheme accentColor].CGColor;
    self.progressRing.lineWidth = 4.0;
    self.progressRing.lineCap = kCALineCapRound;
    self.progressRing.strokeEnd = 0.0;
    [self.view.layer addSublayer:self.progressRing];

    // Instruction; transitionToState: gives it its text and place
    self.instructionLabel = [[UILabel alloc] init];
    self.instructionLabel.font = [UIFont systemFontOfSize:13.0];
    self.instructionLabel.textColor = [UIColor whiteColor];
    self.instructionLabel.textAlignment = NSTextAlignmentCenter;
    self.instructionLabel.numberOfLines = 0;
    [self.view addSubview:self.instructionLabel];

    // Progress percentage below frame
    self.progressLabel = [[UILabel alloc] init];
    self.progressLabel.text = @"";
    self.progressLabel.font = [UIFont systemFontOfSize:12.0];
    self.progressLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.7];
    self.progressLabel.textAlignment = NSTextAlignmentCenter;
    self.progressLabel.frame = CGRectMake(0, CGRectGetMaxY(self.targetingFrame.frame) + 16, width, 18);
    [self.view addSubview:self.progressLabel];

    // Activity indicator (ImportingOutputs state — hidden initially)
    self.spinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhiteLarge];
    self.spinner.center = CGPointMake(width / 2.0, self.usableH / 2.0 - 20.0);
    self.spinner.hidesWhenStopped = YES;
    [self.view addSubview:self.spinner];

    // Animated QR view (ShowKeyImages state — hidden initially)
    CGFloat qrSize = MIN(width - 40.0, self.usableH - 130.0);
    self.keyImagesQRView = [[INKAnimatedQRView alloc] initWithFrame:
        CGRectMake((width - qrSize) / 2.0, 42.0, qrSize, qrSize)];
    self.keyImagesQRView.backgroundColor = [UIColor whiteColor];
    self.keyImagesQRView.layer.cornerRadius = 4.0;
    self.keyImagesQRView.clipsToBounds = YES;
    self.keyImagesQRView.hidden = YES;
    [self.view addSubview:self.keyImagesQRView];

    // Frame counter (ShowKeyImages state — hidden initially)
    self.frameCounterLabel = [[UILabel alloc] init];
    self.frameCounterLabel.text = @"";
    self.frameCounterLabel.font = [UIFont systemFontOfSize:11.0];
    self.frameCounterLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.6];
    self.frameCounterLabel.textAlignment = NSTextAlignmentCenter;
    self.frameCounterLabel.frame = CGRectMake(0, CGRectGetMaxY(self.keyImagesQRView.frame) + 6, width, 16);
    self.frameCounterLabel.hidden = YES;
    [self.view addSubview:self.frameCounterLabel];

    // Continue button (ShowKeyImages state — hidden initially)
    self.continueBtn = [INKTheme primaryButtonWithTitle:@"Continue"];
    CGFloat btnY = self.usableH - 56.0;
    self.continueBtn.frame = CGRectMake(margin, btnY, width - margin * 2.0, 44.0);
    [self.continueBtn addTarget:self action:@selector(continueTapped)
        forControlEvents:UIControlEventTouchUpInside];
    self.continueBtn.hidden = YES;
    [self.view addSubview:self.continueBtn];

    // Scan again button (Failed state — hidden initially)
    self.scanAgainBtn = [INKTheme primaryButtonWithTitle:@"Scan again"];
    self.scanAgainBtn.frame = self.continueBtn.frame;
    [self.scanAgainBtn addTarget:self action:@selector(scanAgainTapped)
        forControlEvents:UIControlEventTouchUpInside];
    self.scanAgainBtn.hidden = YES;
    [self.view addSubview:self.scanAgainBtn];

    // Start in ScanAny state
    self.currentState = INKSignStateScanAny;
    [self showInstructionForState:self.currentState];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [INKScreenAwake startFor:self];
    [self transitionToState:self.currentState];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [INKScreenAwake stopFor:self];
    [self.scanner stopScanning];
    [self.keyImagesQRView stopAnimating];
    [self.spinner stopAnimating];
    [self.frameUpdateTimer invalidate];
    self.frameUpdateTimer = nil;
}

#pragma mark - State machine

- (void)transitionToState:(INKSignState)state {
    self.currentState = state;

    // Scanning UI (ScanAny, ScanTX)
    BOOL scanning = (state == INKSignStateScanAny || state == INKSignStateScanTX);
    self.scanner.view.hidden   = !scanning;
    self.targetingFrame.hidden = !scanning;
    self.trackLayer.hidden     = !scanning;
    self.progressRing.hidden   = !scanning;
    self.progressLabel.hidden  = !scanning;

    // ImportingOutputs UI
    if (state == INKSignStateImportingOutputs) {
        [self.spinner startAnimating];
    } else {
        [self.spinner stopAnimating];
    }

    // ShowKeyImages UI
    BOOL showingKeys = (state == INKSignStateShowKeyImages);
    self.keyImagesQRView.hidden   = !showingKeys;
    self.frameCounterLabel.hidden = !showingKeys;
    self.continueBtn.hidden       = !showingKeys;
    if (!showingKeys) {
        [self.keyImagesQRView stopAnimating];
        [self.frameUpdateTimer invalidate];
        self.frameUpdateTimer = nil;
    }

    self.scanAgainBtn.hidden = (state != INKSignStateFailed);

    // Reset progress for scanning states
    if (scanning) {
        self.progressRing.strokeEnd = 0;
        self.progressLabel.text = @"";
        [self.scanner startScanning];
    } else {
        [self.scanner stopScanning];
    }

    [self showInstructionForState:state];
}

- (void)showInstructionForState:(INKSignState)state {
    self.tooManyParts = NO;
    CGFloat margin = 20.0, width = self.view.bounds.size.width - margin * 2.0;
    // Above the ring around the targeting frame
    CGRect aboveFrame = CGRectMake(margin, 6.0, width, CGRectGetMinY(self.targetingFrame.frame) - 20.0);
    switch (state) {
        case INKSignStateScanAny:
            // The wallet is made anew at every unlock, without its outputs.
            self.instructionLabel.text = self.wallet.outputsImported ? @"Scan QR from Cake Wallet"
                : @"After an unlock, first scan Outputs (all) from Cake Wallet (Settings, Resync device).";
            self.instructionLabel.textColor = [UIColor whiteColor];
            self.instructionLabel.frame = aboveFrame;
            break;
        case INKSignStateImportingOutputs:
            self.instructionLabel.text = @"Importing outputs...";
            self.instructionLabel.textColor = [UIColor whiteColor];
            self.instructionLabel.frame = CGRectMake(margin, self.usableH / 2.0 + 10.0, width, 30.0);
            break;
        case INKSignStateShowKeyImages:
            self.instructionLabel.text = @"Let Cake Wallet scan this QR";
            self.instructionLabel.textColor = [UIColor whiteColor];
            self.instructionLabel.frame = CGRectMake(margin, 6.0, width, 30.0);
            break;
        case INKSignStateScanTX:
            self.instructionLabel.text = @"Now scan unsigned TX from Cake Wallet";
            self.instructionLabel.textColor = [UIColor whiteColor];
            self.instructionLabel.frame = aboveFrame;
            break;
        case INKSignStateFailed:
            self.instructionLabel.text = self.failureMessage;
            self.instructionLabel.textColor = [INKTheme accentColor];
            self.instructionLabel.frame = CGRectMake(margin, 20.0, width,
                CGRectGetMinY(self.scanAgainBtn.frame) - 40.0);
            break;
    }
}

- (void)failWithMessage:(NSString *)message {
    self.failureMessage = message;
    [self transitionToState:INKSignStateFailed];
}

- (void)scanAgainTapped {
    [self transitionToState:INKSignStateScanAny];
}

- (void)continueTapped {
    [self transitionToState:INKSignStateScanTX];
}

#pragma mark - INKQRScannerDelegate

- (void)scannerDidDetectQRCode:(NSString *)content {
    (void)content;
}

- (void)scannerDidCompleteURPayload:(NSString *)fullPayload {
    NSString *payloadCopy = [fullPayload copy];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.scanner stopScanning];

        NSString *lower = [payloadCopy lowercaseString];
        BOOL isOutputs    = [lower rangeOfString:@"xmr-output"].location != NSNotFound;
        BOOL isTxUnsigned = [lower rangeOfString:@"xmr-txunsigned"].location != NSNotFound;

        if (self.currentState == INKSignStateScanAny) {
            if (isOutputs) {
                [self importOutputsFromPayload:payloadCopy];
            } else if (isTxUnsigned) {
                [self pushReviewWithPayload:payloadCopy];
            } else {
                self.instructionLabel.text = @"Unrecognised QR\nScan outputs or unsigned TX";
                self.instructionLabel.textColor = [INKTheme accentColor];
                self.progressRing.strokeEnd = 0;
                self.progressLabel.text = @"";
                [self.scanner startScanning];
            }
        } else if (self.currentState == INKSignStateScanTX) {
            if (isTxUnsigned) {
                [self pushReviewWithPayload:payloadCopy];
            } else if (isOutputs) {
                // The review screen sends the user back for them if the wallet
                // turns out not to know all the outputs a transaction spends.
                [self importOutputsFromPayload:payloadCopy];
            } else {
                self.instructionLabel.text = @"This is not an unsigned TX";
                self.instructionLabel.textColor = [INKTheme accentColor];
                self.progressRing.strokeEnd = 0;
                self.progressLabel.text = @"";
                [self.scanner startScanning];
            }
        }
    });
}

- (void)scannerDidRefuseTooManyParts {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.currentState != INKSignStateScanAny && self.currentState != INKSignStateScanTX) return;
        self.tooManyParts = YES;
        self.instructionLabel.text = INKTooManyPartsMessage;
        self.instructionLabel.textColor = [INKTheme accentColor];
    });
}

- (void)scannerDidUpdateProgress:(float)progress {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.tooManyParts) [self showInstructionForState:self.currentState];
        self.progressRing.strokeEnd = progress;
        self.progressLabel.text = [NSString stringWithFormat:@"%d%%", (int)(progress * 100)];
    });
}

- (void)pushReviewWithPayload:(NSString *)payload {
    INKReviewTransactionViewController *vc = [[INKReviewTransactionViewController alloc] init];
    vc.urPayload = payload;
    vc.wallet = self.wallet;
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)importOutputsFromPayload:(NSString *)payload {
    [self transitionToState:INKSignStateImportingOutputs];

    NSThread *t = [[NSThread alloc] initWithTarget:self
                                          selector:@selector(importAndExportWork:)
                                            object:payload];
    t.stackSize = 4 * 1024 * 1024;
    [t start];
}

- (void)importAndExportWork:(NSString *)payload {
    @autoreleasepool {
        // Step 1: Import outputs
        BOOL imported = [self.wallet importOutputsUR:payload];
        if (!imported) {
            NSString *message = [INKImportOutputsViewController messageForImportError:[self.wallet lastError]];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!self.navigationController) return; // the user has left
                [self failWithMessage:message];
            });
            return;
        }

        // Step 2: Export key images
        // monero_c returns UR parts joined by \n — split directly (don't re-encode)
        NSString *keyImagesUR = [self.wallet exportKeyImagesUR:100];
        NSArray *frames = nil;
        if (keyImagesUR) {
            frames = [keyImagesUR componentsSeparatedByString:@"\n"];
            NSPredicate *nonempty = [NSPredicate predicateWithFormat:@"length > 0"];
            frames = [frames filteredArrayUsingPredicate:nonempty];
        }
        NSString *error = frames.count > 0 ? nil : [self.wallet lastError];

        // Record sync timestamp only after both import and export succeed
        dispatch_async(dispatch_get_main_queue(), ^{
            // A screen that is gone would be kept by the timer of the QR code.
            if (!self.navigationController) return;
            if (frames.count == 0) {
                NSString *message = @"Could not export key images.";
                [self failWithMessage:error ? [NSString stringWithFormat:@"%@\n\n%@", message, error] : message];
                return;
            }
            [[NSUserDefaults standardUserDefaults] setObject:[NSDate date] forKey:INKLastSyncedTimestampKey];
            [[NSUserDefaults standardUserDefaults] synchronize];
            [self showKeyImagesWithFrames:frames];
        });
    }
}

- (void)showKeyImagesWithFrames:(NSArray *)frames {
    [self transitionToState:INKSignStateShowKeyImages];
    [self.keyImagesQRView startAnimatingWithURParts:frames];

    self.frameUpdateTimer = [NSTimer scheduledTimerWithTimeInterval:0.3
                                                             target:self
                                                           selector:@selector(updateFrameCounter)
                                                           userInfo:nil
                                                            repeats:YES];
}

- (void)updateFrameCounter {
    self.frameCounterLabel.text = [NSString stringWithFormat:@"frame %lu/%lu",
        (unsigned long)(self.keyImagesQRView.currentFrame + 1),
        (unsigned long)MAX(1, self.keyImagesQRView.totalFrames)];
}

#pragma mark - Corner brackets

- (void)addCornerBracketsToView:(UIView *)container {
    CGFloat len = 18.0, thick = 2.5, sz = container.bounds.size.width;
    UIColor *c = [INKTheme accentColor];
    [self bracket:container x:0 y:0 h:YES l:len t:thick c:c];
    [self bracket:container x:0 y:0 h:NO l:len t:thick c:c];
    [self bracket:container x:sz-len y:0 h:YES l:len t:thick c:c];
    [self bracket:container x:sz-thick y:0 h:NO l:len t:thick c:c];
    [self bracket:container x:0 y:sz-thick h:YES l:len t:thick c:c];
    [self bracket:container x:0 y:sz-len h:NO l:len t:thick c:c];
    [self bracket:container x:sz-len y:sz-thick h:YES l:len t:thick c:c];
    [self bracket:container x:sz-thick y:sz-len h:NO l:len t:thick c:c];
}

- (void)bracket:(UIView *)p x:(CGFloat)x y:(CGFloat)y h:(BOOL)h l:(CGFloat)l t:(CGFloat)t c:(UIColor *)c {
    UIView *v = [[UIView alloc] init];
    v.backgroundColor = c;
    v.frame = h ? CGRectMake(x, y, l, t) : CGRectMake(x, y, t, l);
    [p addSubview:v];
}

- (void)dealloc {
    [self.frameUpdateTimer invalidate];
}

@end
