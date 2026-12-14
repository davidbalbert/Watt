//
//  NSWindow+Private.h
//  Watt
//
//  Created by David Albert on 12/9/26.
//

#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface NSWindow (Private)

// The class AppKit instantiates for the window's frame view, which draws the title bar.
// Normally NSThemeFrame.
+ (Class)frameViewClassForStyleMask:(NSWindowStyleMask)styleMask;

@end

// Returns nil when AppKit's frame class or title method signatures aren't compatible.
Class _Nullable TitlePrefixFrameClass(Class frameClass);

NS_ASSUME_NONNULL_END
