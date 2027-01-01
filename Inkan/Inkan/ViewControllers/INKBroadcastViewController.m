// INKBroadcastViewController.m
#import "INKBroadcastViewController.h"
#import "INKMainViewController.h"
#import "../Theme/INKTheme.h"
#import "../Utilities/INKScreenAwake.h"
#import "../QR/INKAnimatedQRView.h"

@interface INKBroadcastViewController ()
@property (nonatomic, strong) INKAnimatedQRView *qrView;
@property (nonatomic, strong) UILabel           *frameCounterLabel;
/// That what is signed stays valid.
@property (nonatomic, strong) UILabel           *noteLabel;
@property (nonatomic, strong) NSTimer           *frameUpdateTimer;
@end

@implementation INKBroadcastViewController

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"Broadcast";
    self.view.backgroundColor = [INKTheme backgroundColor];

    CGRect bounds = self.view.bounds;
    CGFloat width  = bounds.size.width;
    CGFloat height = bounds.size.height;
    CGFloat margin = 20.0;
    CGFloat usableW = width - margin * 2.0;

    // Layout from bottom up to avoid overlap on 480pt screen
    CGFloat navAndStatus = 64.0;
    CGFloat usableH = height - navAndStatus;

    // Done button at bottom
    UIButton *doneBtn = [INKTheme primaryButtonWithTitle:@"Done"];
    doneBtn.frame = CGRectMake(margin, usableH - 54, usableW, 44);
    [doneBtn addTarget:self action:@selector(doneTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:doneBtn];

    // Frame counter above button
    self.frameCounterLabel = [[UILabel alloc] init];
    self.frameCounterLabel.text = @"frame 1/1";
    self.frameCounterLabel.font = [UIFont systemFontOfSize:12.0];
    self.frameCounterLabel.textColor = [INKTheme subtitleColor];
    self.frameCounterLabel.textAlignment = NSTextAlignmentCenter;
    self.frameCounterLabel.frame = CGRectMake(0.0, CGRectGetMinY(doneBtn.frame) - 24.0, width, 18.0);
    [self.view addSubview:self.frameCounterLabel];

    // Instruction label at top
    UILabel *instrLabel = [[UILabel alloc] init];
    instrLabel.text = @"Scan with Cake Wallet to broadcast";
    instrLabel.font = [UIFont systemFontOfSize:14.0];
    instrLabel.textColor = [INKTheme subtitleColor];
    instrLabel.textAlignment = NSTextAlignmentCenter;
    instrLabel.frame = CGRectMake(margin, 2.0, usableW, 18.0);
    [self.view addSubview:instrLabel];

    self.noteLabel = [[UILabel alloc] init];
    self.noteLabel.text = @"It can still be sent later. If sending failed, check before you sign the same payment again.";
    self.noteLabel.font = [UIFont systemFontOfSize:12.0];
    self.noteLabel.textColor = [INKTheme textColor];
    self.noteLabel.textAlignment = NSTextAlignmentCenter;
    self.noteLabel.numberOfLines = 0;
    self.noteLabel.frame = CGRectMake(8.0, CGRectGetMaxY(instrLabel.frame), width - 16.0, 32.0);
    [self.view addSubview:self.noteLabel];

    // QR fills space between the note and the frame counter
    CGFloat qrTop = CGRectGetMaxY(self.noteLabel.frame) + 3.0;
    CGFloat qrBottom = CGRectGetMinY(self.frameCounterLabel.frame) - 2.0;
    CGFloat qrSize = MIN(usableW, qrBottom - qrTop);
    self.qrView = [[INKAnimatedQRView alloc] initWithFrame:
        CGRectMake((width - qrSize) / 2.0, qrTop, qrSize, qrSize)];
    self.qrView.backgroundColor = [UIColor whiteColor];
    self.qrView.layer.cornerRadius = 4.0;
    self.qrView.clipsToBounds = YES;
    [self.view addSubview:self.qrView];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [INKScreenAwake startFor:self];

    // monero_c returns UR parts joined by \n — split for animated display
    NSString *payload = self.signedPayload ?: @"";
    NSArray *frames = [payload componentsSeparatedByString:@"\n"];
    NSPredicate *nonempty = [NSPredicate predicateWithFormat:@"length > 0"];
    frames = [frames filteredArrayUsingPredicate:nonempty];
    if (frames.count == 0) {
        self.qrView.hidden = YES;
        self.noteLabel.hidden = YES;
        self.frameCounterLabel.frame = CGRectInset(self.qrView.frame, 10.0, 0.0);
        self.frameCounterLabel.numberOfLines = 0;
        self.frameCounterLabel.font = [INKTheme bodyFont];
        self.frameCounterLabel.text = @"There is no signed transaction to show. Go back and try again.";
        return;
    }
    [self.qrView startAnimatingWithURParts:frames];

    // Poll frame counter every 300ms (roughly matches 286ms QR animation rate)
    [self.frameUpdateTimer invalidate];
    self.frameUpdateTimer = [NSTimer scheduledTimerWithTimeInterval:0.3
                                                             target:self
                                                           selector:@selector(updateFrameCounter)
                                                           userInfo:nil
                                                            repeats:YES];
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
    // Pop to main screen, not root (root is the unlock screen)
    NSArray *vcs = self.navigationController.viewControllers;
    for (NSInteger i = vcs.count - 1; i >= 0; i--) {
        if ([vcs[i] isKindOfClass:[INKMainViewController class]]) {
            [self.navigationController popToViewController:vcs[i] animated:YES];
            return;
        }
    }
    [self.navigationController popToRootViewControllerAnimated:YES];
}

- (void)dealloc {
    [self.frameUpdateTimer invalidate];
}

@end
