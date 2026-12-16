#import "SyncBridge.h"
void PerformSynchronousFileAccess(NSDocument *document, void (^body)(void)) {
    // AppKit may retain its block after invocation. Clear the Swift capture before returning.
    __block void (^invoke)(void) = body;
    [document performSynchronousFileAccessUsingBlock:^{ invoke(); }];
    invoke = nil;
}
@implementation BridgeDocument
- (instancetype)init {
    return [super init];
}

- (void)performSynchronousFileAccessUsingBlock:(void (NS_NOESCAPE ^)(void))body {
  [super performSynchronousFileAccessUsingBlock:body];
}
@end
