// INKExportViewKeyViewController.m
#import "INKExportViewKeyViewController.h"
#import "INKMainViewController.h"
#import "INKUnlockViewController.h"
#import "../Theme/INKTheme.h"
#import "../Utilities/INKBackgroundTime.h"
#import "../Utilities/INKScreenAwake.h"
#import "../Crypto/INKWallet.h"
#import "../Storage/INKWalletStore.h"
#import <CoreImage/CoreImage.h>
#import "../Utilities/INKSecurityUtils.h"

@interface INKExportViewKeyViewController ()
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@end

@implementation INKExportViewKeyViewController

- (void)dealloc {
    INKZeroString(_mnemonic); // of a screen that was never shown
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [INKScreenAwake startFor:self];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [INKScreenAwake stopFor:self];
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"Connect to Cake Wallet";
    self.view.backgroundColor = [INKTheme backgroundColor];
    // Only hide back button for new-wallet flow (mnemonic derivation).
    // When pushed from Settings or Main with the live wallet, show back button.
    if (!self.wallet) {
        self.navigationItem.hidesBackButton = YES;
    }

    CGRect bounds = self.view.bounds;
    CGFloat width = bounds.size.width;

    self.spinner = [[UIActivityIndicatorView alloc]
                    initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhiteLarge];
    self.spinner.center = CGPointMake(width / 2.0, bounds.size.height / 2.0 - 20);
    [self.view addSubview:self.spinner];

    self.statusLabel = [[UILabel alloc] init];
    self.statusLabel.text = @"Deriving keys...";
    self.statusLabel.font = [INKTheme bodyFont];
    self.statusLabel.textColor = [INKTheme subtitleColor];
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusLabel.frame = CGRectMake(0, bounds.size.height / 2.0 + 10, width, 30);
    [self.view addSubview:self.statusLabel];

    [self.spinner startAnimating];

    // Both ways need a big stack, and may have to wait for another operation.
    // The app delegate closes the live wallet in the background, but not this new one.
    // That thread alone has the seed: this screen may be left before it is used.
    NSThread *thread = self.wallet
        ? [[NSThread alloc] initWithTarget:self selector:@selector(extractKeysFromWalletOnThread) object:nil]
        : [[NSThread alloc] initWithTarget:self selector:@selector(deriveKeysOnThread:)
                                    object:@[[INKBackgroundTime beginIn:[UIApplication sharedApplication]],
                                             self.mnemonic ?: [NSMutableString string]]];
    self.mnemonic = nil;
    thread.stackSize = 4 * 1024 * 1024;
    [thread start];
}

- (void)extractKeysFromWalletOnThread {
    @autoreleasepool {
        [self showKeysOf:self.wallet];
    }
}

/// `params` holds a block to be called once the wallet is closed, and the seed,
/// which is overwritten.
- (void)deriveKeysOnThread:(NSArray *)params {
    @autoreleasepool {
        void (^giveTimeBack)(void) = params[0];
        NSMutableString *mnemonic = params[1];
        INKWallet *wallet = [[INKWallet alloc] initFromMnemonic:mnemonic password:@""];
        INKZeroString(mnemonic);
        [self showKeysOf:wallet];
        [wallet close];
        giveTimeBack();
    }
}

/// Reads the keys on the calling thread and shows the result on the main one.
/// What the app has of the view key is erased as soon as the QR code has been drawn. The
/// picture holds it as long as the screen lives.
- (void)showKeysOf:(INKWallet *)wallet {
    NSString *address = wallet.primaryAddress;
    NSMutableString *viewKey = wallet.secretViewKey;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.spinner stopAnimating];
        [self.spinner removeFromSuperview];
        [self.statusLabel removeFromSuperview];
        if (address.length > 0 && viewKey.length > 0) {
            [self showViewKeyExportWithAddress:address viewKey:viewKey];
        } else {
            [self showNoKeysError];
        }
        INKZeroString(viewKey);
    });
}

