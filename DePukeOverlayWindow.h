#pragma once

#import <UIKit/UIKit.h>

@interface UIWindow (DePukePrivate)
- (void)_setSecure:(BOOL)secure;
@end

@interface DePukeOverlayViewController : UIViewController
@end

// Pass-through window above everything. Hosts a canvas rotated to the app's
// orientation and hands it to the active pattern renderer (DePukeRenderer.h).
@interface DePukeOverlayWindow : UIWindow

- (instancetype)initWithWindowScene:(UIWindowScene *)windowScene;
// Dot count is fixed per device and orientation (RESEARCH.md sections 4, 9.4).
// Mirrors iOS 27 Customize Appearance: Larger Dots (plus Small), More Dots and
// Color. sizeMode: 0 Small, 1 Default, 2 Larger. dotTint: 0 grayscale,
// 1 red, 2 orange, 3 yellow, 4 green, 5 blue, 6 purple.
// Pattern: 0 Regular (lattice), 1 Dynamic (particles). Call before configureDots.
- (void)setPattern:(NSInteger)pattern;
- (void)configureDotsWithSizeMode:(NSInteger)sizeMode
                        moreDots:(BOOL)moreDots
                           alpha:(CGFloat)alpha
                         dotTint:(NSInteger)dotTint;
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
