// INKMnemonicBackupViewController.m
#import "INKMnemonicBackupViewController.h"
#import "INKExportViewKeyViewController.h"
#import "../Theme/INKTheme.h"
#import "../Utilities/INKScreenAwake.h"
#import "../Storage/INKSecureStorage.h"
#import "../Storage/INKWalletStore.h"

@interface INKMnemonicBackupViewController ()
/// Backing buffer for the mnemonic — mutable so we can zero the bytes.
@property (nonatomic, strong) NSMutableData *mnemonicData;
@end

@implementation INKMnemonicBackupViewController

#pragma mark - Secure mnemonic accessors

- (NSString *)mnemonic {
    if (!_mnemonicData || _mnemonicData.length == 0) return nil;
    return [[NSString alloc] initWithBytes:_mnemonicData.mutableBytes
                                    length:_mnemonicData.length
                                  encoding:NSUTF8StringEncoding];
}

- (void)setMnemonic:(NSString *)mnemonic {
    // Zero any existing buffer first
    [INKSecureStorage zeroData:_mnemonicData];
    if (mnemonic) {
        NSData *utf8 = [mnemonic dataUsingEncoding:NSUTF8StringEncoding];
        _mnemonicData = [NSMutableData dataWithData:utf8];
    } else {
        _mnemonicData = nil;
    }
}

/// Zero the backing buffer and set it to nil.
- (void)zeroMnemonic {
    [INKSecureStorage zeroData:_mnemonicData];
    _mnemonicData = nil;
}

- (void)dealloc {
    [self zeroMnemonic];
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"Backup";
    self.view.backgroundColor = [INKTheme backgroundColor];

    CGRect bounds = self.view.bounds;
    CGFloat width = bounds.size.width;
    CGFloat margin = 20.0;
    CGFloat usableW = width - margin * 2.0;
    CGFloat y = 10.0;  // Nav bar already provides top offset

    // Warning box
    UIView *warningBox = [[UIView alloc] init];
    warningBox.layer.borderColor = [INKTheme dangerColor].CGColor;
    warningBox.layer.borderWidth = 1.5;
    warningBox.layer.cornerRadius = 6.0;
    warningBox.backgroundColor = [UIColor colorWithRed:0.192 green:0.027 blue:0.027 alpha:1.0];

    UILabel *warningLabel = [[UILabel alloc] init];
    warningLabel.text =
        @"Write these 25 words down on paper.\nNever store digitally.";
    warningLabel.font = [UIFont boldSystemFontOfSize:13.0];
    warningLabel.textColor = [INKTheme dangerColor];
    warningLabel.numberOfLines = 0;
    warningLabel.textAlignment = NSTextAlignmentCenter;

    CGSize warnSize = [warningLabel sizeThatFits:CGSizeMake(usableW - 24.0, CGFLOAT_MAX)];
    CGFloat boxH = warnSize.height + 24.0;
    warningBox.frame = CGRectMake(margin, y, usableW, boxH);
    warningLabel.frame = CGRectMake(12.0, 12.0, usableW - 24.0, warnSize.height);
    [warningBox addSubview:warningLabel];
    [self.view addSubview:warningBox];
    y = CGRectGetMaxY(warningBox.frame) + 20.0;

    // Word grid — scrollable container
    NSArray *words = [self wordsFromMnemonic];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    // Leave 70pt for button below (50pt button + 20pt padding)
    CGFloat navAndStatus = 64.0;
    CGFloat scrollH = bounds.size.height - navAndStatus - y - 70.0;
    scroll.frame = CGRectMake(0.0, y, width, scrollH);
    scroll.backgroundColor = [UIColor clearColor];
    [self.view addSubview:scroll];

    CGFloat colCount = 3.0;
    // All 25 words must show without scrolling: nine rows in 260 points. The
    // grid has a narrower margin than the rest, for words of up to 12 letters.
    CGFloat gridMargin = 8.0;
    CGFloat colW = (width - gridMargin * 2.0) / colCount;
    CGFloat rowH = 28.0;
    CGFloat gridPaddingTop = 8.0;
    CGFloat contentH = gridPaddingTop;

    for (NSInteger i = 0; i < (NSInteger)words.count; i++) {
        NSInteger col = i % (NSInteger)colCount;
        NSInteger row = i / (NSInteger)colCount;

        CGFloat cellX = gridMargin + col * colW;
        CGFloat cellY = gridPaddingTop + row * rowH;

        // Number badge
        UILabel *numLabel = [[UILabel alloc] init];
        numLabel.text = [NSString stringWithFormat:@"%ld.", (long)(i + 1)];
        numLabel.font = [UIFont systemFontOfSize:11.0];
        numLabel.textColor = [INKTheme subtitleColor];
        numLabel.textAlignment = NSTextAlignmentRight;
        numLabel.frame = CGRectMake(cellX, cellY + 2.0, 22.0, rowH - 4.0);
        [scroll addSubview:numLabel];

        // Word
        UILabel *wordLabel = [[UILabel alloc] init];
        wordLabel.text = words[i];
        wordLabel.font = [INKTheme monoFont];
        wordLabel.textColor = [INKTheme textColor];
        wordLabel.adjustsFontSizeToFitWidth = YES; // for more than 10 letters
        wordLabel.minimumScaleFactor = 10.0 / wordLabel.font.pointSize;
        wordLabel.frame = CGRectMake(cellX + 26.0, cellY, colW - 28.0, rowH);
        [scroll addSubview:wordLabel];

        if (col == (NSInteger)colCount - 1 || i == (NSInteger)words.count - 1) {
            contentH = cellY + rowH;
        }
    }

    scroll.contentSize = CGSizeMake(width, contentH);
    y = CGRectGetMaxY(scroll.frame) + 8.0;

    // "I've Written It Down" button
    UIButton *doneBtn = [INKTheme primaryButtonWithTitle:@"I've Written It Down"];
    doneBtn.frame = CGRectMake(margin, y, usableW, 50.0);
    [doneBtn addTarget:self
                action:@selector(doneTapped)
      forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:doneBtn];
}

- (NSArray *)wordsFromMnemonic {
    if (!self.mnemonic) return @[];
    NSArray *all = [self.mnemonic componentsSeparatedByCharactersInSet:
                    [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSPredicate *nonempty = [NSPredicate predicateWithFormat:@"length > 0"];
    return [all filteredArrayUsingPredicate:nonempty];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [INKScreenAwake startFor:self];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [INKScreenAwake stopFor:self];
    [self zeroMnemonic];
}

- (void)doneTapped {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:INKBackupUnconfirmedKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
    INKExportViewKeyViewController *vc = [[INKExportViewKeyViewController alloc] init];
    vc.mnemonic = self.mnemonic;
    vc.restoreHeight = self.restoreHeight;
    // Zero our local copy immediately after handing off to the next VC.
    // The next VC now owns its own copy of the mnemonic bytes.
    [self zeroMnemonic];
    [self.navigationController pushViewController:vc animated:YES];
}

@end
