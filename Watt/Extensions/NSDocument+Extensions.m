#import "NSDocument+Extensions.h"

@implementation NSDocument (Extensions)

- (NSURL *)synchronousFileURL {
    // AppKit retains this block past its return despite NS_NOESCAPE, which trips
    // Swift's non-escaping closure check. Keep the block on the Objective-C side.
    __block NSURL *url = nil;
    [self performSynchronousFileAccessUsingBlock:^{
        url = self.fileURL;
    }];
    return url;
}

@end
