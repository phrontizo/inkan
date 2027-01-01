// INKSeedWords.h — The words of a seed, on the screens that show or take them
#import <UIKit/UIKit.h>

/// The words of `text`, whatever white space is between them. Each is in a string of its
/// own that INKZeroString can overwrite. Leaves no other copy.
NSArray *INKWordsOfSeed(NSString *text);

/// The same words in one such string, with a space between them, and their number.
NSMutableString *INKSeedWithSingleSpaces(NSString *text, NSUInteger *count);

/// Colours every word in `text` while it is being typed: green for a word of Monero's
/// English list, red and underlined for one that is not and cannot become one. `cursor` is where
/// the user is typing, or NSNotFound: the word that ends or continues there
/// keeps the normal colour while a word in the list starts with it.
///
/// Advice only. monero_c also accepts other languages and words it knows by
/// their first letters, and 25 green words can still have a wrong checksum.
///
/// Changes attributes only, and only where they differ. Copies no words.
void INKColourSeedWords(NSTextStorage *text, NSUInteger cursor);
