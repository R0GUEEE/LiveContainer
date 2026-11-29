#import "unarchive.h"

#include "archive.h"
#include "archive_entry.h"

static int
copy_data(struct archive *ar, struct archive *aw, NSProgress *progress)
{
  int r;
  const void *buff;
  size_t size;
  la_int64_t offset;

  for (;;) {
    r = archive_read_data_block(ar, &buff, &size, &offset);
    if (r == ARCHIVE_EOF)
      return (ARCHIVE_OK);
    if (r < ARCHIVE_OK)
      return (r);
    r = archive_write_data_block(aw, buff, size, offset);
    if (r < ARCHIVE_OK) {
      fprintf(stderr, "%s\n", archive_error_string(aw));
      return (r);
    }
    progress.completedUnitCount += size;
  }
}

int extract(NSString* fileToExtract, NSString* extractionPath, NSProgress* progress)
{
    struct archive *a;
    struct archive *ext;
    struct archive_entry *entry;
    int flags;
    int r;

    /* Select which attributes we want to restore. */
    flags = ARCHIVE_EXTRACT_TIME;
    flags |= ARCHIVE_EXTRACT_PERM;
    flags |= ARCHIVE_EXTRACT_ACL;
    flags |= ARCHIVE_EXTRACT_FFLAGS;

    // Calculate decompressed size
    a = archive_read_new();
    archive_read_support_format_all(a);
    archive_read_support_filter_all(a);
    if ((r = archive_read_open_filename(a, fileToExtract.fileSystemRepresentation, 10240))) {
        archive_read_free(a);
        return 1;
    }
    while ((r = archive_read_next_header(a, &entry)) != ARCHIVE_EOF) {
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\n", archive_error_string(a));
        if (r < ARCHIVE_WARN) {
            archive_read_close(a);
            archive_read_free(a);
            return 1;
        }
        progress.totalUnitCount += archive_entry_size(entry);
    }
    archive_read_close(a);
    archive_read_free(a);

    // Re-open the archive and extract
    a = archive_read_new();
    archive_read_support_format_all(a);
    archive_read_support_filter_all(a);
    if ((r = archive_read_open_filename(a, fileToExtract.fileSystemRepresentation, 10240))) {
        archive_read_free(a);
        return 1;
    }
    ext = archive_write_disk_new();
    archive_write_disk_set_options(ext, flags);
    archive_write_disk_set_standard_lookup(ext);

    while ((r = archive_read_next_header(a, &entry)) != ARCHIVE_EOF) {
        if (r == ARCHIVE_EOF)
            break;
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\n", archive_error_string(a));
        if (r < ARCHIVE_WARN)
            break;
        
        NSString* currentFile = [NSString stringWithUTF8String:archive_entry_pathname(entry)];
        NSString* fullOutputPath = [extractionPath stringByAppendingPathComponent:currentFile];
        //printf("extracting %@ to %@\n", currentFile, fullOutputPath);
        archive_entry_set_pathname(entry, fullOutputPath.fileSystemRepresentation);
        
        r = archive_write_header(ext, entry);
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\n", archive_error_string(ext));
        else if (archive_entry_size(entry) > 0) {
            r = copy_data(a, ext, progress);
            if (r < ARCHIVE_OK)
                fprintf(stderr, "%s\n", archive_error_string(ext));
            if (r < ARCHIVE_WARN)
                break;
        }
        r = archive_write_finish_entry(ext);
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\n", archive_error_string(ext));
        if (r < ARCHIVE_WARN)
            break;
    }
    archive_read_close(a);
    archive_read_free(a);
    archive_write_close(ext);
    archive_write_free(ext);
    
    return 0;
}

#pragma mark - Safe extraction (tweak importer)

// Lexically normalises an archive entry path and drops any "../" escape so the
// result always stays under the extraction root.
static NSString *LCSafeEntryPath(NSString *rawPath, LCArchiveExtractOptions options)
{
    NSString *path = rawPath ?: @"";
    if (options & LCArchiveExtractOptionStripLeadingSlashes) {
        while ([path hasPrefix:@"/"]) {
            path = [path substringFromIndex:1];
        }
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *component in [path componentsSeparatedByString:@"/"]) {
        if (component.length == 0 || [component isEqualToString:@"."]) {
            continue;
        }
        if ([component isEqualToString:@".."]) {
            if (parts.count > 0) {
                [parts removeLastObject];
            }
            continue;
        }
        [parts addObject:component];
    }
    return [parts componentsJoinedByString:@"/"];
}

