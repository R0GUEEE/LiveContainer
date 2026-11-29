//
//  macho_patch.h
//  LiveContainerSwiftUI
//
//  File-level Mach-O edits used by the tweak importer. All three return nil on
//  success and a user-presentable error string otherwise. They patch a copy on
//  disk in place and never sign the result (the app signs tweaks later).
//

#import <Foundation/Foundation.h>
#import "LCMachOUtils.h"

/// Rewrites the LC_LOAD_DYLIB pointing at the tweak's own binary so a dylib
/// copied out of a .deb loads from the shipped path.
extern NSString * _Nullable LCMachOChangeDylibPathAtPath(const char *path,
                                                          const char *oldPath,
                                                          const char *newPath);

/// Sets LC_ID_DYLIB's install name (used when a framework is flattened to a dylib).
extern NSString * _Nullable LCMachOSetDylibIDAtPath(const char *path, const char *newID);

/// Adds LC_RPATH entries if there is spare room in the load-command area.
extern NSString * _Nullable LCMachOEnsureRPathAtPath(const char *path, const char *rpath);
