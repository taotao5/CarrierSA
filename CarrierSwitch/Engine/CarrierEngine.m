#import "CarrierEngine.h"
#import "WQAccess.h"
#import "WQAccessSafety.h"
#import "WQHotdog.h"

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#ifndef UF_IMMUT
#define UF_IMMUT 0x0002
#endif

NSString * const CSCarrierBundlesRootPath = @"/private/var/mobile/Library/Carrier Bundles";
NSString * const CSCarrierBundleLinksPath = @"/private/var/mobile/Library/Carrier Bundles/BundleLinks";
NSString * const CSCarrier1LinkName = @"Carrier1Bundle.bundle";
NSString * const CSCarrier2LinkName = @"Carrier2Bundle.bundle";
NSString * const CSCMCCBundlePath = @"/System/Library/Carrier Bundles/iPhone/46002";
NSString * const CSCMCCNamedBundlePath = @"/System/Library/Carrier Bundles/iPhone/CMCC_cn.bundle";
NSString * const CSCMHKBundlePath = @"/System/Library/Carrier Bundles/iPhone/45412";
NSString * const CSCMHKNamedBundlePath = @"/System/Library/Carrier Bundles/iPhone/CMCC_hk.bundle";
NSString * const CSNonPublicBundlePath = @"/System/Library/Carrier Bundles/iPhone/NonPublicNetwork.bundle";
NSString * const CSNonPublicDerPriRelPath = @"../../../../../../System/Library/Carrier Bundles/iPhone/NonPublicNetwork.bundle/overrides_V53_V54_V57.der.pri";
NSString * const CSNonPublicDerPriVersion = @"0.1.161";

@implementation CSBackupItem
@end

@implementation CSWorkspaceStatus
@end

@implementation CSOperationResult
@end

static BOOL CSValidLinkName(NSString *linkName)
{
    return [linkName isEqualToString:CSCarrier1LinkName] || [linkName isEqualToString:CSCarrier2LinkName];
}

static NSString *CSBackupPrefix(NSString *linkName)
{
    return [linkName stringByAppendingString:@"."];
}

static NSString *CSErrorText(int error)
{
    const char *text = strerror(error);
    return text ? [NSString stringWithUTF8String:text] : @"Unknown error";
}

static BOOL CSIsDenied(int error)
{
    return error == EACCES || error == EPERM;
}

static BOOL CSLstat(NSString *path, struct stat *st)
{
    int saved = errno;
    if (lstat(path.fileSystemRepresentation, st) == 0) return YES;
    int error = errno;
    if (!CSIsDenied(error)) { errno = error; return NO; }
    BOOL ok = wq_stat(path, st);
    if (!ok && errno == 0) errno = saved;
    return ok;
}

static NSString *_Nullable CSReadLink(NSString *path)
{
    char buffer[PATH_MAX] = {0};
    ssize_t length = readlink(path.fileSystemRepresentation, buffer, sizeof(buffer) - 1);
    if (length < 0 && CSIsDenied(errno)) {
        NSString *parent = path.stringByDeletingLastPathComponent;
        if (parent.length) wq_grant(parent);
        length = readlink(path.fileSystemRepresentation, buffer, sizeof(buffer) - 1);
        if (length < 0 && CSIsDenied(errno)) {
            wq_grant(path);
            length = readlink(path.fileSystemRepresentation, buffer, sizeof(buffer) - 1);
        }
    }
    if (length <= 0 || (NSUInteger)length >= sizeof(buffer)) return nil;
    return [[NSString alloc] initWithBytes:buffer length:(NSUInteger)length encoding:NSUTF8StringEncoding];
}

static CSLinkKind CSLinkKindFromMode(mode_t mode)
{
    if (S_ISLNK(mode)) return CSLinkKindSymbolicLink;
    if (S_ISDIR(mode)) return CSLinkKindDirectory;
    if (S_ISREG(mode)) return CSLinkKindRegularFile;
    return CSLinkKindOther;
}

static BOOL CSValidPath(NSString *path)
{
    if (![path isKindOfClass:NSString.class] || !path.length || ![path isAbsolutePath]) return NO;
    if ([path rangeOfString:@"\0"].location != NSNotFound) return NO;
    for (NSString *part in path.pathComponents) {
        if ([part isEqualToString:@".."] || [part isEqualToString:@"."]) return NO;
    }
    return YES;
}

static BOOL CSValidBackupName(NSString *name)
{
    if (![name isKindOfClass:NSString.class] || !name.length) return NO;
    if ([name containsString:@"/"] || [name rangeOfString:@"\0"].location != NSNotFound) return NO;
    if ([name isEqualToString:@"."] || [name isEqualToString:@".."]) return NO;
    return YES;
}

/// Only names this app generates: "<link>.carrierswitch-….bak" from a switch
/// and "<link>.carrierswitch.replaced-…" from a restore. Backups the user made
/// by hand never match.
static BOOL CSIsAutomaticBackupName(NSString *name, NSString *linkName)
{
    NSString *switchPrefix = [linkName stringByAppendingString:@".carrierswitch-"];
    NSString *restorePrefix = [linkName stringByAppendingString:@".carrierswitch.replaced-"];
    return ([name hasPrefix:switchPrefix] && [name hasSuffix:@".bak"]) || [name hasPrefix:restorePrefix];
}

static NSDictionary<NSString *, NSNumber *> *_Nullable CSIdentity(NSString *path)
{
    return wq_item_identity(path);
}

static CSWorkspaceStatus *CSBaseStatus(NSString *directoryPath, NSString *linkName)
{
    CSWorkspaceStatus *status = [CSWorkspaceStatus new];
    status.directoryPath = WQCanonicalVarPath(directoryPath);
    status.linkName = linkName ?: @"";
    status.backups = @[];
    status.hotdogStatus = wq_hotdog_status() ?: @"unknown";
    status.hotdogCarrierState = (NSInteger)wq_hotdog_carrier_state();
    status.worseQueryAvailable = wq_worse_query_available();
    status.appGroupIdentifier = wq_app_group();
    return status;
}

CSWorkspaceStatus *CSInspectWorkspace(NSString *directoryPath, NSString *linkName)
{
    NSString *directory = WQCanonicalVarPath(directoryPath ?: @"");
    CSWorkspaceStatus *status = CSBaseStatus(directory, linkName);
    if (!CSValidPath(directory)) {
        status.accessError = @"无效的 BundleLinks 路径";
        return status;
    }
    if (!CSValidLinkName(linkName)) {
        status.accessError = @"不支持的卡槽链接名";
        return status;
    }

    struct stat directoryStat;
    if (!CSLstat(directory, &directoryStat)) {
        int error = errno;
        if (error == ENOENT) {
            status.accessError = @"找不到 BundleLinks 目录";
        } else if (CSIsDenied(error)) {
            // A Hotdog token is scoped per path. Asking for the directory is
            // the only way to tell a file-permission refusal from a sandbox
            // refusal; wq_stat has already made that attempt when denied.
            status.accessError = [NSString stringWithFormat:@"没有读取 BundleLinks 的权限（%@）", CSErrorText(error)];
        } else {
            status.accessError = [NSString stringWithFormat:@"无法读取 BundleLinks：%@", CSErrorText(error)];
        }
        status.hotdogStatus = wq_hotdog_status() ?: @"unknown";
        status.hotdogCarrierState = (NSInteger)wq_hotdog_carrier_state();
        return status;
    }

    if (!S_ISDIR(directoryStat.st_mode)) {
        status.accessError = @"BundleLinks 路径不是一个文件夹";
        return status;
    }

    status.directoryExists = YES;
    status.directoryMode = (unsigned int)(directoryStat.st_mode & 07777);
    status.directoryModeString = [NSString stringWithFormat:@"%04o", status.directoryMode];

    NSString *listError = nil;
    NSArray<NSString *> *names = wq_list(directory, &listError);
    if (!names) {
        status.accessError = [NSString stringWithFormat:@"没有列出 BundleLinks 的权限%@",
                              listError.length ? [NSString stringWithFormat:@"（%@）", listError] : @""];
        status.hotdogStatus = wq_hotdog_status() ?: @"unknown";
        status.hotdogCarrierState = (NSInteger)wq_hotdog_carrier_state();
        return status;
    }

    status.accessReady = YES;
    status.directoryReadable = YES;

    NSString *linkPath = [directory stringByAppendingPathComponent:linkName];
    struct stat linkStat;
    if (CSLstat(linkPath, &linkStat)) {
        status.linkKind = CSLinkKindFromMode(linkStat.st_mode);
        if (status.linkKind == CSLinkKindSymbolicLink) {
            status.linkTarget = CSReadLink(linkPath);
            if (!status.linkTarget.length) {
                status.linkKind = CSLinkKindOther;
            } else {
                struct stat targetStat;
                if (CSLstat(status.linkTarget, &targetStat)) {
                    status.linkTargetExists = YES;
                    status.linkTargetIsDirectory = S_ISDIR(targetStat.st_mode);
                }
            }
        }
    } else if (errno != ENOENT) {
        status.linkKind = CSLinkKindOther;
    }

    NSMutableArray<CSBackupItem *> *backups = [NSMutableArray array];
    for (NSString *name in names) {
        if (![name hasPrefix:CSBackupPrefix(linkName)] || [name isEqualToString:linkName]) continue;
        NSString *candidate = [directory stringByAppendingPathComponent:name];
        struct stat candidateStat;
        if (!CSLstat(candidate, &candidateStat) || !S_ISLNK(candidateStat.st_mode)) continue;
        NSString *target = CSReadLink(candidate);
        if (!target.length) continue;
        CSBackupItem *item = [CSBackupItem new];
        item.name = name;
        item.target = target;
        item.automatic = CSIsAutomaticBackupName(name, linkName);
        item.savedAt = candidateStat.st_ctime;
        [backups addObject:item];
    }
    [backups sortUsingComparator:^NSComparisonResult(CSBackupItem *a, CSBackupItem *b) {
        // Names from a switch and from a restore don't sort by age together.
        if (a.savedAt != b.savedAt) return a.savedAt > b.savedAt ? NSOrderedAscending : NSOrderedDescending;
        return [b.name compare:a.name options:NSNumericSearch];
    }];
    status.backups = backups;
    status.hotdogStatus = wq_hotdog_status() ?: @"unknown";
    status.hotdogCarrierState = (NSInteger)wq_hotdog_carrier_state();
    return status;
}

static CSOperationResult *CSMakeResult(BOOL ok, NSString *message, CSWorkspaceStatus *status)
{
    CSOperationResult *result = [CSOperationResult new];
    result.ok = ok;
    result.message = message;
    result.status = status;
    result.warnings = @[];
    return result;
}

static BOOL CSSetDirectoryMode(NSString *directory, unsigned int mode, NSString **errorText)
{
    struct stat st;
    if (CSLstat(directory, &st) && (st.st_flags & UF_IMMUT) != 0) {
        wq_grant(directory);
        chflags(directory.fileSystemRepresentation, st.st_flags & ~UF_IMMUT);
    }
    NSDictionary<NSString *, NSNumber *> *identity = CSIdentity(directory);
    if (!identity) {
        if (errorText) *errorText = [NSString stringWithFormat:@"无法读取目录信息：%@", CSErrorText(errno)];
        return NO;
    }
    NSString *error = nil;
    BOOL ok = wq_chmod_expecting(directory, (mode_t)(mode & 0777), identity, &error);
    if (!ok && errorText) *errorText = error.length ? error : @"修改目录权限失败";
    return ok;
}

/// Keeps one automatic backup per slot. Call only after the new live link was
/// read back successfully and while the directory is still writable. A failure
/// leaves an extra backup behind, so it is a warning and not an error.
static void CSPruneAutomaticBackups(NSString *directory,
                                    NSString *linkName,
                                    NSString *keepName,
                                    NSMutableArray<NSString *> *warnings)
{
    struct stat keepStat;
    NSString *keepPath = [directory stringByAppendingPathComponent:keepName];
    NSArray<NSString *> *names = wq_list(directory, NULL);
    if (!names || !CSLstat(keepPath, &keepStat) || !S_ISLNK(keepStat.st_mode)) {
        [warnings addObject:@"无法确认最新备份，旧的自动备份未清理"];
        return;
    }
    for (NSString *name in names) {
        if ([name isEqualToString:keepName] || !CSIsAutomaticBackupName(name, linkName)) continue;
        NSString *path = [directory stringByAppendingPathComponent:name];
        struct stat st;
        if (!CSLstat(path, &st) || !S_ISLNK(st.st_mode)) continue;
        NSString *error = nil;
        if (!wq_delete_expecting(path, wq_identity_for_stat(&st), &error)) {
            [warnings addObject:[NSString stringWithFormat:@"旧的自动备份 %@ 未能清理：%@", name, error ?: @"unknown"]];
        }
    }
}

