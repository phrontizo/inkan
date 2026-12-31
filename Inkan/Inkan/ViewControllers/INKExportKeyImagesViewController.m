// INKExportKeyImagesViewController.m
#import "INKExportKeyImagesViewController.h"
#import "../Theme/INKTheme.h"
#import "../Utilities/INKScreenAwake.h"
#import "../QR/INKAnimatedQRView.h"
#import "../Crypto/INKWallet.h"

@interface INKExportKeyImagesViewController ()
@property (nonatomic, strong) INKAnimatedQRView *qrView;
@property (nonatomic, strong) UILabel           *frameCounterLabel;
@property (nonatomic, strong) NSTimer           *frameUpdateTimer;
@end

@implementation INKExportKeyImagesViewController

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"Export Key Images";
    self.view.backgroundColor = [INKTheme backgroundColor];

    CGRect bounds = self.view.bounds;
    CGFloat width  = bounds.size.width;
    CGFloat height = bounds.size.height;
    CGFloat margin = 20.0;
    CGFloat usableW = width - margin * 2.0;

    CGFloat navAndStatus = 64.0;
    CGFloat usableH = height - navAndStatus;

    // Instruction
    UILabel *instrLabel = [[UILabel alloc] init];
    instrLabel.text = @"Scan with Cake Wallet";
    instrLabel.font = [UIFont systemFontOfSize:13.0];
    instrLabel.textColor = [INKTheme subtitleColor];
    instrLabel.textAlignment = NSTextAlignmentCenter;
    instrLabel.frame = CGRectMake(margin, 8, usableW, 18);
    [self.view addSubview:instrLabel];

    // Done button anchored at bottom
    UIButton *doneBtn = [INKTheme primaryButtonWithTitle:@"Done"];
    doneBtn.frame = CGRectMake(margin, usableH - 56, usableW, 44);
    [doneBtn addTarget:self action:@selector(doneTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:doneBtn];

    // Frame counter above button
    self.frameCounterLabel = [[UILabel alloc] init];
    self.frameCounterLabel.text = @"Generating…";
    self.frameCounterLabel.font = [UIFont systemFontOfSize:11.0];
    self.frameCounterLabel.textColor = [INKTheme subtitleColor];
    self.frameCounterLabel.textAlignment = NSTextAlignmentCenter;
    self.frameCounterLabel.frame = CGRectMake(0, CGRectGetMinY(doneBtn.frame) - 20, width, 16);
    [self.view addSubview:self.frameCounterLabel];

    // QR fills the space between instruction and counter
    CGFloat qrTop = CGRectGetMaxY(instrLabel.frame) + 8;
    CGFloat qrBottom = CGRectGetMinY(self.frameCounterLabel.frame) - 8;
    CGFloat qrSize = MIN(usableW, qrBottom - qrTop);
    self.qrView = [[INKAnimatedQRView alloc] initWithFrame:
        CGRectMake((width - qrSize) / 2.0, qrTop, qrSize, qrSize)];
    self.qrView.backgroundColor = [UIColor whiteColor];
    self.qrView.layer.cornerRadius = 4.0;
    self.qrView.clipsToBounds = YES;
    [self.view addSubview:self.qrView];

    // Export key images on a 4MB-stack thread
    NSThread *t = [[NSThread alloc] initWithTarget:self
                                          selector:@selector(exportKeyImagesWork)
                                            object:nil];
    t.stackSize = 4 * 1024 * 1024;
    [t start];
}

#pragma mark - Background export (4 MB stack)

- (void)exportKeyImagesWork {
    @autoreleasepool {
    // monero_c returns UR parts joined by \n — split directly (don't re-encode)
    NSString *keyImagesUR = [self.wallet exportKeyImagesUR:100];

    NSArray *frames = nil;
    if (keyImagesUR) {
        frames = [keyImagesUR componentsSeparatedByString:@"\n"];
        NSPredicate *nonempty = [NSPredicate predicateWithFormat:@"length > 0"];
        frames = [frames filteredArrayUsingPredicate:nonempty];
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        // A screen that is gone would be kept by the timer.
        if (!self.navigationController) return;
        if (frames.count > 0) {
            [self startDisplayingFrames:frames];
        } else {
            [self showFailure];
        }
    });
    }
}

- (void)showFailure {
    self.qrView.hidden = YES;
    self.frameCounterLabel.frame = CGRectInset(self.qrView.frame, 10.0, 0.0);
    self.frameCounterLabel.numberOfLines = 0;
    self.frameCounterLabel.font = [INKTheme bodyFont];
    self.frameCounterLabel.text = @"Could not export key images. Go back and try again.";
}

- (void)startDisplayingFrames:(NSArray *)frames {
    [self.qrView startAnimatingWithURParts:frames];

    self.frameUpdateTimer = [NSTimer scheduledTimerWithTimeInterval:0.3
                                                             target:self
                                                           selector:@selector(updateFrameCounter)
                                                           userInfo:nil
                                                            repeats:YES];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [INKScreenAwake startFor:self];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [INKScreenAwake stopFor:self];
    [self.qrView stopAnimating];
    [self.frameUpdateTimer invalidate];
    self.frameUpdateTimer = nil;
}

- (void)updateFrameCounter {
    self.frameCounterLabel.text = [NSString stringWithFormat:@"frame %lu/%lu",
        (unsigned long)(self.qrView.currentFrame + 1),
        (unsigned long)MAX(1, self.qrView.totalFrames)];
}

- (void)doneTapped {
    [self.navigationController popViewControllerAnimated:YES];
}

- (void)dealloc {
    [self.frameUpdateTimer invalidate];
}

@end
