#pragma once

#import <UIKit/UIKit.h>
// QuartzCore private API (theos vendor headers), present on iOS 15 - 17.
#import <QuartzCore/CABackdropLayer.h>
#import <QuartzCore/CAFilter.h>

@interface UIWindow (DePukePrivate)
- (void)_setSecure:(BOOL)secure;
@end

@class DePukeDotView;

@interface DePukeOverlayViewController : UIViewController
@end

@interface DePukeOverlayWindow : UIWindow

@property (nonatomic, strong, readonly) NSMutableArray<DePukeDotView *> *dotViews;
@property (nonatomic, assign) CGFloat dotSize;
@property (nonatomic, assign) CGFloat dotAlpha;

- (instancetype)initWithWindowScene:(UIWindowScene *)windowScene;
// Dot count is fixed per device and orientation, like iOS 18 (RESEARCH.md section 4).
- (void)configureDotsWithSize:(CGFloat)size alpha:(CGFloat)alpha themeMode:(NSInteger)themeMode;
// Scrolls the lattice by delta (points). motion is the processed cue in G,
// used to widen the visible edge band and grow the dots.
- (void)advanceDotsBy:(CGPoint)delta motion:(CGPoint)motion interval:(CFTimeInterval)dt;
- (void)resetDotPhase;
- (void)relayoutDots;
// Orientation of the app on screen (SpringBoard's activeInterfaceOrientation).
// The dot canvas is rotated to it even when the window itself does not rotate
// (rotation lock on while an app forces landscape).
- (void)setContentOrientation:(UIInterfaceOrientation)orientation;
// Orientation the dots are actually drawn in, measured against the screen's
// fixed (portrait) space. Feeds the motion model.
- (UIInterfaceOrientation)dotSpaceOrientation;

@end

@interface DePukeDotView : UIView
@property (nonatomic, assign) CGPoint latticePoint; // rest position in the lattice (window points)
@property (nonatomic, assign) CGFloat currentScale; // filtered size scale, -1 = unset (snap)
@property (nonatomic, assign) CGFloat visibleState; // Apple's [elem+0x38]: 1 shown, 0 hidden, -1 unset
// YES when the dot samples the content behind it (iOS 18 style). NO means the
// backdrop could not be created and the dot falls back to a solid theme color.
@property (nonatomic, assign, readonly, getter=isAdaptive) BOOL adaptive;
// Only used by the solid-color fallback. Kept for future visual styles.
- (void)applyTheme:(NSInteger)themeMode;
@end