static NSString *CSUniqueReplacementName(NSString *directory, NSString *linkName)
{
    NSString *base = [NSString stringWithFormat:@"%@.carrierswitch.replaced-%lld",
                      linkName, (long long)time(NULL)];
    for (NSUInteger i = 1; i < 1000; i++) {
        NSString *name = i == 1 ? base : [base stringByAppendingFormat:@"-%lu", (unsigned long)i];
        struct stat st;
        if (!CSLstat([directory stringByAppendingPathComponent:name], &st)) {
            if (errno == ENOENT) return name;
        }
    }
    return [NSString stringWithFormat:@"%@.carrierswitch.replaced-%@", linkName, NSUUID.UUID.UUIDString];
}

static BOOL CSCreateSymlink(NSString *target, NSString *path)
{
    if (symlink(target.fileSystemRepresentation, path.fileSystemRepresentation) == 0) return YES;
    if (!CSIsDenied(errno)) return NO;
    // A sandbox extension for the directory normally covers its children.
    wq_grant(path.stringByDeletingLastPathComponent);
    int saved = errno;
    if (symlink(target.fileSystemRepresentation, path.fileSystemRepresentation) == 0) return YES;
    errno = saved;
    if (!CSIsDenied(errno)) return NO;
    wq_grant(path);
    return symlink(target.fileSystemRepresentation, path.fileSystemRepresentation) == 0;
}

static BOOL CSUnlinkIfPresent(NSString *path)
{
    if (unlink(path.fileSystemRepresentation) == 0) return YES;
    if (errno == ENOENT) return YES;
    if (CSIsDenied(errno)) {
        wq_grant(path.stringByDeletingLastPathComponent);
        if (unlink(path.fileSystemRepresentation) == 0) return YES;
        if (errno == ENOENT) return YES;
    }
    return NO;
}

/// Calls after the link was renamed away. It only removes the link it made
/// itself, and only when its identity still matches. The original symlink is
/// then renamed back. This is intentionally narrow: a failed rollback is
/// reported instead of guessing which file is safe to touch.
static BOOL CSRollbackSwitch(NSString *directory,
                             NSString *linkName,
                             NSString *backupName,
                             NSDictionary<NSString *, NSNumber *> *_Nullable madeIdentity,
                             BOOL directoryWasUnlocked,
                             unsigned int originalDirectoryMode,
                             NSMutableArray<NSString *> *warnings)
{
    NSString *linkPath = [directory stringByAppendingPathComponent:linkName];
    NSString *backupPath = [directory stringByAppendingPathComponent:backupName];
    NSString *error = nil;
    BOOL linkHandled = YES;

    struct stat linkStat;
    if (CSLstat(linkPath, &linkStat)) {
        NSDictionary<NSString *, NSNumber *> *currentIdentity = wq_identity_for_stat(&linkStat);
        BOOL isOurs = S_ISLNK(linkStat.st_mode) && madeIdentity &&
                      [currentIdentity isEqualToDictionary:madeIdentity];
        if (!isOurs) {
            linkHandled = NO;
            [warnings addObject:@"回滚时发现链接被其他操作改动，未覆盖它；请检查备份"];
        } else {
            NSString *tempName = [NSString stringWithFormat:@".%@.carrierswitch-rollback-%@", linkName,
                                  NSUUID.UUID.UUIDString];
            NSString *tempPath = [directory stringByAppendingPathComponent:tempName];
            if (wq_rename_expecting(linkPath, tempName, currentIdentity, &error)) {
                if (!CSUnlinkIfPresent(tempPath)) {
                    [warnings addObject:[NSString stringWithFormat:@"回滚时无法清理临时链接：%@", CSErrorText(errno)]];
                }
            } else {
                linkHandled = NO;
                [warnings addObject:[NSString stringWithFormat:@"回滚时可撤销新链接失败：%@", error ?: @"unknown"]];
            }
        }
    } else if (errno != ENOENT) {
        linkHandled = NO;
        [warnings addObject:[NSString stringWithFormat:@"回滚时无法检查新链接：%@", CSErrorText(errno)]];
    }

    BOOL restored = NO;
    struct stat backupStat;
    if (linkHandled && CSLstat(backupPath, &backupStat)) {
        NSDictionary<NSString *, NSNumber *> *identity = wq_identity_for_stat(&backupStat);
        restored = wq_rename_expecting(backupPath, linkName, identity, &error);
        if (!restored) {
            [warnings addObject:[NSString stringWithFormat:@"原备份回滚失败：%@", error ?: @"unknown"]];
        }
    } else if (linkHandled) {
        [warnings addObject:@"回滚时找不到原来的备份符号链接"];
    }

    if (directoryWasUnlocked) {
        NSString *permissionError = nil;
        if (!CSSetDirectoryMode(directory, originalDirectoryMode & 0777, &permissionError)) {
            [warnings addObject:[NSString stringWithFormat:@"回滚时恢复目录权限失败：%@", permissionError ?: @"unknown"]];
        }
    }
    return restored;
}

static CSOperationResult *CSSwitchLinkInternal(NSString *directoryPath,
                                               NSString *linkName,
                                               NSString *target,
                                               NSString *backupName,
                                               BOOL lockDirectory,
                                               BOOL allowUnverifiedTarget)
{
    NSString *directory = WQCanonicalVarPath(directoryPath ?: @"");
    NSMutableArray<NSString *> *warnings = [NSMutableArray array];
    if (!CSValidLinkName(linkName)) {
        return CSMakeResult(NO, @"不支持的卡槽链接名", CSInspectWorkspace(directory, CSCarrier1LinkName));
    }
    CSWorkspaceStatus *before = CSInspectWorkspace(directory, linkName);
    if (!before.accessReady) {
        CSOperationResult *result = CSMakeResult(NO, before.accessError ?: @"没有 BundleLinks 的访问权限", before);
        return result;
    }
    if (!CSValidPath(target)) {
        return CSMakeResult(NO, @"目标路径无效", before);
    }
    if (!CSValidBackupName(backupName)) {
        return CSMakeResult(NO, @"备份文件名无效", before);
    }
    if (![backupName hasPrefix:CSBackupPrefix(linkName)]) {
        return CSMakeResult(NO, [NSString stringWithFormat:@"备份文件名必须以 %@. 开头", linkName], before);
    }

    if (before.linkKind == CSLinkKindMissing) {
        return CSMakeResult(NO, [NSString stringWithFormat:@"找不到 %@，未做任何修改", linkName], before);
    }
    if (before.linkKind != CSLinkKindSymbolicLink || !before.linkTarget.length) {
        return CSMakeResult(NO, [NSString stringWithFormat:@"当前 %@ 不是符号链接；为保护现有数据，未做修改", linkName], before);
    }

    NSString *linkPath = [directory stringByAppendingPathComponent:linkName];
    NSString *backupPath = [directory stringByAppendingPathComponent:backupName];
    struct stat backupStat;
    if (CSLstat(backupPath, &backupStat)) {
        return CSMakeResult(NO, [NSString stringWithFormat:@"备份文件名已存在：%@", backupName], before);
    }

    struct stat targetStat;
    BOOL targetKnown = CSLstat(target, &targetStat);
    if (!targetKnown && errno == ENOENT && !allowUnverifiedTarget) {
        return CSMakeResult(NO, [NSString stringWithFormat:@"目标不存在：%@", target], before);
    } else if (!targetKnown) {
        [warnings addObject:[NSString stringWithFormat:@"无法预先确认目标是否存在（%@），将通过符号链接指向它",
                             CSErrorText(errno)]];
    }

    // A directory that was locked by step 10 would reject the rename. Open
    // owner-write temporarily; every failure path tries to put the old mode
    // back, and success either locks it again or restores the old mode.
    unsigned int originalMode = before.directoryMode;
    BOOL wasUnlocked = (originalMode & S_IWUSR) == 0;
    if (wasUnlocked) {
        NSString *permissionError = nil;
        if (!CSSetDirectoryMode(directory, (originalMode & 0777) | S_IWUSR, &permissionError)) {
            return CSMakeResult(NO, [NSString stringWithFormat:@"无法临时解锁目录：%@", permissionError ?: @"unknown"], before);
        }
    }

    NSString *oldTarget = before.linkTarget;
    NSDictionary<NSString *, NSNumber *> *oldIdentity = CSIdentity(linkPath);
    NSString *error = nil;
    if (!oldIdentity || !wq_rename_expecting(linkPath, backupName, oldIdentity, &error)) {
        if (wasUnlocked) CSSetDirectoryMode(directory, originalMode, NULL);
        return CSMakeResult(NO, [NSString stringWithFormat:@"无法备份原链接：%@", error ?: @"文件已变化"], CSInspectWorkspace(directory, linkName));
    }

    NSString *tempName = [NSString stringWithFormat:@".%@.carrierswitch-%@", linkName, NSUUID.UUID.UUIDString];
    NSString *tempPath = [directory stringByAppendingPathComponent:tempName];
    NSDictionary<NSString *, NSNumber *> *madeIdentity = nil;
    BOOL made = CSCreateSymlink(target, tempPath);
    if (made) {
        struct stat tempStat;
        if (CSLstat(tempPath, &tempStat)) madeIdentity = wq_identity_for_stat(&tempStat);
    }
    if (!made || !madeIdentity) {
        int createErr = errno;
        CSRollbackSwitch(directory, linkName, backupName, nil, wasUnlocked, originalMode, warnings);
        CSWorkspaceStatus *after = CSInspectWorkspace(directory, linkName);
        CSOperationResult *result = CSMakeResult(NO, [NSString stringWithFormat:@"无法创建新的符号链接：%@", CSErrorText(createErr)], after);
        result.backupName = backupName;
        result.previousTarget = oldTarget;
        result.rollbackAttempted = YES;
        result.rollbackSucceeded = (after.linkKind == CSLinkKindSymbolicLink && [after.linkTarget isEqualToString:oldTarget]);
        result.warnings = warnings.copy;
        result.directoryModeBefore = originalMode;
        result.directoryModeAfter = after.directoryMode;
        return result;
    }

    if (!wq_rename_expecting(tempPath, linkName, madeIdentity, &error)) {
        CSUnlinkIfPresent(tempPath);
        CSRollbackSwitch(directory, linkName, backupName, nil, wasUnlocked, originalMode, warnings);
        CSWorkspaceStatus *after = CSInspectWorkspace(directory, linkName);
        CSOperationResult *result = CSMakeResult(NO, [NSString stringWithFormat:@"无法启用新链接：%@", error ?: @"未知错误"], after);
        result.backupName = backupName;
        result.previousTarget = oldTarget;
        result.rollbackAttempted = YES;
        result.rollbackSucceeded = (after.linkKind == CSLinkKindSymbolicLink && [after.linkTarget isEqualToString:oldTarget]);
        result.warnings = warnings.copy;
        result.directoryModeBefore = originalMode;
        result.directoryModeAfter = after.directoryMode;
        return result;
    }

    NSString *readBack = CSReadLink(linkPath);
    if (![readBack isEqualToString:target]) {
        [warnings addObject:[NSString stringWithFormat:@"写入后指向不符：预期 %@，实际 %@", target, readBack ?: @"（空）"]];
        CSRollbackSwitch(directory, linkName, backupName, madeIdentity, wasUnlocked, originalMode, warnings);
        CSWorkspaceStatus *after = CSInspectWorkspace(directory, linkName);
        CSOperationResult *result = CSMakeResult(NO, @"无法验证新符号链接，已尝试回滚", after);
        result.backupName = backupName;
        result.previousTarget = oldTarget;
        result.rollbackAttempted = YES;
        result.rollbackSucceeded = (after.linkKind == CSLinkKindSymbolicLink && [after.linkTarget isEqualToString:oldTarget]);
        result.warnings = warnings.copy;
        result.directoryModeBefore = originalMode;
        result.directoryModeAfter = after.directoryMode;
        return result;
    }

    CSPruneAutomaticBackups(directory, linkName, backupName, warnings);

    BOOL locked = NO;
    if (lockDirectory) {
        NSString *permissionError = nil;
        // A successful chmod to 0555 is not proof that this access route can
        // chmod it back later. On hotd0g-only devices that 0555 would leave
        // the directory unusable. Probe the current mode first; if that is
        // refused, report success without locking.
        unsigned int currentMode = (wasUnlocked ? (originalMode & 0777) | S_IWUSR
                                                 : (originalMode & 0777));
        if (!CSSetDirectoryMode(directory, currentMode, &permissionError)) {
            [warnings addObject:[NSString stringWithFormat:@"切换成功，但未锁定 BundleLinks：当前访问通道无法验证之后能解锁（%@）", permissionError ?: @"unknown"]];
        } else if (CSSetDirectoryMode(directory, 0555, &permissionError)) {
            locked = YES;
        } else {
            [warnings addObject:[NSString stringWithFormat:@"切换成功，但锁定 BundleLinks 失败：%@", permissionError ?: @"unknown"]];
        }
    } else if (wasUnlocked) {
        NSString *permissionError = nil;
        if (!CSSetDirectoryMode(directory, originalMode & 0777, &permissionError)) {
            [warnings addObject:[NSString stringWithFormat:@"切换成功，但恢复目录权限失败：%@", permissionError ?: @"unknown"]];
        }
    }

    CSWorkspaceStatus *after = CSInspectWorkspace(directory, linkName);
    CSOperationResult *result = CSMakeResult(YES, [NSString stringWithFormat:@"已切换 %@ 的指向", linkName], after);
    result.backupName = backupName;
    result.previousTarget = oldTarget;
    result.resultingTarget = target;
    result.directoryModeBefore = originalMode;
    result.directoryModeAfter = after.directoryMode;
    result.lockedAfter = locked;
    result.warnings = warnings.copy;
    return result;
}

