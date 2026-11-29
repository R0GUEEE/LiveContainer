//
//  LCMachOEditor.h
//  LiveContainer
//
//  Minimal in-place Mach-O patcher used by the host app only. Kept so the
//  target's file list matches the project file; no Swift code calls it in this
//  build.
//

#import <Foundation/Foundation.h>

@interface LCMachOEditor : NSObject
@end
