#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <objc/runtime.h>
#import "../LiveContainer/utils.h"
#import "../litehook/src/litehook.h"

/*
 * Guest-side livehook.
 *
 * The TweakLoader target in LiveContainer.xcodeproj is a dynamic library built
 * from C sources (main.c, litehook.c, utils.m) — the livehook variant from
 * LiveContainer's CydiaSubstrate replacement, not the newer Objective-C
 * tweak-injection dylib. Every symbol used here is declared by the sources the
 * target actually compiles, so it links without any Swift-only pieces.
 */

extern void init_hook(void);

static void LCPresentError(NSString *text) {
    NSLog(@"[TweakLoader] %@", text);
    if (![NSUserDefaults.standardUserDefaults boolForKey:@"LCShowTweakLoaderErrors"]) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"TweakLoader"
                                                                       message:text
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        UIWindow *window = UIApplication.sharedApplication.windows.firstObject;
        [window.rootViewController presentViewController:alert animated:YES completion:nil];
    });
}

static void LCLoadCydiaSubstrate(NSString *bundlePath, NSMutableArray *errors) {
    char substratePath[PATH_MAX];
    snprintf(substratePath, sizeof(substratePath), "%s/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
             bundlePath.fileSystemRepresentation);
    if (dlopen(substratePath, RTLD_LAZY | RTLD_GLOBAL) == NULL) {
        const char *err = dlerror();
        if (err) {
            [errors addObject:@(err)];
        }
    }
}

static void LCLoadTweaksInFolder(NSString *folder, NSMutableArray *errors) {
    BOOL isDir = NO;
    if (![NSFileManager.defaultManager fileExistsAtPath:folder isDirectory:&isDir] || !isDir) {
        return;
    }

    NSArray<NSString *> *entries = [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil];
    NSArray<NSString *> *disabled = [NSUserDefaults.guestAppInfo[@"disabledItems"] isKindOfClass:NSArray.class]
        ? NSUserDefaults.guestAppInfo[@"disabledItems"]
        : @[];

    for (NSString *entry in entries) {
        NSString *path = [folder stringByAppendingPathComponent:entry];
        NSString *fileType = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil][NSFileType];
        BOOL entryIsDir = [fileType isEqual:NSFileTypeDirectory];

        BOOL isDylib = [path hasSuffix:@".dylib"];
        BOOL isFramework = entryIsDir && [path hasSuffix:@".framework"];
        if (!isDylib && !isFramework) {
            if (entryIsDir) {
                LCLoadTweaksInFolder(path, errors);
            }
            continue;
        }

        if ([disabled containsObject:entry]) {
            NSLog(@"[TweakLoader] skipped disabled tweak %@", entry);
            continue;
        }

        NSString *binaryPath = path;
        if (isFramework) {
            NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:@"Info.plist"]];
            NSString *executable = info[@"CFBundleExecutable"];
            if (![executable isKindOfClass:NSString.class] || executable.length == 0) {
                [errors addObject:[NSString stringWithFormat:@"Unable to load %@: missing CFBundleExecutable", entry]];
                continue;
            }
            binaryPath = [path stringByAppendingPathComponent:executable];
        }

        if (dlopen(binaryPath.fileSystemRepresentation, RTLD_LAZY | RTLD_GLOBAL) == NULL) {
            const char *err = dlerror();
            [errors addObject:err ? @(err) : [NSString stringWithFormat:@"dlopen(%@): unknown error", binaryPath]];
        } else {
            NSLog(@"[TweakLoader] loaded %@", entry);
        }
    }
}

__attribute__((constructor))
static void TweakLoaderInit(void) {
    @autoreleasepool {
        // Install the kernel/libsystem shims livehook relies on. init_hook() is
        // idempotent and lives in utils.m of this same target.
        init_hook();

        const char *globalFolderC = getenv("LC_GLOBAL_TWEAKS_FOLDER");
        const char *globalPathC = getenv("LC_GLOBAL_TWEAKS_PATH");
        const char *containerPathC = getenv("LC_CONTAINER_TWEAK_PATH");
        const char *folderNameC = getenv("LC_TWEAK_FOLDER_NAME");

        NSString *globalFolder = globalFolderC ? @(globalFolderC) : nil;
        NSString *globalPath = globalPathC ? @(globalPathC) : globalFolder;
        NSString *containerPath = containerPathC ? @(containerPathC) : nil;
        NSString *folderName = folderNameC ? @(folderNameC) : nil;

        unsetenv("LC_GLOBAL_TWEAKS_FOLDER");
        unsetenv("LC_GLOBAL_TWEAKS_PATH");
        unsetenv("LC_CONTAINER_TWEAK_PATH");
        unsetenv("LC_TWEAK_FOLDER_NAME");

        if ([NSUserDefaults.guestAppInfo[@"dontInjectTweakLoader"] boolValue]) {
            NSLog(@"[TweakLoader] injection disabled for this app");
            return;
        }
        if (globalFolder.length == 0) {
            return;
        }

        NSMutableArray<NSString *> *errors = [NSMutableArray array];
        LCLoadCydiaSubstrate(NSUserDefaults.lcMainBundle.bundlePath, errors);
        LCLoadTweaksInFolder(globalPath ?: globalFolder, errors);
        if (folderName.length > 0) {
            NSString *selected = containerPath ?: [globalFolder stringByAppendingPathComponent:folderName];
            LCLoadTweaksInFolder(selected, errors);
        }

        if (errors.count > 0) {
            LCPresentError([errors componentsJoinedByString:@"\n"]);
        }
    }
}