CSOperationResult *CSSwitchLink(NSString *directoryPath,
                                NSString *linkName,
                                NSString *target,
                                NSString *backupName,
                                BOOL lockDirectory)
{
    return CSSwitchLinkInternal(directoryPath, linkName, target, backupName, lockDirectory, NO);
}

static NSString *CSTargetPathResolution(NSArray<NSString *> *candidates, BOOL *outUnverified)
{
    if (outUnverified) *outUnverified = NO;
    NSMutableArray<NSString *> *valid = [NSMutableArray array];
    for (NSString *candidate in candidates) {
        if (![candidate isKindOfClass:NSString.class] || !CSValidPath(candidate)) continue;
        [valid addObject:candidate];
        struct stat candidateStat;
        if (CSLstat(candidate, &candidateStat)) return candidate;
    }
    if (!valid.count) return nil;

    // On a normal sandbox 15 (or a patched iOS 27.3+) hotd0g only grants
    // access under /var/mobile. The carrier bundle paths under /System may
    // return EACCES, or the sandbox may hide them. Listing the parent tells
    // us whether the absence is real; when it is not readable, preserve the
    // guide's candidate order and let the system resolve the symlink.
    NSString *parent = [valid[0] stringByDeletingLastPathComponent];
    NSString *listError = nil;
    NSArray<NSString *> *entries = wq_list(parent, &listError);
    if (entries) {
        for (NSString *candidate in valid) {
            if ([entries containsObject:candidate.lastPathComponent]) {
                if (outUnverified) *outUnverified = YES;
                return candidate;
            }
        }
        return nil;
    }
    struct stat parentStat;
    if (!CSLstat(parent, &parentStat) && errno == ENOENT) return nil;
    if (outUnverified) *outUnverified = YES;
    return valid[0];
}

NSString *CSTargetPathFromCandidates(NSArray<NSString *> *candidates)
{
    return CSTargetPathResolution(candidates, NULL);
}

CSOperationResult *CSSwitchLinkToCandidates(NSString *directoryPath,
                                            NSString *linkName,
                                            NSArray<NSString *> *targetCandidates,
                                            NSString *backupName,
                                            BOOL lockDirectory)
{
    NSString *directory = WQCanonicalVarPath(directoryPath ?: @"");
    if (!CSValidLinkName(linkName)) {
        return CSMakeResult(NO, @"不支持的卡槽链接名", CSInspectWorkspace(directory, CSCarrier1LinkName));
    }
    CSWorkspaceStatus *before = CSInspectWorkspace(directory, linkName);
    if (!before.accessReady) {
        return CSMakeResult(NO, before.accessError ?: @"没有 BundleLinks 的访问权限", before);
    }
    BOOL unverified = NO;
    NSString *resolved = CSTargetPathResolution(targetCandidates, &unverified);
    if (!resolved.length) {
        NSString *listed = targetCandidates.count ? [targetCandidates componentsJoinedByString:@"\n"] : @"（空）";
        return CSMakeResult(NO, [NSString stringWithFormat:@"找不到可用的目标 Carrier Bundle：\n%@", listed], before);
    }
    return CSSwitchLinkInternal(directory, linkName, resolved, backupName, lockDirectory, unverified);
}

CSOperationResult *CSSetBundleLinksLocked(NSString *directoryPath, BOOL locked, NSString *linkName)
{
    NSString *directory = WQCanonicalVarPath(directoryPath ?: @"");
    if (!CSValidLinkName(linkName)) linkName = CSCarrier1LinkName;
    CSWorkspaceStatus *before = CSInspectWorkspace(directory, linkName);
    if (!before.directoryExists) {
        return CSMakeResult(NO, @"找不到 BundleLinks 目录", before);
    }
    if (!before.accessReady) {
        return CSMakeResult(NO, before.accessError ?: @"没有 BundleLinks 的访问权限", before);
    }

    unsigned int currentMode = before.directoryMode & 0777;
    BOOL currentlyLocked = (currentMode & 0222) == 0;
    if (currentlyLocked == locked) {
        CSOperationResult *result = CSMakeResult(YES, locked ? @"BundleLinks 已经锁定" : @"BundleLinks 已经解锁", before);
        result.directoryModeBefore = currentMode;
        result.directoryModeAfter = currentMode;
        result.lockedAfter = locked;
        return result;
    }

    unsigned int targetMode = locked ? 0555 : (currentMode | S_IWUSR);
    NSString *error = nil;
    BOOL ok = CSSetDirectoryMode(directory, targetMode, &error);
    CSWorkspaceStatus *after = CSInspectWorkspace(directory, linkName);
    CSOperationResult *result = CSMakeResult(
        ok,
        ok ? (locked ? @"已锁定 BundleLinks（0555）" : @"已解锁 BundleLinks")
           : [NSString stringWithFormat:@"无法%@ BundleLinks：%@",
              locked ? @"锁定" : @"解锁", error ?: @"未知错误"],
        after);
    result.directoryModeBefore = currentMode;
    result.directoryModeAfter = after.directoryMode;
    result.lockedAfter = locked;
    return result;
}

CSOperationResult *CSRestoreBackup(NSString *directoryPath,
                                   NSString *linkName,
                                   NSString *backupName,
                                   unsigned int restoreDirectoryMode)
{
    NSString *directory = WQCanonicalVarPath(directoryPath ?: @"");
    NSMutableArray<NSString *> *warnings = [NSMutableArray array];
    if (!CSValidLinkName(linkName)) {
        return CSMakeResult(NO, @"不支持的卡槽链接名", CSInspectWorkspace(directory, CSCarrier1LinkName));
    }
    CSWorkspaceStatus *before = CSInspectWorkspace(directory, linkName);
    if (!before.accessReady) {
        return CSMakeResult(NO, before.accessError ?: @"没有 BundleLinks 的访问权限", before);
    }
    if (!CSValidBackupName(backupName)) {
        return CSMakeResult(NO, @"备份文件名无效", before);
    }

    NSString *backupPath = [directory stringByAppendingPathComponent:backupName];
    NSString *linkPath = [directory stringByAppendingPathComponent:linkName];
    NSString *originalBackupTarget = nil;
    for (CSBackupItem *item in before.backups) {
        if ([item.name isEqualToString:backupName]) {
            originalBackupTarget = item.target;
            break;
        }
    }
    if (!originalBackupTarget.length) {
        return CSMakeResult(NO, @"找不到这个备份，或它已经不是有效的符号链接", before);
    }

    struct stat backupStat;
    if (!CSLstat(backupPath, &backupStat) || !S_ISLNK(backupStat.st_mode)) {
        return CSMakeResult(NO, @"备份已不存在或不是符号链接", before);
    }
    NSDictionary<NSString *, NSNumber *> *backupIdentity = wq_identity_for_stat(&backupStat);

    unsigned int originalMode = before.directoryMode;
    unsigned int requestedMode = (restoreDirectoryMode & 0777) ?: 0755;
    BOOL wasUnlocked = (originalMode & S_IWUSR) == 0;
    if (wasUnlocked) {
        NSString *permissionError = nil;
        if (!CSSetDirectoryMode(directory, (originalMode & 0777) | S_IWUSR, &permissionError)) {
            return CSMakeResult(NO, [NSString stringWithFormat:@"无法临时解锁目录：%@", permissionError ?: @"unknown"], before);
        }
    }

    // If the live link already points at this backup, there's nothing to
    // swap. Still let the caller apply the requested final directory mode.
    if (before.linkKind == CSLinkKindSymbolicLink && [before.linkTarget isEqualToString:originalBackupTarget]) {
        NSString *permissionError = nil;
        if (!CSSetDirectoryMode(directory, requestedMode, &permissionError)) {
            [warnings addObject:[NSString stringWithFormat:@"当前已指向该配置，但恢复目录权限失败：%@", permissionError ?: @"unknown"]];
        }
        CSWorkspaceStatus *after = CSInspectWorkspace(directory, linkName);
        CSOperationResult *result = CSMakeResult(YES, @"当前已经指向这个备份的配置", after);
        result.backupName = backupName;
        result.previousTarget = before.linkTarget;
        result.resultingTarget = before.linkTarget;
        result.directoryModeBefore = originalMode;
        result.directoryModeAfter = after.directoryMode;
        result.lockedAfter = after.directoryMode == 0555;
        result.warnings = warnings.copy;
        return result;
    }

    if (before.linkKind != CSLinkKindSymbolicLink && before.linkKind != CSLinkKindMissing) {
        if (wasUnlocked) CSSetDirectoryMode(directory, originalMode, NULL);
        return CSMakeResult(NO, [NSString stringWithFormat:@"当前 %@ 不是符号链接；为保护现有数据，未做修改", linkName], before);
    }

    NSString *savedName = nil;
    NSDictionary<NSString *, NSNumber *> *currentIdentity = nil;
    if (before.linkKind == CSLinkKindSymbolicLink) {
        struct stat currentStat;
        if (!CSLstat(linkPath, &currentStat)) {
            if (wasUnlocked) CSSetDirectoryMode(directory, originalMode, NULL);
            return CSMakeResult(NO, [NSString stringWithFormat:@"无法检查当前链接：%@", CSErrorText(errno)], before);
        }
        currentIdentity = wq_identity_for_stat(&currentStat);
        savedName = CSUniqueReplacementName(directory, linkName);
        NSString *error = nil;
        if (!wq_rename_expecting(linkPath, savedName, currentIdentity, &error)) {
            if (wasUnlocked) CSSetDirectoryMode(directory, originalMode, NULL);
            return CSMakeResult(NO, [NSString stringWithFormat:@"无法保存当前链接：%@", error ?: @"未知错误"], before);
        }
    }

    NSString *error = nil;
    if (!wq_rename_expecting(backupPath, linkName, backupIdentity, &error)) {
        if (savedName) {
            BOOL putBack = wq_rename_expecting([directory stringByAppendingPathComponent:savedName],
                                                linkName, currentIdentity, NULL);
            if (!putBack) [warnings addObject:@"恢复失败，且未能把当前链接放回原位"];
        }
        if (wasUnlocked) CSSetDirectoryMode(directory, originalMode, NULL);
        CSWorkspaceStatus *after = CSInspectWorkspace(directory, linkName);
        CSOperationResult *result = CSMakeResult(NO, [NSString stringWithFormat:@"无法恢复备份：%@", error ?: @"未知错误"], after);
        result.rollbackAttempted = YES;
        result.rollbackSucceeded = (after.linkKind == CSLinkKindSymbolicLink && [after.linkTarget isEqualToString:before.linkTarget]);
        result.warnings = warnings.copy;
        return result;
    }

    NSString *readBack = CSReadLink(linkPath);
    if (![readBack isEqualToString:originalBackupTarget]) {
        [warnings addObject:@"恢复后指向不符，正在尝试撤销"];
        // The backup was renamed to the live name. Put it back and restore
        // the saved current link if possible.
        BOOL backupBack = wq_rename_expecting(linkPath, backupName, nil, NULL);
        if (savedName) {
            BOOL currentBack = wq_rename_expecting([directory stringByAppendingPathComponent:savedName],
                                                    linkName, currentIdentity, NULL);
            if (!currentBack) [warnings addObject:@"恢复失败后未能放回原链接"];
        }
        if (!backupBack) [warnings addObject:@"恢复失败后未能放回备份"];
        if (wasUnlocked) CSSetDirectoryMode(directory, originalMode, NULL);
        CSWorkspaceStatus *after = CSInspectWorkspace(directory, linkName);
        CSOperationResult *result = CSMakeResult(NO, @"无法验证恢复后的符号链接", after);
        result.rollbackAttempted = YES;
        result.rollbackSucceeded = (after.linkKind == CSLinkKindSymbolicLink && [after.linkTarget isEqualToString:before.linkTarget]);
        result.warnings = warnings.copy;
        return result;
    }

    // savedName is nil when there was no live link to set aside. No newer
    // backup exists then, so the remaining ones stay.
    if (savedName) CSPruneAutomaticBackups(directory, linkName, savedName, warnings);

    NSString *permissionError = nil;
    if (!CSSetDirectoryMode(directory, requestedMode, &permissionError)) {
        [warnings addObject:[NSString stringWithFormat:@"恢复成功，但设置目录权限失败：%@", permissionError ?: @"unknown"]];
    }
    CSWorkspaceStatus *after = CSInspectWorkspace(directory, linkName);
    CSOperationResult *result = CSMakeResult(YES, @"已恢复备份的符号链接", after);
    result.backupName = backupName;
    result.previousTarget = before.linkTarget;
    result.resultingTarget = originalBackupTarget;
    result.savedCurrentAs = savedName;
    result.directoryModeBefore = originalMode;
    result.directoryModeAfter = after.directoryMode;
    result.lockedAfter = after.directoryMode == 0555;
    result.warnings = warnings.copy;
    return result;
}

