#pragma once

#import "DePukeRenderer.h"

// Pattern "Dynamic": loose particles near the left/right edges that drift with
// the cue instead of a fixed lattice (RESEARCH.md section 9.5). DePuke's
// emulation of Apple's VFX particle scene, which needs VFX.framework (iOS 26+).
@interface DePukeDynamicRenderer : NSObject <DePukeRenderer>
@end
