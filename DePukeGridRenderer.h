#pragma once

#import "DePukeRenderer.h"

// Pattern "Regular": Apple's scrolling lattice of adaptive dots that show only
// near the left/right edges (RESEARCH.md sections 4 and 9.4).
@interface DePukeGridRenderer : NSObject <DePukeRenderer>
@end