CSOperationResult *CSDeleteBackups(NSString *directoryPath,
                                   NSString *linkName,
                                   NSArray<NSString *> *backupNames)
{
    NSString *directory = WQCanonicalVarPath(directoryPath ?: @"");
    if (!CSValidLinkName(linkName)) {
        return CSMakeResult(NO, @"不支持的卡槽链接名", CSInspectWorkspace(directory, CSCarrier1LinkName));
    }
    CSWorkspaceStatus *before = CSInspectWorkspace(directory, linkName);
    if (!before.accessReady) {
        return CSMakeResult(NO, before.accessError ?: @"没有 BundleLinks 的访问权限", before);
    }
    if (before.linkKind != CSLinkKindSymbolicLink) {
        return CSMakeResult(NO, [NSString stringWithFormat:@"当前 %@ 缺失或不是符号链接，请先恢复配置，再删除备份", linkName], before);
    }

    NSOrderedSet<NSString *> *names = [NSOrderedSet orderedSetWithArray:backupNames ?: @[]];
    if (!names.count) return CSMakeResult(NO, @"没有选择要删除的备份", before);
    NSSet<NSString *> *listed = [NSSet setWithArray:[before.backups valueForKey:@"name"]];
    for (NSString *name in names) {
        if (![listed containsObject:name]) {
            return CSMakeResult(NO, @"找不到这个备份，或它已经不是有效的符号链接；未删除任何备份", before);
        }
    }

    unsigned int originalMode = before.directoryMode;
    BOOL wasLocked = (originalMode & S_IWUSR) == 0;
    if (wasLocked) {
        NSString *permissionError = nil;
        if (!CSSetDirectoryMode(directory, (originalMode & 0777) | S_IWUSR, &permissionError)) {
            return CSMakeResult(NO, [NSString stringWithFormat:@"无法临时解锁目录：%@", permissionError ?: @"unknown"], before);
        }
    }

    NSUInteger deleted = 0;
    NSMutableArray<NSString *> *warnings = [NSMutableArray array];
    for (NSString *name in names) {
        NSString *path = [directory stringByAppendingPathComponent:name];
        NSString *error = nil;
        struct stat st;
        if (!CSLstat(path, &st)) {
            error = CSErrorText(errno);
        } else if (!S_ISLNK(st.st_mode)) {
            error = @"已经不是符号链接";
        } else if (wq_delete_expecting(path, wq_identity_for_stat(&st), &error)) {
            deleted++;
            continue;
        }
        [warnings addObject:[NSString stringWithFormat:@"%@ 未能删除：%@", name, error ?: @"unknown"]];
    }
    BOOL ok = deleted == names.count;

    if (wasLocked) {
        NSString *permissionError = nil;
        if (!CSSetDirectoryMode(directory, originalMode & 0777, &permissionError)) {
            [warnings addObject:[NSString stringWithFormat:@"恢复目录权限失败，BundleLinks 目前没有锁定：%@", permissionError ?: @"unknown"]];
        }
    }

    CSWorkspaceStatus *after = CSInspectWorkspace(directory, linkName);
    NSString *message = ok ? [NSString stringWithFormat:@"已删除 %lu 份备份", (unsigned long)deleted]
                           : [NSString stringWithFormat:@"已删除 %lu 份备份，%lu 份未能删除",
                              (unsigned long)deleted, (unsigned long)(names.count - deleted)];
    CSOperationResult *result = CSMakeResult(ok, message, after);
    result.directoryModeBefore = originalMode;
    result.directoryModeAfter = after.directoryMode;
    result.lockedAfter = (after.directoryMode & 0222) == 0;
    result.warnings = warnings.copy;
    return result;
}

NSString *CSDisplayNameForTarget(NSString *target)
{
    if (!target.length) return @"未知配置";
    NSString *trimmed = [target hasSuffix:@"/"] ? [target substringToIndex:target.length - 1] : target;
    NSString *name = trimmed.lastPathComponent;
    if ([name isEqualToString:@"46002"] || [name isEqualToString:@"CMCC_cn.bundle"]) return @"CMCC";
    if ([name isEqualToString:@"45412"] || [name isEqualToString:@"CMCC_hk.bundle"]) return @"CMHK";
    if ([name isEqualToString:@"NonPublicNetwork.bundle"]) return @"NonPublicNetwork";
    return name.length ? name : trimmed;
}

#pragma mark - Overlay 5G SA Roaming Patch

@implementation CSOverlayStatus
@end

@implementation CSOverlayOperationResult
@end

static NSString *CSExtractHardwareTokenFromOverlayPath(NSString *_Nullable overlayPath)
{
    NSString *name = overlayPath.lastPathComponent;
    if (!name.length) return nil;
    // Pattern: device+carrier+<PLMN>+<HW>+<ver>.plist -> e.g. V53, V50, D83
    NSArray<NSString *> *parts = [name componentsSeparatedByString:@"+"];
    if (parts.count >= 4) {
        NSString *hw = parts[3];
        if (hw.length >= 2 && hw.length <= 12 && ![hw containsString:@"."]) {
            return hw;
        }
    }
    return nil;
}

BOOL CSIsNonPublicDerPriPath(NSString *_Nullable derPriFileName)
{
    if (!derPriFileName.length) return NO;
    return [derPriFileName containsString:@"NonPublicNetwork.bundle/"] && [derPriFileName hasSuffix:@".der.pri"];
}

BOOL CSIsCMCCDerPriPath(NSString *_Nullable derPriFileName)
{
    if (!derPriFileName.length) return NO;
    return [derPriFileName containsString:@"CMCC_cn.bundle/"] && [derPriFileName hasSuffix:@".der.pri"];
}

static BOOL CSFileNameMatchesExactHardwareToken(NSString *fileName, NSString *_Nullable hwToken)
{
    if (!fileName.length || !hwToken.length) return NO;
    NSString *stem = fileName.lastPathComponent;
    if ([stem hasSuffix:@".der.pri"]) {
        stem = [stem substringToIndex:stem.length - 8];
    } else if ([stem hasSuffix:@".plist"]) {
        stem = [stem substringToIndex:stem.length - 6];
    }
    if ([stem hasPrefix:@"overrides_"]) {
        stem = [stem substringFromIndex:10];
    }
    for (NSString *tok in [stem componentsSeparatedByString:@"_"]) {
        if ([tok caseInsensitiveCompare:hwToken] == NSOrderedSame) {
            return YES;
        }
    }
    return NO;
}

/// Firmware-verified hardware-token fallback for sandboxed iOS builds where
/// /System/Library/Carrier Bundles/iPhone/* cannot be enumerated via NSFileManager.
static BOOL CSResolveKnownHardwareTokenPri(NSString *bundleName,
                                           NSString *_Nullable overlayPath,
                                           NSString *_Nullable *_Nullable relPathOut,
                                           NSString *_Nullable *_Nullable versionOut)
{
    NSString *hwToken = CSExtractHardwareTokenFromOverlayPath(overlayPath);
    BOOL isCMCC = [bundleName isEqualToString:@"CMCC_cn.bundle"];
    NSString *priName = nil;
    NSString *priVer = nil;

    if (hwToken.length > 0) {
        if ([hwToken caseInsensitiveCompare:@"V63"] == NSOrderedSame ||
            [hwToken caseInsensitiveCompare:@"V64s"] == NSOrderedSame ||
            [hwToken caseInsensitiveCompare:@"V68"] == NSOrderedSame) {
            // iPhone 18 Pro / 18 Pro Max (Apple C2)
            priName = @"overrides_V63_V64s_V68.der.pri";
            priVer = isCMCC ? @"0.2.1" : @"0.0.1";
        } else if ([hwToken caseInsensitiveCompare:@"D23"] == NSOrderedSame) {
            // iPhone 17 Air (Apple C1X)
            priName = @"overrides_D23.der.pri";
            priVer = isCMCC ? @"0.2.1" : @"0.0.2";
        } else if ([hwToken caseInsensitiveCompare:@"V59"] == NSOrderedSame) {
            // iPhone 16e (Apple C1)
            priName = @"overrides_V59.der.pri";
            priVer = isCMCC ? @"2.2.1" : @"0.2.1";
        } else if (!isCMCC && [hwToken caseInsensitiveCompare:@"V64"] == NSOrderedSame) {
            // iPhone 18 Pro US (Qualcomm X80)
            priName = @"overrides_V64.der.pri";
            priVer = @"6.0.161";
        } else if (!isCMCC &&
                   ([hwToken caseInsensitiveCompare:@"V53"] == NSOrderedSame ||
                    [hwToken caseInsensitiveCompare:@"V54"] == NSOrderedSame ||
                    [hwToken caseInsensitiveCompare:@"V57"] == NSOrderedSame)) {
            // iPhone 17 / 17 Pro / 17 Pro Max (Qualcomm X80)
            priName = @"overrides_V53_V54_V57.der.pri";
            priVer = @"0.1.161";
        } else if (!isCMCC &&
                   ([hwToken caseInsensitiveCompare:@"D93"] == NSOrderedSame ||
                    [hwToken caseInsensitiveCompare:@"D94"] == NSOrderedSame ||
                    [hwToken caseInsensitiveCompare:@"D47"] == NSOrderedSame ||
                    [hwToken caseInsensitiveCompare:@"D48"] == NSOrderedSame)) {
            // iPhone 16 / 16 Plus / 16 Pro / 16 Pro Max (Qualcomm X71)
            priName = @"overrides_D93_D94_D47_D48.der.pri";
            priVer = @"0.1.163";
        } else if (!isCMCC &&
                   ([hwToken caseInsensitiveCompare:@"D83"] == NSOrderedSame ||
                    [hwToken caseInsensitiveCompare:@"D84"] == NSOrderedSame ||
                    [hwToken caseInsensitiveCompare:@"D37"] == NSOrderedSame ||
                    [hwToken caseInsensitiveCompare:@"D38"] == NSOrderedSame)) {
            // iPhone 15 / 15 Plus / 15 Pro / 15 Pro Max (Qualcomm X70)
            priName = @"overrides_D83_D84_D37_D38.der.pri";
            priVer = @"0.1.166";
        } else if (!isCMCC &&
                   ([hwToken caseInsensitiveCompare:@"D73"] == NSOrderedSame ||
                    [hwToken caseInsensitiveCompare:@"D74"] == NSOrderedSame ||
                    [hwToken caseInsensitiveCompare:@"D27"] == NSOrderedSame ||
                    [hwToken caseInsensitiveCompare:@"D28"] == NSOrderedSame)) {
            // iPhone 14 / 14 Plus / 14 Pro / 14 Pro Max (Qualcomm X65)
            priName = @"overrides_D73_D74_D27_D28.der.pri";
            priVer = @"0.1.165";
        }
    }

    // Secondary sandbox fallback: derive the exact .der.pri basename from the device's own
    // original Overlay plist (or its .carrierswitch-orig.bak) when it matches hwToken.
    if (!priName.length && overlayPath.length > 0 && [overlayPath isAbsolutePath]) {
        NSArray<NSString *> *plistCandidates = @[
            [overlayPath stringByAppendingString:@".carrierswitch-orig.bak"],
            overlayPath,
        ];
        for (NSString *candPath in plistCandidates) {
            NSString *parent = candPath.stringByDeletingLastPathComponent;
            if (parent.length > 0) wq_grant(parent);
            wq_grant(candPath);
            NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:candPath];
            if (![d isKindOfClass:NSDictionary.class]) continue;
            NSString *origPri = [d[@"DerPriFileName"] isKindOfClass:NSString.class] ? d[@"DerPriFileName"] : nil;
            NSString *base = origPri.lastPathComponent;
            if (!base.length || ![base hasSuffix:@".der.pri"]) continue;
            if (hwToken.length > 0 && !CSFileNameMatchesExactHardwareToken(base, hwToken)) continue;
            priName = base;
            NSString *origVer = [d[@"DerPriFileVersion"] isKindOfClass:NSString.class] ? d[@"DerPriFileVersion"] : nil;
            priVer = isCMCC ? (origVer.length ? origVer : @"0.2.1") : CSNonPublicDerPriVersion;
            break;
        }
    }

    if (!priName.length) {
        return NO;
    }

    NSString *prefix = [@"../../../../../../System/Library/Carrier Bundles/iPhone"
                        stringByAppendingPathComponent:bundleName];
    if (relPathOut) *relPathOut = [prefix stringByAppendingPathComponent:priName];
    if (versionOut) *versionOut = priVer ?: CSNonPublicDerPriVersion;
    return YES;
}

