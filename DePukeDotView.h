#pragma once

#import <UIKit/UIKit.h>

// One cue dot. Samples the content behind it through an adaptive backdrop
// layer (iOS 18 style), or falls back to a solid color.
@interface DePukeDotView : UIView
@property (nonatomic, assign) CGPoint latticePoint; // rest position in the lattice (canvas points)
@property (nonatomic, assign) CGFloat currentScale; // filtered size scale, -1 = unset (snap)
@property (nonatomic, assign) CGFloat visibleState; // Apple's [elem+0x38]: 1 shown, 0 hidden, -1 unset
// YES when the dot samples the content behind it (iOS 18 style). NO means the
// backdrop could not be created and the dot falls back to a solid color.
@property (nonatomic, assign, readonly, getter=isAdaptive) BOOL adaptive;
// Tints the backdrop (iOS 27 Color setting), or colors the solid fallback.
- (void)applyTintColor:(NSInteger)tint;
@end
