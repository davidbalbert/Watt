#import <AppKit/AppKit.h>
// Allow AppKit to retain the block. The invocation is still synchronous.
void PerformSynchronousFileAccess(NSDocument * _Nonnull document, void (^ _Nonnull body)(void));
@interface BridgeDocument: NSDocument
// NSDocumentController initializes concurrently readable documents off the main thread.
- (nonnull instancetype)init NS_SWIFT_NONISOLATED NS_DESIGNATED_INITIALIZER;
- (void)performSynchronousFileAccessUsingBlock:(void (NS_NOESCAPE ^ _Nonnull)(void))body NS_SWIFT_UNAVAILABLE("Use performSynchronousFileAccess on DocumentRequest or Activity");
@end