static BOOL CSResolvePriForBundleInternal(NSString *bundleDir,
                                          NSString *bundleName,
                                          NSString *_Nullable overlayPath,
                                          NSString *_Nullable *_Nullable relPathOut,
                                          NSString *_Nullable *_Nullable versionOut,
                                          NSString *_Nullable *_Nullable absPriPathOut)
{
    BOOL isDir = NO;
    if (![NSFileManager.defaultManager fileExistsAtPath:bundleDir isDirectory:&isDir] || !isDir) {
        // Inside the iOS app sandbox (hotd0g / worse_query), /System/Library/Carrier Bundles/iPhone/*
        // cannot be listed directly. Resolve via firmware-verified hardware-token mapping or the
        // device's own original Overlay DerPriFileName; never guess a wrong model's PRI.
        if (CSResolveKnownHardwareTokenPri(bundleName, overlayPath, relPathOut, versionOut)) {
            if (absPriPathOut) *absPriPathOut = nil;
            return YES;
        }
        return NO;
    }

    NSArray<NSString *> *entries = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:bundleDir error:nil]
                                    sortedArrayUsingSelector:@selector(compare:)];
    NSString *hwToken = CSExtractHardwareTokenFromOverlayPath(overlayPath);

    // Collect candidates from overrides_*.plist first (preserving DerPriFileVersion).
    NSMutableArray<NSDictionary<NSString *, NSString *> *> *candidates = [NSMutableArray array];
    NSMutableSet<NSString *> *seenPriNames = [NSMutableSet set];

    for (NSString *entry in entries) {
        if (![entry hasPrefix:@"overrides_"] || ![entry hasSuffix:@".plist"]) continue;
        NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:[bundleDir stringByAppendingPathComponent:entry]];
        if (![d isKindOfClass:NSDictionary.class]) continue;
        NSString *priName = [d[@"DerPriFileName"] isKindOfClass:NSString.class] ? d[@"DerPriFileName"] : nil;
        if (!priName.length || ![priName hasSuffix:@".der.pri"]) continue;
        if (![NSFileManager.defaultManager fileExistsAtPath:[bundleDir stringByAppendingPathComponent:priName]]) continue;
        NSString *ver = [d[@"DerPriFileVersion"] isKindOfClass:NSString.class] ? d[@"DerPriFileVersion"] : nil;

        [candidates addObject:@{
            @"entry": entry,
            @"pri": priName,
            @"ver": ver.length ? ver : CSNonPublicDerPriVersion,
        }];
        [seenPriNames addObject:priName];
    }

    // 2. Fallback: include any standalone *.der.pri not referenced by an overrides_*.plist.
    for (NSString *entry in entries) {
        if (![entry hasSuffix:@".der.pri"]) continue;
        if ([seenPriNames containsObject:entry]) continue;
        [candidates addObject:@{
            @"entry": entry,
            @"pri": entry,
            @"ver": CSNonPublicDerPriVersion,
        }];
        [seenPriNames addObject:entry];
    }

    if (!candidates.count) {
        return NO;
    }

    NSDictionary<NSString *, NSString *> *chosen = nil;
    if (hwToken.length > 0) {
        for (NSDictionary<NSString *, NSString *> *cand in candidates) {
            if (CSFileNameMatchesExactHardwareToken(cand[@"entry"], hwToken) ||
                CSFileNameMatchesExactHardwareToken(cand[@"pri"], hwToken)) {
                chosen = cand;
                break;
            }
        }
    }

    // Only fall back to the sole PRI when unambiguous (single distinct .der.pri in bundle).
    // When multiple basebands coexist (e.g. V64 Qualcomm + V64s Apple C2), never guess the wrong one.
    if (!chosen) {
        if (seenPriNames.count == 1) {
            chosen = candidates.firstObject;
        } else {
            return NO;
        }
    }

    NSString *prefix = [@"../../../../../../System/Library/Carrier Bundles/iPhone"
                        stringByAppendingPathComponent:bundleName];
    NSString *rel = [prefix stringByAppendingPathComponent:chosen[@"pri"]];
    if (relPathOut) *relPathOut = rel;
    if (versionOut) *versionOut = chosen[@"ver"] ?: CSNonPublicDerPriVersion;
    if (absPriPathOut) *absPriPathOut = [bundleDir stringByAppendingPathComponent:chosen[@"pri"]];
    return YES;
}

BOOL CSResolveNonPublicPriForBundle(NSString *nonPublicBundleDir,
                                    NSString *_Nullable overlayPath,
                                    NSString *_Nullable *_Nullable relPathOut,
                                    NSString *_Nullable *_Nullable versionOut)
{
    NSString *dir = nonPublicBundleDir.length ? nonPublicBundleDir : CSNonPublicBundlePath;
    return CSResolvePriForBundleInternal(dir, @"NonPublicNetwork.bundle", overlayPath, relPathOut, versionOut, NULL);
}

BOOL CSResolveCMCCPriForBundle(NSString *cmccBundleDir,
                               NSString *_Nullable overlayPath,
                               NSString *_Nullable *_Nullable relPathOut,
                               NSString *_Nullable *_Nullable versionOut)
{
    NSString *dir = cmccBundleDir.length ? cmccBundleDir : CSCMCCNamedBundlePath;
    return CSResolvePriForBundleInternal(dir, @"CMCC_cn.bundle", overlayPath, relPathOut, versionOut, NULL);
}

BOOL CSIsAppleInHouseBasebandForBundle(NSString *nonPublicBundleDir,
                                       NSString *_Nullable overlayPath)
{
    NSString *hwToken = CSExtractHardwareTokenFromOverlayPath(overlayPath);
    if (hwToken.length > 0) {
        // Known Apple in-house baseband hardware tokens:
        // C1 (iPhone 16e: V59), C1X (iPhone 17 Air: D23), C2 (iPhone 18 Pro/Pro Max non-US: V63, V64s, V68).
        static NSArray<NSString *> *knownAppleTokens;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            knownAppleTokens = @[@"V59", @"D23", @"V63", @"V64s", @"V68"];
        });
        for (NSString *tok in knownAppleTokens) {
            if ([hwToken caseInsensitiveCompare:tok] == NSOrderedSame) {
                return YES;
            }
        }
    }

    // Dynamic fallback: inspect the resolved NonPublicNetwork .der.pri for Apple's dyn_cps. schema.
    NSString *dir = nonPublicBundleDir.length ? nonPublicBundleDir : CSNonPublicBundlePath;
    NSString *absPriPath = nil;
    if (CSResolvePriForBundleInternal(dir, @"NonPublicNetwork.bundle", overlayPath, NULL, NULL, &absPriPath) &&
        absPriPath.length > 0) {
        NSData *data = [NSData dataWithContentsOfFile:absPriPath];
        if (data.length > 0) {
            NSData *marker = [@"dyn_cps." dataUsingEncoding:NSASCIIStringEncoding];
            if ([data rangeOfData:marker options:0 range:NSMakeRange(0, data.length)].location != NSNotFound) {
                return YES;
            }
        }
    }
    return NO;
}

static BOOL CSIsMainlandChinaOverlayPath(NSString *_Nullable overlayPath)
{
    NSString *name = overlayPath.lastPathComponent;
    if (!name.length) return NO;
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"(?:^|[+_\\-])460[0-9]{2}(?:$|[+_\\-.])"
                                                                        options:0
                                                                          error:nil];
    return [re firstMatchInString:name options:0 range:NSMakeRange(0, name.length)] != nil;
}

static NSString *CSOverlayBackupPathForFile(NSString *overlayPath)
{
    return [overlayPath stringByAppendingString:@".carrierswitch-orig.bak"];
}

static NSArray<NSString *> *CSOverlayLockDirectories(NSString *root)
{
    return @[
        [root stringByAppendingPathComponent:@"BundleLinks"],
        [root stringByAppendingPathComponent:@"Library"],
        [root stringByAppendingPathComponent:@"Library/Preferences"],
        [root stringByAppendingPathComponent:@"Overlay"],
    ];
}

static NSString *_Nullable CSResolveActiveOverlayPath(NSString *carrierBundlesRoot, NSInteger slot, NSString **errorOut)
{
    if (slot != 1 && slot != 2) {
        if (errorOut) *errorOut = @"不支持的卡槽编号";
        return nil;
    }
    NSString *root = WQCanonicalVarPath(carrierBundlesRoot ?: @"");
    NSString *prefsDir = [root stringByAppendingPathComponent:@"Library/Preferences"];
    wq_grant(root);
    wq_grant([root stringByAppendingPathComponent:@"Library"]);
    wq_grant(prefsDir);

    NSArray<NSString *> *linkNames = @[
        [NSString stringWithFormat:@"com.apple.carrier_%ld.plist", (long)slot],
        [NSString stringWithFormat:@"com.apple.operator_%ld.plist", (long)slot],
    ];
    for (NSString *linkName in linkNames) {
        NSString *linkPath = [prefsDir stringByAppendingPathComponent:linkName];
        struct stat st;
        if (!CSLstat(linkPath, &st)) continue;
        if (S_ISLNK(st.st_mode)) {
            NSString *rawTarget = CSReadLink(linkPath);
            if (!rawTarget.length) continue;
            NSString *resolved = [rawTarget isAbsolutePath]
                ? rawTarget
                : [[prefsDir stringByAppendingPathComponent:rawTarget] stringByStandardizingPath];
            return WQCanonicalVarPath(resolved);
        }
        if (S_ISREG(st.st_mode)) {
            return WQCanonicalVarPath(linkPath);
        }
    }
    if (errorOut) *errorOut = [NSString stringWithFormat:@"未找到卡%ld的 Overlay 指向（com.apple.carrier_%ld.plist）", (long)slot, (long)slot];
    return nil;
}

static NSDictionary *_Nullable CSReadPlistDict(NSString *path)
{
    wq_grant(path.stringByDeletingLastPathComponent);
    wq_grant(path);
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) return nil;
    id obj = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:nil];
    return [obj isKindOfClass:NSDictionary.class] ? (NSDictionary *)obj : nil;
}

static BOOL CSWriteFileAtomicallyOrInPlace(NSString *path, NSData *data, NSString **errorOut)
{
    NSString *parent = path.stringByDeletingLastPathComponent;
    wq_grant(parent);
    wq_grant(path);
    const char *cpath = path.fileSystemRepresentation;

    struct stat st;
    if (CSLstat(path, &st)) {
        if ((st.st_flags & UF_IMMUT) != 0) {
            chflags(cpath, st.st_flags & ~UF_IMMUT);
        }
        if (S_ISREG(st.st_mode) && (st.st_mode & S_IWUSR) == 0) {
            chmod(cpath, 0644);
        }
    }

    int fd = open(cpath, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0644);
    if (fd < 0 && CSIsDenied(errno)) {
        wq_grant(parent);
        wq_grant(path);
        fd = open(cpath, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0644);
    }
    if (fd >= 0) {
        BOOL ok = (ftruncate(fd, 0) == 0 && lseek(fd, 0, SEEK_SET) == 0);
        const uint8_t *bytes = (const uint8_t *)data.bytes;
        NSUInteger total = data.length, off = 0;
        while (ok && off < total) {
            ssize_t w = write(fd, bytes + off, total - off);
            if (w < 0) {
                if (errno == EINTR) continue;
                ok = NO;
                break;
            }
            off += (NSUInteger)w;
        }
        int savedErr = errno;
        if (ok) fsync(fd);
        close(fd);
        if (ok) {
            chmod(cpath, 0644);
            NSData *readBack = [NSData dataWithContentsOfFile:path];
            if ([readBack isEqualToData:data]) return YES;
            if (errorOut) *errorOut = @"写后读回内容不一致";
            return NO;
        }
        if (!CSIsDenied(savedErr)) {
            if (errorOut) *errorOut = [NSString stringWithFormat:@"写入失败：%@", CSErrorText(savedErr)];
            return NO;
        }
    } else if (!CSIsDenied(errno)) {
        if (errorOut) *errorOut = [NSString stringWithFormat:@"打开文件失败：%@", CSErrorText(errno)];
        return NO;
    }

    // Fallback: write temp file in same directory + atomic rename (handles root-owned 0644 files).
    NSString *tempName = [NSString stringWithFormat:@".%@.carrierswitch-%@", path.lastPathComponent, NSUUID.UUID.UUIDString];
    NSString *tempPath = [parent stringByAppendingPathComponent:tempName];
    if (![data writeToFile:tempPath options:0 error:nil]) {
        if (errorOut) *errorOut = [NSString stringWithFormat:@"写入临时文件失败：%@", CSErrorText(errno)];
        return NO;
    }
    chmod(tempPath.fileSystemRepresentation, 0644);
    if (rename(tempPath.fileSystemRepresentation, cpath) != 0) {
        int err = errno;
        CSUnlinkIfPresent(tempPath);
        if (errorOut) *errorOut = [NSString stringWithFormat:@"替换文件失败：%@", CSErrorText(err)];
        return NO;
    }
    NSData *readBack = [NSData dataWithContentsOfFile:path];
    if (![readBack isEqualToData:data]) {
        if (errorOut) *errorOut = @"替换后读回校验失败";
        return NO;
    }
    return YES;
}

