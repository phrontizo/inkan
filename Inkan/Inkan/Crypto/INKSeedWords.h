// INKSeedWords.h
// Colours the words of a seed while it is being typed: green for a word of
// Monero's English list, red for one that is not and cannot become one.
#import <UIKit/UIKit.h>

/// Colours every word in `text`, and underlines the red ones. `cursor` is where
/// the user is typing, or NSNotFound: the word that ends or continues there
/// keeps the normal colour while a word in the list starts with it.
///
/// Advice only. monero_c also accepts other languages and words it knows by
/// their first letters, and 25 green words can still have a wrong checksum.
///
/// Changes attributes only, and only where they differ. Copies no words.
void INKColourSeedWords(NSTextStorage *text, NSUInteger cursor);
