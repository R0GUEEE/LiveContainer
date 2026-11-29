//
//  unarchive.h
//  LiveContainerSwiftUI
//

#import <Foundation/Foundation.h>

/// Extracts any libarchive-supported archive into `extractionPath`.
/// Returns 0 on success, non-zero when the archive could not be opened.
extern int extract(NSString* fileToExtract, NSString* extractionPath, NSProgress* progress);

/// Extraction policy flags for `LCExtractArchiveAtPath`.
typedef NS_OPTIONS(NSUInteger, LCArchiveExtractOptions) {
    LCArchiveExtractOptionNone = 0,
    /// Skip symlinks/hardlinks whose target escapes the extraction root.
    LCArchiveExtractOptionSkipUnsafeLinks = 1 << 0,
    /// Turn "/etc/foo" into "<root>/etc/foo" instead of failing or writing outside.
    LCArchiveExtractOptionStripLeadingSlashes = 1 << 1,
    /// Force owner rw and honour only the executable bit from the archive.
    LCArchiveExtractOptionNormalizePermissions = 1 << 2,
    /// Skip absolute symlink targets even when they do not escape lexically.
    LCArchiveExtractOptionRejectAbsoluteLinks = 1 << 3,
};

/// Extract `archivePath` into `destinationPath` honouring `options`.
/// Returns nil on success, or a user-presentable error string.
extern NSString * _Nullable LCExtractArchiveAtPath(NSString *archivePath,
                                                   NSString *destinationPath,
                                                   LCArchiveExtractOptions options,
                                                   NSProgress * _Nullable progress);