static void CSUnlockOverlayDirs(NSString *root, NSMutableArray<NSString *> *warnings)
{
    for (NSString *dir in CSOverlayLockDirectories(root)) {
        struct stat st;
        if (!CSLstat(dir, &st) || !S_ISDIR(st.st_mode)) continue;
        wq_grant(dir);
        if ((st.st_flags & UF_IMMUT) != 0) {
            chflags(dir.fileSystemRepresentation, st.st_flags & ~UF_IMMUT);
        }
        if ((st.st_mode & S_IWUSR) == 0) {
            NSString *err = nil;
            if (!CSSetDirectoryMode(dir, (st.st_mode & 0777) | S_IWUSR, &err) && warnings) {
                [warnings addObject:[NSString stringWithFormat:@"解锁 %@ 失败：%@", dir.lastPathComponent, err ?: @"unknown"]];
            }
        }
    }
}

static void CSLockOverlayDirs(NSString *root, NSMutableArray<NSString *> *warnings)
{
    for (NSString *dir in CSOverlayLockDirectories(root)) {
        struct stat st;
        if (!CSLstat(dir, &st) || !S_ISDIR(st.st_mode)) continue;
        wq_grant(dir);
        NSString *err = nil;
        if (!CSSetDirectoryMode(dir, 0555, &err) && warnings) {
            [warnings addObject:[NSString stringWithFormat:@"锁定 %@（0555）失败：%@", dir.lastPathComponent, err ?: @"unknown"]];
        }
        if (CSLstat(dir, &st)) {
            if (chflags(dir.fileSystemRepresentation, st.st_flags | UF_IMMUT) != 0 && warnings) {
                [warnings addObject:[NSString stringWithFormat:@"给 %@ 加 uchg 标记失败（已保留 0555）", dir.lastPathComponent]];
            }
        }
    }
}

CSOverlayStatus *CSInspectOverlay(NSString *carrierBundlesRoot, NSInteger slot)
{
    CSOverlayStatus *status = [CSOverlayStatus new];
    status.slot = slot;
    NSString *root = WQCanonicalVarPath(carrierBundlesRoot ?: @"");
    NSArray<NSString *> *lockDirs = CSOverlayLockDirectories(root);
    NSInteger lockedCount = 0;
    NSInteger existingCount = 0;
    for (NSString *dir in lockDirs) {
        struct stat dirSt;
        if (CSLstat(dir, &dirSt) && S_ISDIR(dirSt.st_mode)) {
            existingCount++;
            if (((dirSt.st_mode & 0222) == 0) || ((dirSt.st_flags & UF_IMMUT) != 0)) {
                lockedCount++;
            }
        }
    }
    status.lockedDirCount = lockedCount;
    status.totalDirCount = existingCount;
    status.overlayDirLocked = (lockedCount > 0);

    NSString *resolveErr = nil;
    NSString *overlayPath = CSResolveActiveOverlayPath(root, slot, &resolveErr);
    status.overlayPath = overlayPath;
    if (!overlayPath.length) {
        status.errorMessage = resolveErr;
        return status;
    }

    struct stat st;
    if (!CSLstat(overlayPath, &st) || !S_ISREG(st.st_mode)) {
        status.errorMessage = [NSString stringWithFormat:@"Overlay 文件不存在或不是普通文件：%@", overlayPath.lastPathComponent];
        return status;
    }
    status.overlayExists = YES;
    status.isMainlandChinaCarrier = CSIsMainlandChinaOverlayPath(overlayPath);
    status.isAppleInHouseBaseband = CSIsAppleInHouseBasebandForBundle(CSNonPublicBundlePath, overlayPath);

    struct stat bakSt;
    NSString *backupPath = CSOverlayBackupPathForFile(overlayPath);
    status.hasBackup = CSLstat(backupPath, &bakSt) && S_ISREG(bakSt.st_mode);

    NSDictionary *dict = CSReadPlistDict(overlayPath);
    if (!dict.count) {
        status.errorMessage = [NSString stringWithFormat:@"无法读取 Overlay：%@", overlayPath.lastPathComponent];
        return status;
    }
    status.overlayReadable = YES;
    NSString *cName = [dict[@"CarrierName"] isKindOfClass:NSString.class] ? dict[@"CarrierName"] : nil;
    status.carrierName = cName.length ? cName : nil;
    status.allowSAOnWiFi = [dict[@"AllowSAOnWiFiAssociation"] boolValue];
    status.show5GSA = [dict[@"Show5GStandaloneSwitch"] boolValue];
    status.enable5GSAByDefault = [dict[@"Enable5GStandaloneByDefault"] boolValue];
    status.derPriFileName = [dict[@"DerPriFileName"] isKindOfClass:NSString.class] ? dict[@"DerPriFileName"] : nil;
    status.derPriFileVersion = [dict[@"DerPriFileVersion"] isKindOfClass:NSString.class] ? dict[@"DerPriFileVersion"] : nil;
    NSString *overrideName = [dict[@"OverrideRoamingOperatorName"] isKindOfClass:NSString.class]
        ? dict[@"OverrideRoamingOperatorName"]
        : ([dict[@"OverrideOperatorName"] isKindOfClass:NSString.class] ? dict[@"OverrideOperatorName"] : nil);
    status.customCarrierName = overrideName.length ? overrideName : nil;
    NSString *sbName = nil;
    NSArray *sbImages = [dict[@"StatusBarImages"] isKindOfClass:NSArray.class] ? dict[@"StatusBarImages"] : nil;
    for (id item in sbImages) {
        if ([item isKindOfClass:NSDictionary.class]) {
            NSString *s = item[@"StatusBarCarrierName"];
            if ([s isKindOfClass:NSString.class] && s.length) { sbName = s; break; }
        }
    }
    status.statusBarCarrierName = overrideName.length ? overrideName : (sbName.length ? sbName : status.carrierName);
    NSString *ind5G = [dict[@"DataIndicatorOverrideForNRMmwave"] isKindOfClass:NSString.class]
        ? dict[@"DataIndicatorOverrideForNRMmwave"] : nil;
    status.dataIndicator5G = ind5G.length ? ind5G : nil;
    BOOL supportsVoNR = [dict[@"SupportsVoNR"] boolValue];
    NSDictionary *ims = [dict[@"IMSConfig"] isKindOfClass:NSDictionary.class] ? dict[@"IMSConfig"] : nil;
    NSDictionary *sms = [ims[@"SMS"] isKindOfClass:NSDictionary.class] ? ims[@"SMS"] : nil;
    NSDictionary *domains = [sms[@"SupportedDomains"] isKindOfClass:NSDictionary.class] ? sms[@"SupportedDomains"] : nil;
    BOOL smsNR = [domains[@"NR"] boolValue];
    status.supportsVoNR = supportsVoNR;
    status.smsOverNR = smsNR;
    BOOL basePatched = status.allowSAOnWiFi && status.show5GSA && status.enable5GSAByDefault &&
                       supportsVoNR && smsNR;
    if (status.isMainlandChinaCarrier) {
        status.isPatched = basePatched;
    } else {
        status.isPatched = basePatched && (CSIsNonPublicDerPriPath(status.derPriFileName) ||
                                           CSIsCMCCDerPriPath(status.derPriFileName));
    }
    return status;
}

static void CSApplyCustomNameFields(NSMutableDictionary *merged,
                                      NSDictionary *origDict,
                                      NSString *trimmedCustomName)
{
    merged[@"OverrideOperatorName"] = trimmedCustomName;
    merged[@"OverrideRoamingOperatorName"] = trimmedCustomName;

    // CommCenter only consults OverrideRoamingOperatorName when the visited
    // network PLMN (MCC+MNC, e.g. 46000) is present in SupportedSIMs.
    NSMutableOrderedSet<NSString *> *sims = [NSMutableOrderedSet orderedSet];
    NSArray *origSIMs = [origDict[@"SupportedSIMs"] isKindOfClass:NSArray.class] ? origDict[@"SupportedSIMs"] : @[];
    for (id s in origSIMs) {
        if ([s isKindOfClass:NSString.class] && [s length]) [sims addObject:s];
    }
    [sims addObjectsFromArray:@[
        @"46000", @"46001", @"46002", @"46003", @"46005",
        @"46007", @"46008", @"46009", @"46011", @"46015"
    ]];
    merged[@"SupportedSIMs"] = sims.array;

    NSMutableOrderedSet<NSString *> *matchNames = [NSMutableOrderedSet orderedSet];
    NSArray *origImages = [origDict[@"StatusBarImages"] isKindOfClass:NSArray.class] ? origDict[@"StatusBarImages"] : @[];
    for (id item in origImages) {
        if ([item isKindOfClass:NSDictionary.class]) {
            NSString *cn = item[@"CarrierName"];
            if ([cn isKindOfClass:NSString.class] && cn.length) [matchNames addObject:cn];
        }
    }
    NSString *origCarrierName = [origDict[@"CarrierName"] isKindOfClass:NSString.class] ? origDict[@"CarrierName"] : nil;
    if (origCarrierName.length) [matchNames addObject:origCarrierName];
    [matchNames addObjectsFromArray:@[
        @"CMHK", @"CTM", @"中国移动", @"中国移动全球通", @"CHINA MOBILE", @"CHINA  MOBILE", @"China Mobile",
        @"CMCC", @"CHN-CMCC", @"中国联通", @"CHN-UNICOM", @"中国电信", @"CHN-CT"
    ]];
    NSMutableArray<NSDictionary *> *newImages = [NSMutableArray arrayWithCapacity:matchNames.count];
    for (NSString *match in matchNames) {
        [newImages addObject:@{
            @"AllowPrefixMatching": @YES,
            @"CarrierName": match,
            @"StatusBarCarrierName": trimmedCustomName,
        }];
    }
    merged[@"StatusBarImages"] = newImages;
}

CSOverlayOperationResult *CSApplyOverlaySARoaming(NSString *carrierBundlesRoot,
                                                  NSInteger slot,
                                                  BOOL lockDirectories)
{
    return CSApplyOverlaySARoamingWithOptions(carrierBundlesRoot, slot, lockDirectories, nil, CSPriSourceNonPublic);
}

CSOverlayOperationResult *CSApplyOverlaySARoamingWithName(NSString *carrierBundlesRoot,
                                                          NSInteger slot,
                                                          BOOL lockDirectories,
                                                          NSString *_Nullable customCarrierName)
{
    return CSApplyOverlaySARoamingWithOptions(carrierBundlesRoot, slot, lockDirectories, customCarrierName, CSPriSourceNonPublic);
}

