#pragma once

#import <UIKit/UIKit.h>

// One cue dot. Samples the content behind it through an adaptive backdrop
// layer (iOS 18 style).
@interface DePukeDotView : UIView
@property (nonatomic, assign) CGPoint latticePoint; // rest position in the lattice (canvas points)
@property (nonatomic, assign) CGFloat currentScale; // filtered size scale, -1 = unset (snap)
@property (nonatomic, assign) CGFloat visibleState; // Apple's [elem+0x38]: 1 shown, 0 hidden, -1 unset
// Tints the backdrop (iOS 27 Color setting).
- (void)applyTintColor:(NSInteger)tint;
// Resets the transform and sets the untransformed size.
- (void)setDotSize:(CGFloat)size;
// Per-frame updates. They only touch the view when a value really changed, so
// a still dot costs no Core Animation commit.
- (void)showAtCenter:(CGPoint)center scale:(CGFloat)scale alpha:(CGFloat)alpha;
- (void)hideDot;
@end
