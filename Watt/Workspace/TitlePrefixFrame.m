#import "../Extensions/NSWindow+Private.h"
#import "Watt-Swift.h"
#import <string.h>

// Weak-link the private superclass so its absence disables our subclass instead of
// preventing Watt from launching. Keep this declaration out of Swift's type system.
__attribute__((weak_import))
@interface NSThemeFrame : NSView
- (NSRect)_titlebarTitleRect;
- (NSRect)_maxTitlebarTitleRect;
- (NSRect)_defaultCenteredTitlebarTitleRect;
- (NSRect)_titleControlRect;
@end

@interface TitlePrefixFrame : NSThemeFrame
@end

/// Checks the method's return type and number of explicit arguments.
static BOOL HasMethodSignature(Class frameClass, SEL selector, const char *returnType, NSUInteger argumentCount) {
    NSMethodSignature *signature = [frameClass instanceMethodSignatureForSelector:selector];
    // The two implicit arguments are self and _cmd. Compare the return type alone
    // so argument offsets in the full encoding don't affect the check.
    return signature && signature.numberOfArguments == argumentCount + 2 &&
        strcmp(signature.methodReturnType, returnType) == 0;
}

Class TitlePrefixFrameClass(Class frameClass) {
    if (frameClass != [NSThemeFrame class] ||
        !HasMethodSignature(frameClass, @selector(_titlebarTitleRect), @encode(NSRect), 0) ||
        !HasMethodSignature(frameClass, @selector(_maxTitlebarTitleRect), @encode(NSRect), 0) ||
        !HasMethodSignature(frameClass, @selector(_titleControlRect), @encode(NSRect), 0)) {
        return Nil;
    }
    // _defaultCenteredTitlebarTitleRect was added in macOS 26.
    SEL centeredTitleRect = @selector(_defaultCenteredTitlebarTitleRect);
    if ([frameClass instancesRespondToSelector:centeredTitleRect] && !HasMethodSignature(frameClass, centeredTitleRect, @encode(NSRect), 0)) {
        return Nil;
    }
    return [TitlePrefixFrame class];
}

@implementation TitlePrefixFrame

- (NSRect)_titlebarTitleRect {
    NSRect rect = [super _titlebarTitleRect];
    Window *window = (Window *)self.window;
    NSView *prefix = window.titlePrefixView;
    if (!prefix || !window.representedURL) {
        return rect;
    }

    CGFloat width = prefix.frame.size.width;
    NSRect maxRect = [self _maxTitlebarTitleRect];
    // macOS 26 added leading titles and this method. Earlier titles are centered.
    BOOL isCentered = ![self respondsToSelector:@selector(_defaultCenteredTitlebarTitleRect)] ||
        fabs(NSMinX(rect) - NSMinX([self _defaultCenteredTitlebarTitleRect])) < 0.5;

    rect.origin.x += isCentered ? round(width / 2) : width;
    rect.origin.x = MAX(NSMinX(rect), NSMinX(maxRect) + width);
    rect.size.width = MAX(0, MIN(NSWidth(rect), NSMaxX(maxRect) - NSMinX(rect)));
    return rect;
}

- (void)layout {
    [super layout];

    Window *window = (Window *)self.window;
    NSView *prefix = window.titlePrefixView;
    // Untitled tabs have no native proxy to anchor the folder to.
    if (!window.representedURL) {
        [prefix removeFromSuperview];
        return;
    }
    NSButton *proxyIcon = [window standardWindowButton:NSWindowDocumentIconButton];
    NSView *titlebarView = proxyIcon.superview;
    // A window without a represented file has no document proxy.
    if (!prefix || !proxyIcon || !titlebarView) {
        [prefix removeFromSuperview];
        return;
    }
    if (prefix.superview != titlebarView) {
        [titlebarView addSubview:prefix];
    }

    // Full screen puts the title bar in a separate window. Its x coordinates still
    // match the frame's, but align y with the proxy icon rather than converting it.
    CGFloat x = NSMinX([self _titleControlRect]) - NSWidth(prefix.frame);
    [prefix setFrameOrigin:NSMakePoint(x, NSMaxY(proxyIcon.frame) - NSHeight(prefix.frame))];
}

@end
