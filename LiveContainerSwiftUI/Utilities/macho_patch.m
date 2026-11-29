//
//  macho_patch.m
//  LiveContainerSwiftUI
//

#import "macho_patch.h"

#import <string.h>
#import <stdlib.h>

// Room left for rewrites: LCParseMachO hands us the whole header mapping, and we
// re-parse it here with our own cursor so nothing is assumed about layout.
typedef struct {
    struct mach_header_64 *header;
    uintptr_t end;
} LCMachOCursor;

static struct load_command *LCNextCommand(LCMachOCursor *cursor, uint32_t *seen)
{
    uintptr_t pc = (uintptr_t)cursor->header + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < *seen; i++) {
        struct load_command *cmd = (struct load_command *)pc;
        if (cmd->cmdsize == 0) {
            return NULL;
        }
        pc += cmd->cmdsize;
    }
    if (pc >= cursor->end) {
        return NULL;
    }
    return (struct load_command *)pc;
}

static uintptr_t LCHeaderCommandsEnd(struct mach_header_64 *header)
{
    return (uintptr_t)header + sizeof(struct mach_header_64) + header->sizeofcmds;
}

NSString *LCMachOChangeDylibPathAtPath(const char *path, const char *oldPath, const char *newPath)
{
    if (!path || !oldPath || !newPath) {
        return @"invalid arguments";
    }
    __block NSString *result = nil;
    __block BOOL found = NO;

    NSString *parseError = LCParseMachO(path, false, ^(const char *filePath, struct mach_header_64 *header, int fd, void *filePtr) {
        uintptr_t start = (uintptr_t)header;
        uintptr_t end = LCHeaderCommandsEnd(header);
        LCMachOCursor cursor = { header, end };
        uint32_t seen = 0;
        struct load_command *cmd = NULL;

        while ((cmd = LCNextCommand(&cursor, &seen)) != NULL) {
            seen++;
            if (cmd->cmdsize == 0 || (uintptr_t)cmd + cmd->cmdsize > end) {
                break;
            }
            if (cmd->cmd != LC_LOAD_DYLIB && cmd->cmd != LC_LOAD_WEAK_DYLIB && cmd->cmd != LC_ID_DYLIB) {
                continue;
            }
            struct dylib_command *dylib = (struct dylib_command *)cmd;
            char *name = (char *)cmd + dylib->dylib.name.offset;
            if (strncmp(name, oldPath, cmd->cmdsize - dylib->dylib.name.offset) != 0) {
                continue;
            }
            size_t nameSpace = cmd->cmdsize - dylib->dylib.name.offset;
            if (strlen(newPath) + 1 > nameSpace) {
                result = @"dylib path does not fit in the existing load command";
                return;
            }
            bzero(name, nameSpace);
            strlcpy(name, newPath, nameSpace);
            found = YES;
            (void)start;
            return;
        }
        result = @"dylib load command not found";
    });

    if (result) {
        return result;
    }
    if (parseError) {
        return parseError;
    }
    if (!found) {
        return @"dylib path was not rewritten";
    }
    return nil;
}

NSString *LCMachOSetDylibIDAtPath(const char *path, const char *newID)
{
    if (!path || !newID) {
        return @"invalid arguments";
    }
    __block NSString *result = nil;

    NSString *parseError = LCParseMachO(path, false, ^(const char *filePath, struct mach_header_64 *header, int fd, void *filePtr) {
        uintptr_t end = LCHeaderCommandsEnd(header);
        LCMachOCursor cursor = { header, end };
        uint32_t seen = 0;
        struct load_command *cmd = NULL;

        while ((cmd = LCNextCommand(&cursor, &seen)) != NULL) {
            seen++;
            if (cmd->cmdsize == 0 || (uintptr_t)cmd + cmd->cmdsize > end) {
                break;
            }
            if (cmd->cmd != LC_ID_DYLIB) {
                continue;
            }
            struct dylib_command *dylib = (struct dylib_command *)cmd;
            char *name = (char *)cmd + dylib->dylib.name.offset;
            size_t nameSpace = cmd->cmdsize - dylib->dylib.name.offset;
            if (strlen(newID) + 1 > nameSpace) {
                result = @"install name does not fit in the existing LC_ID_DYLIB command";
                return;
            }
            bzero(name, nameSpace);
            strlcpy(name, newID, nameSpace);
            return;
        }
        result = @"LC_ID_DYLIB not present";
    });

    return result ?: parseError;
}

NSString *LCMachOEnsureRPathAtPath(const char *path, const char *rpath)
{
    if (!path || !rpath) {
        return @"invalid arguments";
    }
    LCParseMachO(path, false, ^(const char *filePath, struct mach_header_64 *header, int fd, void *filePtr) {
        // LCPatchAddRPath already dedupes LC_RPATH entries and refuses to grow the
        // header past the first section's file offset.
        LCPatchAddRPath(rpath, header);
    });

    return parseError;
}