- (void)showNoKeysError {
    CGFloat width = self.view.bounds.size.width;
    CGFloat margin = 20.0;
    CGFloat usableW = width - margin * 2.0;

    UILabel *errorLabel = [[UILabel alloc] init];
    errorLabel.text = @"Could not get the view key, so there is no QR code to scan. "
                      @"Your wallet data has not been changed. "
                      @"Restart Inkan, then try again.";
    errorLabel.font = [INKTheme bodyFont];
    errorLabel.textColor = [INKTheme dangerColor];
    errorLabel.textAlignment = NSTextAlignmentCenter;
    errorLabel.numberOfLines = 0;
    CGSize size = [errorLabel sizeThatFits:CGSizeMake(usableW, CGFLOAT_MAX)];
    errorLabel.frame = CGRectMake(margin, 40.0, usableW, size.height);
    [self.view addSubview:errorLabel];

    UIButton *closeBtn = [INKTheme primaryButtonWithTitle:@"Close"];
    closeBtn.frame = CGRectMake(margin, CGRectGetMaxY(errorLabel.frame) + 24.0, usableW, 46.0);
    [closeBtn addTarget:self action:@selector(leave) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:closeBtn];
}

- (void)showViewKeyExportWithAddress:(NSString *)address viewKey:(NSString *)viewKey {
    CGRect bounds = self.view.bounds;
    CGFloat width = bounds.size.width;
    CGFloat margin = 16.0;
    CGFloat usableW = width - margin * 2.0;

    CGFloat y = 6.0;

    // Instructions
    UILabel *instrLabel = [[UILabel alloc] init];
    instrLabel.text = @"In Cake Wallet:\n"
        "1. Tap the wallet icon at the bottom\n"
        "2. Tap 'Restore Wallet'\n"
        "3. Select 'Cupcake App'\n"
        "4. Scan this QR code";
    instrLabel.font = [UIFont systemFontOfSize:12.0];
    instrLabel.textColor = [INKTheme textColor];
    instrLabel.numberOfLines = 0;
    CGSize sz = [instrLabel sizeThatFits:CGSizeMake(usableW, CGFLOAT_MAX)];
    instrLabel.frame = CGRectMake(margin, y, usableW, sz.height);
    [self.view addSubview:instrLabel];
    y += sz.height + 10;

    // The current date and time name the wallet in Cake Wallet, so that pairing
    // again gives a new name. They say nothing about the wallet's age.
    NSDateFormatter *dateFmt = [[NSDateFormatter alloc] init];
    dateFmt.dateFormat = @"yyyy-MM-dd";
    NSString *exportDate = [dateFmt stringFromDate:[NSDate date]];

    NSDateFormatter *timeFmt = [[NSDateFormatter alloc] init];
    timeFmt.dateFormat = @"HHmm";
    NSString *exportTime = [timeFmt stringFromDate:[NSDate date]];

    NSDictionary *payload = @{
        @"label": [NSString stringWithFormat:@"Inkan_%@_%@",
            [exportDate stringByReplacingOccurrencesOfString:@"-" withString:@""],
            exportTime],
        @"version": @0,
        @"primaryAddress": address,
        @"privateViewKey": viewKey,
        @"restoreHeight": @(self.restoreHeight)
    };
    NSMutableData *json = INKJSONWithSecrets(payload, @[@"privateViewKey"], NSJSONWritingPrettyPrinted);

    // QR code — 160pt to fit on iPhone 4 with room for button
    CGFloat qrSize = 160.0;
    UIImage *qrImage = [self sharpQRImageForSecret:json size:qrSize * 2];
    UIImageView *qrView = [[UIImageView alloc] initWithImage:qrImage];
    qrView.frame = CGRectMake((width - qrSize) / 2.0, y, qrSize, qrSize);
    qrView.backgroundColor = [UIColor whiteColor];
    [self.view addSubview:qrView];
    y += qrSize + 8;

    // Restore height label
    UILabel *heightLabel = [[UILabel alloc] init];
    heightLabel.font = [UIFont systemFontOfSize:10.0];
    heightLabel.textColor = [INKTheme subtitleColor];
    heightLabel.textAlignment = NSTextAlignmentCenter;
    CGFloat heightLabelH = 14.0;
    if (self.restoreHeightUnknown) {
        heightLabel.text = @"The saved restore height could not be read. With this code, Cake Wallet "
                           @"scans the whole chain, which is slow. To use the saved height, restart "
                           @"Inkan and unlock it again.";
        heightLabel.font = [UIFont systemFontOfSize:12.0];
        heightLabel.textColor = [INKTheme dangerColor];
        heightLabel.numberOfLines = 0;
        heightLabelH = [heightLabel sizeThatFits:CGSizeMake(usableW, CGFLOAT_MAX)].height;
    } else {
        heightLabel.text = [NSString stringWithFormat:@"Restore height: %llu",
                            (unsigned long long)self.restoreHeight];
    }
    heightLabel.frame = CGRectMake(margin, y, usableW, heightLabelH);
    [self.view addSubview:heightLabel];
    y += heightLabelH + 6.0;

    // Done button
    UIButton *doneBtn = [INKTheme primaryButtonWithTitle:@"Done"];
    doneBtn.frame = CGRectMake(margin, y, usableW, 46.0);
    [doneBtn addTarget:self action:@selector(doneTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:doneBtn];
}

- (void)doneTapped {
    // Mark as connected to Cake Wallet.
    // NOTE: This assumes the user actually scanned the QR in Cake Wallet before
    // tapping Done. There is no confirmation that the scan succeeded — the signer
    // has no back-channel from the wallet. Acceptable because a failed scan simply
    // means the user re-enters the export flow from Settings.
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:INKCakeConnectedKey];
    [[NSUserDefaults standardUserDefaults] synchronize];

    [self leave];
}