static BOOL LCLinkEscapesRoot(NSString *root, NSString *linkTarget, NSString *entryPath)
{
    if ([linkTarget isAbsolutePath]) {
        return YES;
    }
    NSString *resolved = [[[entryPath stringByDeletingLastPathComponent]
                           stringByAppendingPathComponent:linkTarget] stringByStandardizingPath];
    NSString *standardRoot = [root stringByStandardizingPath];
    return ![resolved isEqualToString:standardRoot] &&
           ![resolved hasPrefix:[standardRoot stringByAppendingString:@"/"]];
}

NSString *LCExtractArchiveAtPath(NSString *archivePath,
                                 NSString *destinationPath,
                                 LCArchiveExtractOptions options,
                                 NSProgress *progress)
{
    struct archive *a = archive_read_new();
    struct archive *ext = archive_write_disk_new();
    struct archive_entry *entry;
    int r;
    NSString *error = nil;

    int flags = ARCHIVE_EXTRACT_TIME;
    if (options & LCArchiveExtractOptionNormalizePermissions) {
        flags |= ARCHIVE_EXTRACT_PERM;
    } else {
        flags |= ARCHIVE_EXTRACT_PERM | ARCHIVE_EXTRACT_ACL | ARCHIVE_EXTRACT_FFLAGS;
    }

    archive_read_support_format_all(a);
    archive_read_support_filter_all(a);
    archive_write_disk_set_options(ext, flags);
    archive_write_disk_set_standard_lookup(ext);

    if ((r = archive_read_open_filename(a, archivePath.fileSystemRepresentation, 10240)) != ARCHIVE_OK) {
        error = @(archive_error_string(a) ?: "unable to open archive");
        archive_read_free(a);
        archive_write_free(ext);
        return error;
    }

    while ((r = archive_read_next_header(a, &entry)) != ARCHIVE_EOF) {
        if (r < ARCHIVE_WARN) {
            error = @(archive_error_string(a) ?: "unable to read archive header");
            break;
        }

        NSString *rawName = @(archive_entry_pathname(entry) ?: "");
        NSString *safeName = LCSafeEntryPath(rawName, options);
        if (safeName.length == 0) {
            continue;
        }

        NSString *entryPath = [destinationPath stringByAppendingPathComponent:safeName];
        NSString *linkTarget = archive_entry_symlink(entry) ? @(archive_entry_symlink(entry)) : nil;

        if (linkTarget) {
            BOOL skip = NO;
            if (options & LCArchiveExtractOptionRejectAbsoluteLinks && [linkTarget isAbsolutePath]) {
                skip = YES;
            }
            if (options & LCArchiveExtractOptionSkipUnsafeLinks &&
                LCLinkEscapesRoot(destinationPath, linkTarget, safeName)) {
                skip = YES;
            }
            if (skip) {
                continue;
            }
        }

        if (options & LCArchiveExtractOptionNormalizePermissions) {
            mode_t mode = archive_entry_perm(entry);
            archive_entry_set_perm(entry, (mode & 0100) ? 0755 : 0644);
        }

        archive_entry_set_pathname(entry, entryPath.fileSystemRepresentation);

        r = archive_write_header(ext, entry);
        if (r < ARCHIVE_WARN) {
            error = @(archive_error_string(ext) ?: "unable to write entry");
            break;
        }
        if (archive_entry_size(entry) > 0) {
            if ((r = copy_data(a, ext, progress)) < ARCHIVE_WARN) {
                error = @(archive_error_string(ext) ?: "unable to write entry data");
                break;
            }
        }
        archive_write_finish_entry(ext);
        progress.completedUnitCount += 1;
    }

    archive_read_close(a);
    archive_read_free(a);
    archive_write_close(ext);
    archive_write_free(ext);
    return error;
}