CSOverlayOperationResult *CSApplyOverlaySARoamingWithOptions(NSString *carrierBundlesRoot,
                                                             NSInteger slot,
                                                             BOOL lockDirectories,
                                                             NSString *_Nullable customCarrierName,
                                                             CSPriSource priSource)
{
    NSString *trimmedCustomName = [customCarrierName stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    BOOL applyCustomName = trimmedCustomName.length > 0;
    NSString *root = WQCanonicalVarPath(carrierBundlesRoot ?: @"");
    NSMutableArray<NSString *> *warnings = [NSMutableArray array];
    CSOverlayOperationResult *res = [CSOverlayOperationResult new];
    res.warnings = @[];

    CSOverlayStatus *before = CSInspectOverlay(root, slot);
    if (!before.overlayReadable || !before.overlayPath.length) {
        res.ok = NO;
        res.message = before.errorMessage ?: @"无法读取当前卡槽的 Overlay 配置文件";
        res.status = before;
        return res;
    }

    NSString *activeOverlayPath = before.overlayPath;
    NSArray<NSString *> *targetPaths = @[activeOverlayPath];

    CSUnlockOverlayDirs(root, warnings);

    BOOL isMainland = before.isMainlandChinaCarrier;
    NSMutableDictionary *patchFields = [@{
        @"Show5GSwitch": @YES,
        @"Show5GStandaloneSwitch": @YES,
        @"Enable5GStandaloneByDefault": @YES,
        @"AllowSAOnWiFiAssociation": @YES,
        @"SupportsVoNR": @YES,
        @"ShowVoNRSwitch": @YES,
    } mutableCopy];
    if (!isMainland) {
        NSString *resolvedPriRel = nil;
        NSString *resolvedPriVer = nil;
        if (priSource == CSPriSourceCMCC) {
            if (!CSResolveCMCCPriForBundle(CSCMCCNamedBundlePath, activeOverlayPath, &resolvedPriRel, &resolvedPriVer)) {
                res.ok = NO;
                res.message = @"当前设备系统 CMCC_cn.bundle 中未找到匹配本机硬件代号的 .der.pri，无法挂载 CMCC_cn PRI";
                res.status = CSInspectOverlay(root, slot);
                res.warnings = warnings.copy;
                return res;
            }
        } else {
            if (!CSResolveNonPublicPriForBundle(CSNonPublicBundlePath, activeOverlayPath, &resolvedPriRel, &resolvedPriVer)) {
                res.ok = NO;
                res.message = @"当前设备系统 NonPublicNetwork.bundle 中未找到匹配本机硬件代号的 .der.pri，暂不支持 PRI 挂载";
                res.status = CSInspectOverlay(root, slot);
                res.warnings = warnings.copy;
                return res;
            }
        }
        patchFields[@"DerPriFileName"] = resolvedPriRel ?: CSNonPublicDerPriRelPath;
        patchFields[@"DerPriFileVersion"] = resolvedPriVer ?: CSNonPublicDerPriVersion;
    }

    for (NSString *overlayPath in targetPaths) {
        NSString *backupPath = CSOverlayBackupPathForFile(overlayPath);
        NSData *origBytes = [NSData dataWithContentsOfFile:overlayPath];
        NSDictionary *origDict = CSReadPlistDict(overlayPath);
        if (!origBytes.length || !origDict.count) {
            if ([overlayPath isEqualToString:activeOverlayPath]) {
                res.ok = NO;
                res.message = @"读取原始 Overlay 失败，未做修改";
                res.status = before;
                return res;
            }
            [warnings addObject:[NSString stringWithFormat:@"跳过无法读取的同号段文件：%@", overlayPath.lastPathComponent]];
            continue;
        }

        // Keep the very first pristine backup so repeated applies never clobber it.
        struct stat bakSt;
        if (!CSLstat(backupPath, &bakSt)) {
            NSString *bakErr = nil;
            if (!CSWriteFileAtomicallyOrInPlace(backupPath, origBytes, &bakErr)) {
                if ([overlayPath isEqualToString:activeOverlayPath]) {
                    res.ok = NO;
                    res.message = [NSString stringWithFormat:@"备份原 Overlay 失败：%@", bakErr ?: @"未知错误"];
                    res.status = CSInspectOverlay(root, slot);
                    res.warnings = warnings.copy;
                    return res;
                }
                [warnings addObject:[NSString stringWithFormat:@"备份同号段文件失败（已跳过）：%@", overlayPath.lastPathComponent]];
                continue;
            }
        }

        NSMutableDictionary *merged = [origDict mutableCopy];
        [merged addEntriesFromDictionary:patchFields];

        // Deep-merge IMSConfig to enable VoNR + SMS over NR while preserving all existing IMS/VoLTE/Signaling keys untouched.
        NSMutableDictionary *ims = [merged[@"IMSConfig"] isKindOfClass:NSDictionary.class]
            ? [merged[@"IMSConfig"] mutableCopy] : [NSMutableDictionary dictionary];
        NSMutableDictionary *voice = [ims[@"Voice"] isKindOfClass:NSDictionary.class]
            ? [ims[@"Voice"] mutableCopy] : [NSMutableDictionary dictionary];
        voice[@"EnableVoNRByDefault"] = @YES;
        ims[@"Voice"] = voice;

        NSMutableDictionary *sms = [ims[@"SMS"] isKindOfClass:NSDictionary.class]
            ? [ims[@"SMS"] mutableCopy] : [NSMutableDictionary dictionary];
        NSMutableDictionary *domains = [sms[@"SupportedDomains"] isKindOfClass:NSDictionary.class]
            ? [sms[@"SupportedDomains"] mutableCopy] : [NSMutableDictionary dictionary];
        domains[@"NR"] = @YES;
        sms[@"SupportedDomains"] = domains;
        ims[@"SMS"] = sms;
        merged[@"IMSConfig"] = ims;

        if (applyCustomName) {
            CSApplyCustomNameFields(merged, origDict, trimmedCustomName);
        }

        NSError *serErr = nil;
        NSData *xmlData = [NSPropertyListSerialization dataWithPropertyList:merged
                                                                     format:NSPropertyListXMLFormat_v1_0
                                                                    options:0
                                                                      error:&serErr];
        if (!xmlData.length) {
            if ([overlayPath isEqualToString:activeOverlayPath]) {
                res.ok = NO;
                res.message = [NSString stringWithFormat:@"序列化 Overlay 失败：%@", serErr.localizedDescription ?: @"未知错误"];
                res.status = CSInspectOverlay(root, slot);
                res.warnings = warnings.copy;
                return res;
            }
            [warnings addObject:[NSString stringWithFormat:@"序列化同号段文件失败：%@", overlayPath.lastPathComponent]];
            continue;
        }

        NSString *writeErr = nil;
        if (!CSWriteFileAtomicallyOrInPlace(overlayPath, xmlData, &writeErr)) {
            if ([overlayPath isEqualToString:activeOverlayPath]) {
                res.ok = NO;
                res.message = [NSString stringWithFormat:@"写入 Overlay 失败：%@", writeErr ?: @"未知错误"];
                res.status = CSInspectOverlay(root, slot);
                res.warnings = warnings.copy;
                return res;
            }
            [warnings addObject:[NSString stringWithFormat:@"写入同号段文件失败：%@", overlayPath.lastPathComponent]];
            continue;
        }

        // Strict post-write verification: target keys + IMSConfig VoNR/SMS-NR match AND other keys untouched.
        NSDictionary *verifyDict = CSReadPlistDict(overlayPath);
        BOOL verified = (verifyDict != nil);
        for (NSString *k in patchFields) {
            if (![verifyDict[k] isEqual:patchFields[k]]) { verified = NO; break; }
        }
        if (verified) {
            NSDictionary *vIms = [verifyDict[@"IMSConfig"] isKindOfClass:NSDictionary.class] ? verifyDict[@"IMSConfig"] : nil;
            NSDictionary *vVoice = [vIms[@"Voice"] isKindOfClass:NSDictionary.class] ? vIms[@"Voice"] : nil;
            NSDictionary *vSms = [vIms[@"SMS"] isKindOfClass:NSDictionary.class] ? vIms[@"SMS"] : nil;
            NSDictionary *vDomains = [vSms[@"SupportedDomains"] isKindOfClass:NSDictionary.class] ? vSms[@"SupportedDomains"] : nil;
            if (![vVoice[@"EnableVoNRByDefault"] boolValue] || ![vDomains[@"NR"] boolValue]) {
                verified = NO;
            }
        }
        if (verified && applyCustomName) {
            if (![verifyDict[@"OverrideOperatorName"] isEqual:trimmedCustomName]) verified = NO;
            if (![verifyDict[@"OverrideRoamingOperatorName"] isEqual:trimmedCustomName]) verified = NO;
            NSArray *vImgs = [verifyDict[@"StatusBarImages"] isKindOfClass:NSArray.class] ? verifyDict[@"StatusBarImages"] : nil;
            if (!vImgs.count) verified = NO;
        }
        if (verified) {
            for (NSString *k in origDict) {
                if (patchFields[k] != nil || [k isEqualToString:@"IMSConfig"]) continue;
                if (applyCustomName && ([k isEqualToString:@"OverrideOperatorName"] || [k isEqualToString:@"OverrideRoamingOperatorName"] || [k isEqualToString:@"StatusBarImages"] || [k isEqualToString:@"SupportedSIMs"])) continue;
                if (![verifyDict[k] isEqual:origDict[k]]) { verified = NO; break; }
            }
        }
        if (!verified) {
            NSString *rbErr = nil;
            CSWriteFileAtomicallyOrInPlace(overlayPath, origBytes, &rbErr);
            if ([overlayPath isEqualToString:activeOverlayPath]) {
                res.ok = NO;
                res.message = @"写后校验未通过，已自动回滚原 Overlay 配置";
                res.status = CSInspectOverlay(root, slot);
                res.warnings = warnings.copy;
                return res;
            }
            [warnings addObject:[NSString stringWithFormat:@"同号段文件校验失败已回滚：%@", overlayPath.lastPathComponent]];
            continue;
        }
    }

    if (lockDirectories) {
        CSLockOverlayDirs(root, warnings);
    }

    res.ok = YES;
    if (isMainland) {
        res.message = [NSString stringWithFormat:@"已为卡%ld（国内卡）开启 5G SA / VoNR 开关并保留原厂 PRI 与 5G-A 优化。请手动关机再开机生效。", (long)slot];
    } else if (priSource == CSPriSourceCMCC) {
        res.message = [NSString stringWithFormat:@"已为卡%ld写入 Overlay 增强（保留原卡 VoLTE/APN，开启 SA on Wi-Fi，借用 CMCC_cn 官方 PRI 获取内地移动 5G-A 调优）。请手动关机再开机生效。", (long)slot];
    } else {
        res.message = [NSString stringWithFormat:@"已为卡%ld写入 Overlay 增强（保留原卡 VoLTE/APN，开启 SA on Wi-Fi，挂载 NonPublic 官方 PRI）。请手动关机再开机生效。", (long)slot];
    }
    res.status = CSInspectOverlay(root, slot);
    res.warnings = warnings.copy;
    return res;
}

CSOverlayOperationResult *CSSetOverlayCustomCarrierName(NSString *carrierBundlesRoot,
                                                        NSInteger slot,
                                                        NSString *_Nullable customCarrierName,
                                                        BOOL lockDirectories)
{
    NSString *trimmedCustomName = [customCarrierName stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    BOOL applyCustomName = trimmedCustomName.length > 0;
    NSString *root = WQCanonicalVarPath(carrierBundlesRoot ?: @"");
    NSMutableArray<NSString *> *warnings = [NSMutableArray array];
    CSOverlayOperationResult *res = [CSOverlayOperationResult new];
    res.warnings = @[];

    CSOverlayStatus *before = CSInspectOverlay(root, slot);
    if (!before.overlayReadable || !before.overlayPath.length) {
        res.ok = NO;
        res.message = before.errorMessage ?: @"无法读取当前卡槽的 Overlay 配置文件";
        res.status = before;
        return res;
    }

    NSString *activeOverlayPath = before.overlayPath;
    NSArray<NSString *> *targetPaths = @[activeOverlayPath];
    CSUnlockOverlayDirs(root, warnings);

    NSArray<NSString *> *nameKeys = @[
        @"OverrideOperatorName",
        @"OverrideRoamingOperatorName",
        @"StatusBarImages",
        @"SupportedSIMs",
    ];
    NSSet<NSString *> *nameKeySet = [NSSet setWithArray:nameKeys];

    for (NSString *overlayPath in targetPaths) {
        NSString *backupPath = CSOverlayBackupPathForFile(overlayPath);
        NSData *origBytes = [NSData dataWithContentsOfFile:overlayPath];
        NSDictionary *origDict = CSReadPlistDict(overlayPath);
        if (!origBytes.length || !origDict.count) {
            if ([overlayPath isEqualToString:activeOverlayPath]) {
                res.ok = NO;
                res.message = @"读取当前 Overlay 失败，未做修改";
                res.status = before;
                return res;
            }
            [warnings addObject:[NSString stringWithFormat:@"跳过无法读取的同号段文件：%@", overlayPath.lastPathComponent]];
            continue;
        }

        // Preserve pristine backup before first modification so full restore still works.
        struct stat bakSt;
        if (!CSLstat(backupPath, &bakSt)) {
            NSString *bakErr = nil;
            if (!CSWriteFileAtomicallyOrInPlace(backupPath, origBytes, &bakErr)) {
                if ([overlayPath isEqualToString:activeOverlayPath]) {
                    res.ok = NO;
                    res.message = [NSString stringWithFormat:@"备份原 Overlay 失败：%@", bakErr ?: @"未知错误"];
                    res.status = CSInspectOverlay(root, slot);
                    res.warnings = warnings.copy;
                    return res;
                }
                [warnings addObject:[NSString stringWithFormat:@"备份同号段文件失败（已跳过）：%@", overlayPath.lastPathComponent]];
                continue;
            }
        }

        NSMutableDictionary *merged = [origDict mutableCopy];
        if (applyCustomName) {
            CSApplyCustomNameFields(merged, origDict, trimmedCustomName);
        } else {
            NSDictionary *bakDict = CSReadPlistDict(backupPath);
            for (NSString *k in nameKeys) {
                id origVal = bakDict[k];
                if (origVal != nil) {
                    merged[k] = origVal;
                } else {
                    [merged removeObjectForKey:k];
                }
            }
        }

        NSError *serErr = nil;
        NSData *xmlData = [NSPropertyListSerialization dataWithPropertyList:merged
                                                                     format:NSPropertyListXMLFormat_v1_0
                                                                    options:0
                                                                      error:&serErr];
        if (!xmlData.length) {
            if ([overlayPath isEqualToString:activeOverlayPath]) {
                res.ok = NO;
                res.message = [NSString stringWithFormat:@"序列化 Overlay 失败：%@", serErr.localizedDescription ?: @"未知错误"];
                res.status = CSInspectOverlay(root, slot);
                res.warnings = warnings.copy;
                return res;
            }
            continue;
        }

        NSString *writeErr = nil;
        if (!CSWriteFileAtomicallyOrInPlace(overlayPath, xmlData, &writeErr)) {
            if ([overlayPath isEqualToString:activeOverlayPath]) {
                res.ok = NO;
                res.message = [NSString stringWithFormat:@"写入 Overlay 失败：%@", writeErr ?: @"未知错误"];
                res.status = CSInspectOverlay(root, slot);
                res.warnings = warnings.copy;
                return res;
            }
            continue;
        }

        // Strict verification: name fields updated as expected, all other keys untouched.
        NSDictionary *verifyDict = CSReadPlistDict(overlayPath);
        BOOL verified = (verifyDict != nil);
        if (verified && applyCustomName) {
            if (![verifyDict[@"OverrideOperatorName"] isEqual:trimmedCustomName]) verified = NO;
            if (![verifyDict[@"OverrideRoamingOperatorName"] isEqual:trimmedCustomName]) verified = NO;
        } else if (verified && !applyCustomName) {
            if (verifyDict[@"OverrideOperatorName"] != nil && ![verifyDict[@"OverrideOperatorName"] isEqual:merged[@"OverrideOperatorName"]]) verified = NO;
            if (verifyDict[@"OverrideRoamingOperatorName"] != nil && ![verifyDict[@"OverrideRoamingOperatorName"] isEqual:merged[@"OverrideRoamingOperatorName"]]) verified = NO;
        }
        if (verified) {
            for (NSString *k in origDict) {
                if ([nameKeySet containsObject:k]) continue;
                if (![verifyDict[k] isEqual:origDict[k]]) { verified = NO; break; }
            }
        }
        if (!verified) {
            CSWriteFileAtomicallyOrInPlace(overlayPath, origBytes, NULL);
            if ([overlayPath isEqualToString:activeOverlayPath]) {
                res.ok = NO;
                res.message = @"写后校验未通过，已自动回滚";
                res.status = CSInspectOverlay(root, slot);
                res.warnings = warnings.copy;
                return res;
            }
            continue;
        }
    }

    if (lockDirectories) {
        CSLockOverlayDirs(root, warnings);
    }

    res.ok = YES;
    if (applyCustomName) {
        res.message = [NSString stringWithFormat:@"已单独修改卡%ld信号名称为「%@」（未改动 5G SA / PRI 配置）。请重启 iPhone 生效。", (long)slot, trimmedCustomName];
    } else {
        res.message = [NSString stringWithFormat:@"已将卡%ld信号名称还原为默认（原有 5G SA 增强保持不变）。请重启 iPhone 生效。", (long)slot];
    }
    res.status = CSInspectOverlay(root, slot);
    res.warnings = warnings.copy;
    return res;
}

CSOverlayOperationResult *CSSetOverlay5GIndicator(NSString *carrierBundlesRoot,
                                                  NSInteger slot,
                                                  NSString *_Nullable indicator,
                                                  BOOL lockDirectories)
{
    NSString *root = WQCanonicalVarPath(carrierBundlesRoot ?: @"");
    NSMutableArray<NSString *> *warnings = [NSMutableArray array];
    CSOverlayOperationResult *res = [CSOverlayOperationResult new];
    res.warnings = @[];

    NSString *trimmed = [indicator stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSSet<NSString *> *allowed = [NSSet setWithArray:@[@"NRPlus", @"NRCA", @"NRUC", @"NRUWB"]];
    if (trimmed.length > 0 && ![allowed containsObject:trimmed]) {
        res.ok = NO;
        res.message = [NSString stringWithFormat:@"不支持的 5G 图标标识：%@", trimmed];
        res.status = CSInspectOverlay(root, slot);
        return res;
    }

    CSOverlayStatus *before = CSInspectOverlay(root, slot);
    if (!before.overlayPath.length) {
        res.ok = NO;
        res.message = before.errorMessage ?: @"未找到当前卡槽的 Overlay 文件";
        res.status = before;
        return res;
    }

    NSString *overlayPath = before.overlayPath;
    CSUnlockOverlayDirs(root, warnings);

    NSString *backupPath = CSOverlayBackupPathForFile(overlayPath);
    NSData *origBytes = [NSData dataWithContentsOfFile:overlayPath];
    NSDictionary *origDict = origBytes.length ? CSReadPlistDict(overlayPath) : nil;
    if (!origDict) {
        res.ok = NO;
        res.message = [NSString stringWithFormat:@"无法读取原 Overlay 文件：%@", overlayPath.lastPathComponent];
        res.status = CSInspectOverlay(root, slot);
        res.warnings = warnings.copy;
        return res;
    }

    struct stat bakSt;
    if (!CSLstat(backupPath, &bakSt)) {
        NSString *bakErr = nil;
        if (!CSWriteFileAtomicallyOrInPlace(backupPath, origBytes, &bakErr)) {
            res.ok = NO;
            res.message = [NSString stringWithFormat:@"备份原 Overlay 失败：%@", bakErr ?: @"未知错误"];
            res.status = CSInspectOverlay(root, slot);
            res.warnings = warnings.copy;
            return res;
        }
    }

    NSDictionary *backupDict = CSReadPlistDict(backupPath);
    NSMutableDictionary *merged = [origDict mutableCopy];
    if (trimmed.length > 0) {
        merged[@"DataIndicatorOverrideForNRMmwave"] = trimmed;
    } else {
        id origInd = backupDict[@"DataIndicatorOverrideForNRMmwave"];
        if ([origInd isKindOfClass:NSString.class] && [(NSString *)origInd length] > 0) {
            merged[@"DataIndicatorOverrideForNRMmwave"] = origInd;
        } else {
            [merged removeObjectForKey:@"DataIndicatorOverrideForNRMmwave"];
        }
    }

    NSError *serErr = nil;
    NSData *newData = [NSPropertyListSerialization dataWithPropertyList:merged
                                                                 format:NSPropertyListBinaryFormat_v1_0
                                                                options:0
                                                                  error:&serErr];
    if (!newData) {
        res.ok = NO;
        res.message = [NSString stringWithFormat:@"序列化 Overlay 失败：%@", serErr.localizedDescription ?: @"未知错误"];
        res.status = CSInspectOverlay(root, slot);
        res.warnings = warnings.copy;
        return res;
    }

    NSString *writeErr = nil;
    if (!CSWriteFileAtomicallyOrInPlace(overlayPath, newData, &writeErr)) {
        res.ok = NO;
        res.message = [NSString stringWithFormat:@"写入 5G 图标配置失败：%@", writeErr ?: @"未知错误"];
        res.status = CSInspectOverlay(root, slot);
        res.warnings = warnings.copy;
        return res;
    }

    NSDictionary *verifyDict = CSReadPlistDict(overlayPath);
    BOOL verified = (verifyDict != nil);
    if (verified && trimmed.length > 0) {
        verified = [verifyDict[@"DataIndicatorOverrideForNRMmwave"] isEqualToString:trimmed];
    }
    if (!verified) {
        CSWriteFileAtomicallyOrInPlace(overlayPath, origBytes, NULL);
        res.ok = NO;
        res.message = @"写后校验未通过，已自动回滚";
        res.status = CSInspectOverlay(root, slot);
        res.warnings = warnings.copy;
        return res;
    }

    if (lockDirectories) {
        CSLockOverlayDirs(root, warnings);
    }

    NSString *label = trimmed.length ? trimmed : @"默认";
    if ([trimmed isEqualToString:@"NRPlus"]) label = @"5G+";
    else if ([trimmed isEqualToString:@"NRCA"]) label = @"5GA";
    else if ([trimmed isEqualToString:@"NRUC"]) label = @"5G UC";
    else if ([trimmed isEqualToString:@"NRUWB"]) label = @"5G UW";

    res.ok = YES;
    res.message = trimmed.length
        ? [NSString stringWithFormat:@"已将卡%ld 5G 高速图标切换为「%@」（未改动 5G SA / PRI 配置）。请重启 iPhone 生效。", (long)slot, label]
        : [NSString stringWithFormat:@"已将卡%ld 5G 图标还原为默认。请重启 iPhone 生效。", (long)slot];
    res.status = CSInspectOverlay(root, slot);
    res.warnings = warnings.copy;
    return res;
}

CSOverlayOperationResult *CSRestoreOverlayBackup(NSString *carrierBundlesRoot, NSInteger slot)
{
    NSString *root = WQCanonicalVarPath(carrierBundlesRoot ?: @"");
    NSMutableArray<NSString *> *warnings = [NSMutableArray array];
    CSOverlayOperationResult *res = [CSOverlayOperationResult new];
    res.warnings = @[];

    CSOverlayStatus *before = CSInspectOverlay(root, slot);
    if (!before.overlayPath.length) {
        res.ok = NO;
        res.message = before.errorMessage ?: @"未找到当前卡槽的 Overlay 文件";
        res.status = before;
        return res;
    }

    NSString *activeOverlayPath = before.overlayPath;
    NSArray<NSString *> *targetPaths = @[activeOverlayPath];
    CSUnlockOverlayDirs(root, warnings);

    for (NSString *overlayPath in targetPaths) {
        NSString *backupPath = CSOverlayBackupPathForFile(overlayPath);
        NSData *bakBytes = [NSData dataWithContentsOfFile:backupPath];
        if (!bakBytes.length) {
            if ([overlayPath isEqualToString:activeOverlayPath]) {
                res.ok = NO;
                res.message = @"未找到 Overlay 原始备份文件";
                res.status = CSInspectOverlay(root, slot);
                res.warnings = warnings.copy;
                return res;
            }
            continue;
        }

        NSString *writeErr = nil;
        if (!CSWriteFileAtomicallyOrInPlace(overlayPath, bakBytes, &writeErr)) {
            if ([overlayPath isEqualToString:activeOverlayPath]) {
                res.ok = NO;
                res.message = [NSString stringWithFormat:@"恢复原 Overlay 失败：%@", writeErr ?: @"未知错误"];
                res.status = CSInspectOverlay(root, slot);
                res.warnings = warnings.copy;
                return res;
            }
            [warnings addObject:[NSString stringWithFormat:@"恢复同号段文件失败：%@", overlayPath.lastPathComponent]];
            continue;
        }

        struct stat bakSt;
        if (CSLstat(backupPath, &bakSt) && (bakSt.st_flags & UF_IMMUT) != 0) {
            chflags(backupPath.fileSystemRepresentation, bakSt.st_flags & ~UF_IMMUT);
        }
        CSUnlinkIfPresent(backupPath);
    }

    res.ok = YES;
    res.message = [NSString stringWithFormat:@"已恢复卡%ld的原始 Overlay 并解锁目录。请重启 iPhone 生效。", (long)slot];
    res.status = CSInspectOverlay(root, slot);
    res.warnings = warnings.copy;
    return res;
}

CSOverlayOperationResult *CSSetCarrierDirsLocked(NSString *carrierBundlesRoot,
                                                 BOOL locked,
                                                 NSInteger slot)
{
    NSString *root = WQCanonicalVarPath(carrierBundlesRoot ?: @"");
    NSMutableArray<NSString *> *warnings = [NSMutableArray array];
    if (locked) {
        CSLockOverlayDirs(root, warnings);
    } else {
        CSUnlockOverlayDirs(root, warnings);
    }

    CSOverlayStatus *after = CSInspectOverlay(root, (slot == 2) ? 2 : 1);
    BOOL ok = locked ? (after.lockedDirCount == after.totalDirCount && after.totalDirCount > 0)
                     : (after.lockedDirCount == 0);
    CSOverlayOperationResult *res = [CSOverlayOperationResult new];
    res.ok = ok;
    res.status = after;
    res.warnings = warnings.copy;
    if (ok) {
        res.message = locked
            ? [NSString stringWithFormat:@"已锁定全部 %ld 个运营商目录（0555 + uchg）", (long)after.totalDirCount]
            : @"已解锁全部运营商目录（0755），现在可以正常切换 eSIM 或更新配置";
    } else {
        res.message = locked ? @"部分目录未能完全锁定" : @"部分目录未能完全解锁";
    }
    return res;
}