- (void)leave {
    // Pop back if we came from Main/Settings (with the live wallet), otherwise
    // go to unlock (new-wallet flow where keys were derived from mnemonic).
    if (self.wallet) {
        [self.navigationController popViewControllerAnimated:YES];
    } else {
        INKUnlockViewController *unlock = [[INKUnlockViewController alloc] init];
        [self.navigationController setViewControllers:@[unlock] animated:YES];
    }
}

/// Zeroes `secret`.
- (UIImage *)sharpQRImageForSecret:(NSMutableData *)secret size:(CGFloat)size {
    // The filter copies mutable data, and that copy could not be zeroed. This it keeps as
    // it is, and it may outlive this method.
    void *bytes = malloc(MAX(secret.length, (NSUInteger)1));
    if (!bytes) return nil;
    memcpy(bytes, secret.bytes, secret.length);
    INKZeroBytes(secret.mutableBytes, secret.length);
    NSData *data = [NSData dataWithBytesNoCopy:bytes length:secret.length freeWhenDone:YES];
    UIImage *image = [self sharpQRImageForData:data size:size];
    INKZeroBytes(bytes, data.length);
    return image;
}

- (UIImage *)sharpQRImageForData:(NSData *)data size:(CGFloat)size {
    CIFilter *filter = [CIFilter filterWithName:@"CIQRCodeGenerator"];
    [filter setValue:data forKey:@"inputMessage"];
    [filter setValue:@"M" forKey:@"inputCorrectionLevel"];
    CIImage *ciImage = filter.outputImage;
    if (!ciImage) return nil;

    CGFloat scale = size / ciImage.extent.size.width;
    ciImage = [ciImage imageByApplyingTransform:CGAffineTransformMakeScale(scale, scale)];
    static CIContext *ctx = nil;
    if (!ctx) {
        ctx = [CIContext contextWithOptions:nil];
    }
    CGImageRef cgImage = [ctx createCGImage:ciImage fromRect:ciImage.extent];
    if (!cgImage) return nil;

    UIGraphicsBeginImageContextWithOptions(CGSizeMake(size, size), YES, 1.0);
    CGContextRef bitmapCtx = UIGraphicsGetCurrentContext();
    CGContextSetInterpolationQuality(bitmapCtx, kCGInterpolationNone);
    CGContextDrawImage(bitmapCtx, CGRectMake(0, 0, size, size), cgImage);
    UIImage *result = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    CGImageRelease(cgImage);
    return result;
}

@end
