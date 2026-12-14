#import <AppKit/AppKit.h>

@interface NSDocument (Extensions)

@property (readonly, nullable) NSURL *synchronousFileURL;

@end
