#import <Foundation/Foundation.h>

#import "CarrierEngine.h"

#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static int failures = 0;
static int checks = 0;

#define CHECK(condition, message) do { \
    checks++; \
    if (!(condition)) { \
        failures++; \
        fprintf(stderr, "FAIL %s:%d — %s\n", __FILE__, __LINE__, message); \
    } \
} while (0)

static NSString *CSRealPath(NSString *path)
{
    char resolved[PATH_MAX];
    if (!realpath(path.fileSystemRepresentation, resolved)) return nil;
    return [NSString stringWithUTF8String:resolved];
}

static NSString *CSNewTestRoot(NSString *name)
{
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [NSString stringWithFormat:@"CarrierSwitchTests-%@-%@", name, NSUUID.UUID.UUIDString]];
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *real = CSRealPath(root);
    chmod(real.fileSystemRepresentation, 0755);
    return real;
}

static BOOL CSMakeDirectory(NSString *path)
{
    BOOL ok = [NSFileManager.defaultManager createDirectoryAtPath:path
                                      withIntermediateDirectories:YES attributes:nil error:nil];
    if (ok) chmod(path.fileSystemRepresentation, 0755);
    return ok;
}

static BOOL CSMakeSymlink(NSString *target, NSString *path)
{
    return symlink(target.fileSystemRepresentation, path.fileSystemRepresentation) == 0;
}

static BOOL CSPathIsSymlinkTo(NSString *path, NSString *expected)
{
    char buffer[PATH_MAX] = {0};
    ssize_t n = readlink(path.fileSystemRepresentation, buffer, sizeof(buffer) - 1);
    if (n <= 0) return NO;
    NSString *actual = [[NSString alloc] initWithBytes:buffer length:(NSUInteger)n encoding:NSUTF8StringEncoding];
    return [actual isEqualToString:expected];
}

typedef struct {
    NSString *root;
    NSString *links;
    NSString *original;
    NSString *cmcc;
    NSString *nonPublic;
} CSTestWorkspace;

static CSTestWorkspace CSCreateWorkspace(NSString *name)
{
    CSTestWorkspace w = {0};
    w.root = CSNewTestRoot(name);
    w.links = [w.root stringByAppendingPathComponent:@"BundleLinks"];
    CSMakeDirectory(w.links);
    chmod(w.links.fileSystemRepresentation, 0755);
    w.original = [w.root stringByAppendingPathComponent:@"45412"];
    w.cmcc = [w.root stringByAppendingPathComponent:@"46002"];
    w.nonPublic = [w.root stringByAppendingPathComponent:@"NonPublicNetwork.bundle"];
    CSMakeDirectory(w.original);
    CSMakeDirectory(w.cmcc);
    CSMakeDirectory(w.nonPublic);
    return w;
}

static void CSRemoveWorkspace(CSTestWorkspace w)
{
    chmod(w.links.fileSystemRepresentation, 0755);
    [NSFileManager.defaultManager removeItemAtPath:w.root error:nil];
}

static NSString *CSLinkPath(CSTestWorkspace w)
{
    return [w.links stringByAppendingPathComponent:@"Carrier1Bundle.bundle"];
}

static void CSTestInspectAndLockedSwitch(void)
{
    CSTestWorkspace w = CSCreateWorkspace(@"locked");
    NSString *link = CSLinkPath(w);
    CHECK(CSMakeSymlink(w.original, link), "initial symlink created");

    CSWorkspaceStatus *initial = CSInspectWorkspace(w.links, CSCarrier1LinkName);
    CHECK(initial.accessReady, "inspect: access ready");
    CHECK(initial.directoryMode == 0755, "inspect: initial directory mode 0755");
    CHECK(initial.linkKind == CSLinkKindSymbolicLink, "inspect: link kind is symbolic link");
    CHECK([initial.linkTarget isEqualToString:w.original], "inspect: initial link target");
    CHECK(initial.linkTargetExists && initial.linkTargetIsDirectory, "inspect: target exists and is a directory");
    CHECK(initial.backups.count == 0, "inspect: no backups before switching");

    NSString *backup = @"Carrier1Bundle.bundle.carrierswitch.test.bak";
    CSOperationResult *switched = CSSwitchLink(w.links, CSCarrier1LinkName, w.cmcc, backup, YES);
    CHECK(switched.ok, "switch: returns success");
    CHECK([switched.previousTarget isEqualToString:w.original], "switch: records previous target");
    CHECK([switched.resultingTarget isEqualToString:w.cmcc], "switch: records resulting target");
    CHECK(switched.lockedAfter, "switch: reports directory locked");
    CHECK(switched.directoryModeBefore == 0755, "switch: records mode before unlocking");
    CHECK(switched.directoryModeAfter == 0555, "switch: directory mode after is 0555");
    CHECK(switched.warnings.count == 0, "switch: no warnings");
    CHECK(CSPathIsSymlinkTo(link, w.cmcc), "switch: active link points to target");
    CHECK(CSPathIsSymlinkTo([w.links stringByAppendingPathComponent:backup], w.original),
          "switch: backup still points to the original target");

    CSWorkspaceStatus *after = switched.status;
    CHECK(after.accessReady, "after switch: directory remains readable");
    CHECK(after.directoryMode == 0555, "after switch: live directory is locked");
    CHECK([after.linkTarget isEqualToString:w.cmcc], "after switch: inspect sees new target");
    CHECK(after.backups.count == 1, "after switch: one backup listed");
    CHECK([after.backups.firstObject.name isEqualToString:backup], "after switch: backup name listed");
    CHECK([after.backups.firstObject.target isEqualToString:w.original], "after switch: backup target listed");

    CSOperationResult *restored = CSRestoreBackup(w.links, CSCarrier1LinkName, backup, 0755);
    CHECK(restored.ok, "restore: returns success");
    CHECK([restored.resultingTarget isEqualToString:w.original], "restore: resulting target is original");
    CHECK(CSPathIsSymlinkTo(link, w.original), "restore: active link points to original");
    CHECK(restored.directoryModeAfter == 0755, "restore: requested 0755 is applied");
    CHECK(restored.savedCurrentAs.length > 0, "restore: reports the saved current link");
    CHECK(CSPathIsSymlinkTo([w.links stringByAppendingPathComponent:restored.savedCurrentAs], w.cmcc),
          "restore: displaced link was kept");
    CHECK(![NSFileManager.defaultManager fileExistsAtPath:[w.links stringByAppendingPathComponent:backup]],
          "restore: backup name was consumed by the restored link");
    CHECK([NSFileManager.defaultManager fileExistsAtPath:link], "restore: active link exists");
    CHECK(restored.status.accessReady && restored.status.directoryMode == 0755,
          "restore: status refreshed after restore");

    CSRemoveWorkspace(w);
}

static void CSTestSwitchWithoutLock(void)
{
    CSTestWorkspace w = CSCreateWorkspace(@"nolock");
    NSString *link = CSLinkPath(w);
    CSMakeSymlink(w.original, link);
    NSString *backup = @"Carrier1Bundle.bundle.carrierswitch.first.bak";
    CSOperationResult *result = CSSwitchLink(w.links, CSCarrier1LinkName, w.nonPublic, backup, NO);
    CHECK(result.ok, "no-lock switch: success");
    CHECK(!result.lockedAfter, "no-lock switch: not locked");
    CHECK(result.directoryModeAfter == 0755, "no-lock switch: mode stayed 0755");
    CHECK(CSPathIsSymlinkTo(link, w.nonPublic), "no-lock switch: target changed");
    CSRemoveWorkspace(w);
}

static void CSTestMissingTargetLeavesLinkUntouched(void)
{
    CSTestWorkspace w = CSCreateWorkspace(@"missingtarget");
    NSString *link = CSLinkPath(w);
    CSMakeSymlink(w.original, link);
    NSString *missing = [w.root stringByAppendingPathComponent:@"does-not-exist"];
    CSOperationResult *result = CSSwitchLink(w.links, CSCarrier1LinkName, missing, @"Carrier1Bundle.bundle.carrierswitch.x.bak", YES);
    CHECK(!result.ok, "missing target: rejected");
    CHECK([result.message containsString:@"目标不存在"], "missing target: useful message");
    CHECK(CSPathIsSymlinkTo(link, w.original), "missing target: current link untouched");
    CHECK(result.status.backups.count == 0, "missing target: no backup created");
    CHECK(result.status.directoryMode == 0755, "missing target: mode untouched");
    CSRemoveWorkspace(w);
}

static void CSTestExistingBackupNameIsNotReplaced(void)
{
    CSTestWorkspace w = CSCreateWorkspace(@"collision");
    NSString *link = CSLinkPath(w);
    CSMakeSymlink(w.original, link);
    NSString *backup = @"Carrier1Bundle.bundle.carrierswitch.collision.bak";
    NSString *backupPath = [w.links stringByAppendingPathComponent:backup];
    [@"sentinel" writeToFile:backupPath atomically:NO encoding:NSUTF8StringEncoding error:nil];
    CSOperationResult *result = CSSwitchLink(w.links, CSCarrier1LinkName, w.cmcc, backup, YES);
    CHECK(!result.ok, "collision: switch rejected");
    CHECK([result.message containsString:@"备份文件名已存在"], "collision: useful message");
    CHECK(CSPathIsSymlinkTo(link, w.original), "collision: current link untouched");
    NSString *sentinel = [NSString stringWithContentsOfFile:backupPath encoding:NSUTF8StringEncoding error:nil];
    CHECK([sentinel isEqualToString:@"sentinel"], "collision: existing file not overwritten");
    CSRemoveWorkspace(w);
}

static void CSTestNonSymlinkLinkIsNotTouched(void)
{
    CSTestWorkspace w = CSCreateWorkspace(@"notlink");
    NSString *link = CSLinkPath(w);
    CSMakeDirectory(link);
    NSString *sentinel = [link stringByAppendingPathComponent:@"keep.txt"];
    [@"keep" writeToFile:sentinel atomically:NO encoding:NSUTF8StringEncoding error:nil];
    CSWorkspaceStatus *status = CSInspectWorkspace(w.links, CSCarrier1LinkName);
    CHECK(status.linkKind == CSLinkKindDirectory, "non-symlink: inspect reports directory");
    CSOperationResult *result = CSSwitchLink(w.links, CSCarrier1LinkName, w.cmcc, @"Carrier1Bundle.bundle.carrierswitch.n.bak", YES);
    CHECK(!result.ok, "non-symlink: switch rejected");
    CHECK([result.message containsString:@"不是符号链接"], "non-symlink: useful message");
    CHECK([NSFileManager.defaultManager fileExistsAtPath:sentinel], "non-symlink: folder contents preserved");
    CHECK(result.status.backups.count == 0, "non-symlink: no backup created");
    CSRemoveWorkspace(w);
}

static void CSTestMultipleSwitchesAndOriginalBackup(void)
{
    CSTestWorkspace w = CSCreateWorkspace(@"multiple");
    NSString *link = CSLinkPath(w);
    CSMakeSymlink(w.original, link);
    NSString *first = @"Carrier1Bundle.bundle.carrierswitch.one.bak";
    NSString *second = @"Carrier1Bundle.bundle.carrierswitch.two.bak";

    CSOperationResult *one = CSSwitchLink(w.links, CSCarrier1LinkName, w.cmcc, first, YES);
    CHECK(one.ok, "multiple: first switch success");
    CSOperationResult *two = CSSwitchLink(w.links, CSCarrier1LinkName, w.nonPublic, second, YES);
    CHECK(two.ok, "multiple: second switch success from locked directory");
    CHECK(two.directoryModeBefore == 0555, "multiple: before mode reports currently locked 0555");
    CHECK(two.directoryModeAfter == 0555, "multiple: locked again after second switch");
    CHECK(CSPathIsSymlinkTo(link, w.nonPublic), "multiple: current target is second target");
    CHECK(two.status.backups.count == 2, "multiple: both backups remain");
    CHECK(CSPathIsSymlinkTo([w.links stringByAppendingPathComponent:first], w.original),
          "multiple: first backup remains original");
    CHECK(CSPathIsSymlinkTo([w.links stringByAppendingPathComponent:second], w.cmcc),
          "multiple: second backup holds intermediate target");

    CSOperationResult *restored = CSRestoreBackup(w.links, CSCarrier1LinkName, first, 0755);
    CHECK(restored.ok, "multiple: restore original backup works");
    CHECK([restored.resultingTarget isEqualToString:w.original], "multiple: restored to original");
    CHECK(restored.directoryModeAfter == 0755, "multiple: directory unlocked after restore");
    CHECK(CSPathIsSymlinkTo([w.links stringByAppendingPathComponent:second], w.cmcc),
          "multiple: other backup still exists after restore");
    CSRemoveWorkspace(w);
}

static void CSTestManualBackupAndErrors(void)
{
    CSTestWorkspace w = CSCreateWorkspace(@"manual");
    NSString *link = CSLinkPath(w);
    CSMakeSymlink(w.cmcc, link);
    NSString *manualBackup = @"Carrier1Bundle.bundle.bak";
    CSMakeSymlink(w.original, [w.links stringByAppendingPathComponent:manualBackup]);

    CSWorkspaceStatus *status = CSInspectWorkspace(w.links, CSCarrier1LinkName);
    BOOL found = NO;
    for (CSBackupItem *item in status.backups) {
        if ([item.name isEqualToString:manualBackup] && [item.target isEqualToString:w.original]) found = YES;
    }
    CHECK(found, "manual: pre-existing .bak symlink is listed");
    CSOperationResult *restored = CSRestoreBackup(w.links, CSCarrier1LinkName, manualBackup, 0755);
    CHECK(restored.ok, "manual: restore from pre-existing .bak works");
    CHECK(CSPathIsSymlinkTo(link, w.original), "manual: active link now original");
    CHECK(restored.savedCurrentAs.length > 0, "manual: old active link kept");
    CHECK(CSPathIsSymlinkTo([w.links stringByAppendingPathComponent:restored.savedCurrentAs], w.cmcc),
          "manual: old active link points at CMCC");

    CSWorkspaceStatus *missingWorkspace = CSInspectWorkspace([w.root stringByAppendingPathComponent:@"none"], CSCarrier1LinkName);
    CHECK(!missingWorkspace.accessReady && !missingWorkspace.directoryExists,
          "missing workspace: reports unavailable");
    CHECK(missingWorkspace.accessError.length > 0, "missing workspace: has error text");

    CSOperationResult *badName = CSSwitchLink(w.links, CSCarrier1LinkName, w.cmcc, @"bad/name", NO);
    CHECK(!badName.ok, "invalid backup name: rejected");
    CSOperationResult *badTarget = CSSwitchLink(w.links, CSCarrier1LinkName, @"relative/target", @"Carrier1Bundle.bundle.cs.bad.bak", NO);
    CHECK(!badTarget.ok, "invalid target: rejected");
    CSOperationResult *unknownRestore = CSRestoreBackup(w.links, CSCarrier1LinkName, @"Carrier1Bundle.bundle.carrierswitch.nope.bak", 0755);
    CHECK(!unknownRestore.ok, "unknown backup: rejected");
    CSRemoveWorkspace(w);
}

static void CSTestDirectoryReadOnlyFailureRestoresMode(void)
{
    CSTestWorkspace w = CSCreateWorkspace(@"rollbackmode");
    NSString *link = CSLinkPath(w);
    CSMakeSymlink(w.original, link);
    chmod(w.links.fileSystemRepresentation, 0555);
    NSString *missing = [w.root stringByAppendingPathComponent:@"not-here"];
    CSOperationResult *result = CSSwitchLink(w.links, CSCarrier1LinkName, missing, @"Carrier1Bundle.bundle.carrierswitch.nope.bak", YES);
    CHECK(!result.ok, "rollback mode: missing target rejected");
    CHECK(result.status.directoryMode == 0555, "rollback mode: original 0555 remains");
    struct stat st;
    CHECK(lstat(w.links.fileSystemRepresentation, &st) == 0 && (st.st_mode & 0777) == 0555,
          "rollback mode: lstat sees 0555");
    CSRemoveWorkspace(w);
}

static void CSTestSecondSlotIsIndependent(void)
{
    CSTestWorkspace w = CSCreateWorkspace(@"slot2");
    NSString *link1 = CSLinkPath(w);
    NSString *link2 = [w.links stringByAppendingPathComponent:CSCarrier2LinkName];
    CSMakeSymlink(w.original, link1);
    CSMakeSymlink(w.nonPublic, link2);

    CSWorkspaceStatus *firstBefore = CSInspectWorkspace(w.links, CSCarrier1LinkName);
    CSWorkspaceStatus *secondBefore = CSInspectWorkspace(w.links, CSCarrier2LinkName);
    CHECK([firstBefore.linkName isEqualToString:CSCarrier1LinkName], "slot2: first slot reports its link name");
    CHECK([secondBefore.linkName isEqualToString:CSCarrier2LinkName], "slot2: second slot reports its link name");
    CHECK([secondBefore.linkTarget isEqualToString:w.nonPublic], "slot2: initial second target");
    CHECK(secondBefore.backups.count == 0, "slot2: no backups initially");

    NSString *backup2 = @"Carrier2Bundle.bundle.carrierswitch.slot2.bak";
    CSOperationResult *switched = CSSwitchLink(w.links, CSCarrier2LinkName, w.cmcc, backup2, YES);
    CHECK(switched.ok, "slot2: switch succeeds");
    CHECK(switched.directoryModeAfter == 0555, "slot2: shared directory locked");
    CHECK([switched.status.linkName isEqualToString:CSCarrier2LinkName], "slot2: post status is for slot2");
    CHECK(CSPathIsSymlinkTo(link1, w.original), "slot2: slot1 link is untouched");
    CHECK(CSPathIsSymlinkTo(link2, w.cmcc), "slot2: slot2 link points to new target");
    CHECK(CSPathIsSymlinkTo([w.links stringByAppendingPathComponent:backup2], w.nonPublic),
          "slot2: second-slot backup has original target");

    CSWorkspaceStatus *firstAfter = CSInspectWorkspace(w.links, CSCarrier1LinkName);
    CSWorkspaceStatus *secondAfter = CSInspectWorkspace(w.links, CSCarrier2LinkName);
    CHECK(firstAfter.backups.count == 0, "slot2: slot1 backup list excludes slot2 backups");
    CHECK(secondAfter.backups.count == 1, "slot2: slot2 sees its backup");
    CHECK([secondAfter.backups.firstObject.name isEqualToString:backup2], "slot2: listed backup name");
    CHECK(firstAfter.directoryMode == 0555, "slot2: slot1 status sees shared directory lock");
    CHECK([firstAfter.linkTarget isEqualToString:w.original], "slot2: slot1 target remains original");

    CSOperationResult *restored = CSRestoreBackup(w.links, CSCarrier2LinkName, backup2, 0755);
    CHECK(restored.ok, "slot2: restore succeeds");
    CHECK(CSPathIsSymlinkTo(link1, w.original), "slot2: restore leaves slot1 untouched");
    CHECK(CSPathIsSymlinkTo(link2, w.nonPublic), "slot2: second slot returned to original target");
    CHECK(restored.directoryModeAfter == 0755, "slot2: restore requested mode");
    CHECK([restored.status.linkName isEqualToString:CSCarrier2LinkName], "slot2: restore status is slot2");
    CHECK(restored.savedCurrentAs.length > 0, "slot2: displaced second-slot link stored");
    CHECK(CSPathIsSymlinkTo([w.links stringByAppendingPathComponent:restored.savedCurrentAs], w.cmcc),
          "slot2: displaced link still points to CMCC");
    CSRemoveWorkspace(w);
}

static void CSTestCandidateResolutionAndLinkValidation(void)
{
    CSTestWorkspace w = CSCreateWorkspace(@"candidates");
    NSString *link1 = CSLinkPath(w);
    CSMakeSymlink(w.original, link1);
    NSString *missing = [w.root stringByAppendingPathComponent:@"not-installed.bundle"];

    NSString *resolved = CSTargetPathFromCandidates(@[missing, w.nonPublic]);
    CHECK([resolved isEqualToString:w.nonPublic], "candidates: first existing path is selected");
    NSString *noResolved = CSTargetPathFromCandidates(@[missing, [w.root stringByAppendingPathComponent:@"also-missing"]]);
    CHECK(noResolved == nil, "candidates: nil when none exists");

    NSString *backup = @"Carrier1Bundle.bundle.carrierswitch.candidate.bak";
    CSOperationResult *result = CSSwitchLinkToCandidates(w.links, CSCarrier1LinkName,
                                                         @[missing, w.nonPublic], backup, NO);
    CHECK(result.ok, "candidates: switch uses the resolved candidate");
    CHECK(CSPathIsSymlinkTo(link1, w.nonPublic), "candidates: link points to resolved path");
    CHECK([result.resultingTarget isEqualToString:w.nonPublic], "candidates: result records resolved path");

    CSOperationResult *bad = CSSwitchLinkToCandidates(w.links, CSCarrier1LinkName,
                                                      @[missing], @"Carrier1Bundle.bundle.carrierswitch.none.bak", NO);
    CHECK(!bad.ok, "candidates: fails when no target path exists");
    CHECK([bad.message containsString:@"找不到可用的目标"], "candidates: useful failure message");
    CHECK(CSPathIsSymlinkTo(link1, w.nonPublic), "candidates: failed resolution leaves current link untouched");

    CSOperationResult *badLink = CSSwitchLink(w.links, @"Operator9Bundle.bundle", w.cmcc, backup, NO);
    CHECK(!badLink.ok, "link validation: unknown link name rejected");
    CSRemoveWorkspace(w);
}

static void CSTestUnverifiableTargetAllowsSwitch(void)
{
    CSTestWorkspace w = CSCreateWorkspace(@"unverifiable");
    NSString *link1 = CSLinkPath(w);
    CSMakeSymlink(w.original, link1);
    NSString *protectedDir = [w.root stringByAppendingPathComponent:@"protected"];
    CSMakeDirectory(protectedDir);
    NSString *hiddenTarget = [protectedDir stringByAppendingPathComponent:@"46002"];
    CSMakeDirectory(hiddenTarget);
    chmod(protectedDir.fileSystemRepresentation, 0);
    errno = 0;

    CSOperationResult *result = CSSwitchLinkToCandidates(
        w.links, CSCarrier1LinkName, @[hiddenTarget],
        @"Carrier1Bundle.bundle.carrierswitch.unverifiable.bak", NO);
    chmod(protectedDir.fileSystemRepresentation, 0755);

    CHECK(result.ok, "unverifiable: switch proceeds when system path cannot be inspected");
    CHECK(CSPathIsSymlinkTo(link1, hiddenTarget), "unverifiable: link points at the guide candidate");
    CHECK(result.warnings.count >= 1, "unverifiable: result carries a verification warning");
    CHECK(result.directoryModeAfter == 0755, "unverifiable: mode unchanged after non-locking switch");
    CSRemoveWorkspace(w);
}

static void CSTestManualLockToggle(void)
{
    CSTestWorkspace w = CSCreateWorkspace(@"locktoggle");
    CSMakeSymlink(w.original, CSLinkPath(w));
    chmod(w.links.fileSystemRepresentation, 0755);

    CSOperationResult *lock = CSSetBundleLinksLocked(w.links, YES, CSCarrier1LinkName);
    CHECK(lock.ok, "manual lock: succeeds");
    CHECK(lock.lockedAfter, "manual lock: result reports locked");
    CHECK((lock.directoryModeAfter & 0777) == 0555, "manual lock: directory mode becomes 0555");

    CSOperationResult *lockAgain = CSSetBundleLinksLocked(w.links, YES, CSCarrier1LinkName);
    CHECK(lockAgain.ok && (lockAgain.directoryModeAfter & 0777) == 0555,
          "manual lock: locking an already locked directory is a safe no-op");

    CSOperationResult *unlock = CSSetBundleLinksLocked(w.links, NO, CSCarrier1LinkName);
    CHECK(unlock.ok, "manual unlock: succeeds");
    CHECK((unlock.directoryModeAfter & 0777) == 0755, "manual unlock: owner write is restored without extra bits");

    CSOperationResult *switchAfterUnlock = CSSwitchLinkToCandidates(
        w.links, CSCarrier1LinkName, @[w.nonPublic],
        @"Carrier1Bundle.bundle.carrierswitch.manual-lock.bak", NO);
    CHECK(switchAfterUnlock.ok, "manual flow: switching works after unlocking");

    CSOperationResult *relock = CSSetBundleLinksLocked(w.links, YES, CSCarrier1LinkName);
    CHECK(relock.ok && (relock.directoryModeAfter & 0777) == 0555,
          "manual flow: directory can be locked again after switching");
    CHECK(CSPathIsSymlinkTo(CSLinkPath(w), w.nonPublic), "manual flow: lock toggle leaves the switched link intact");
    CSRemoveWorkspace(w);
}

static NSArray<NSString *> *CSBackupNames(CSTestWorkspace w, NSString *linkName)
{
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (CSBackupItem *item in CSInspectWorkspace(w.links, linkName).backups) [names addObject:item.name];
    return names;
}

static void CSTestOnlyNewestAutomaticBackupIsKept(void)
{
    CSTestWorkspace w = CSCreateWorkspace(@"prune");
    NSString *link1 = CSLinkPath(w);
    CSMakeSymlink(w.original, link1);
    CSMakeSymlink(w.original, [w.links stringByAppendingPathComponent:CSCarrier2LinkName]);
    NSString *first = @"Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak";
    NSString *second = @"Carrier1Bundle.bundle.carrierswitch-20261219-110000-BBBBBB.bak";
    NSString *third = @"Carrier1Bundle.bundle.carrierswitch-20261219-120000-CCCCCC.bak";
    NSString *slot2 = @"Carrier2Bundle.bundle.carrierswitch-20261219-100000-DDDDDD.bak";
    NSString *manual = @"Carrier1Bundle.bundle.bak";
    NSString *oldReplaced = @"Carrier1Bundle.bundle.carrierswitch.replaced-1700000000";
    NSString *regular = @"Carrier1Bundle.bundle.carrierswitch-notalink.bak";
    NSString *regularPath = [w.links stringByAppendingPathComponent:regular];
    CSMakeSymlink(w.nonPublic, [w.links stringByAppendingPathComponent:manual]);
    CSMakeSymlink(w.nonPublic, [w.links stringByAppendingPathComponent:oldReplaced]);
    [@"keep" writeToFile:regularPath atomically:NO encoding:NSUTF8StringEncoding error:nil];

    CHECK(CSSwitchLink(w.links, CSCarrier2LinkName, w.cmcc, slot2, NO).ok, "prune: slot2 switch");
    CHECK([CSBackupNames(w, CSCarrier1LinkName) containsObject:oldReplaced],
          "prune: slot2 switch leaves slot1 backups alone");

    CSOperationResult *one = CSSwitchLink(w.links, CSCarrier1LinkName, w.cmcc, first, YES);
    CHECK(one.ok && one.warnings.count == 0, "prune: first switch has no warnings");
    NSSet *expected = [NSSet setWithArray:@[first, manual]];
    CHECK([[NSSet setWithArray:CSBackupNames(w, CSCarrier1LinkName)] isEqualToSet:expected],
          "prune: older replaced link removed, manual backup kept");

    CSOperationResult *two = CSSwitchLink(w.links, CSCarrier1LinkName, w.nonPublic, second, YES);
    CHECK(two.ok && two.directoryModeAfter == 0555, "prune: works from a locked directory and locks again");
    expected = [NSSet setWithArray:@[second, manual]];
    CHECK([[NSSet setWithArray:CSBackupNames(w, CSCarrier1LinkName)] isEqualToSet:expected],
          "prune: only the newest automatic backup remains");
    CHECK(CSPathIsSymlinkTo([w.links stringByAppendingPathComponent:second], w.cmcc),
          "prune: newest backup holds the previous target");
    CHECK([NSFileManager.defaultManager fileExistsAtPath:w.original], "prune: backup target itself is untouched");

    NSString *missing = [w.root stringByAppendingPathComponent:@"missing"];
    CHECK(!CSSwitchLink(w.links, CSCarrier1LinkName, missing, third, YES).ok, "prune: failed switch rejected");
    CHECK([[NSSet setWithArray:CSBackupNames(w, CSCarrier1LinkName)] isEqualToSet:expected],
          "prune: failed switch removes nothing");

    CSOperationResult *restored = CSRestoreBackup(w.links, CSCarrier1LinkName, second, 0755);
    CHECK(restored.ok && restored.warnings.count == 0, "prune: restore succeeds");
    CHECK(CSPathIsSymlinkTo(link1, w.cmcc), "prune: restored target is live");
    expected = [NSSet setWithArray:@[restored.savedCurrentAs ?: @"", manual]];
    CHECK([[NSSet setWithArray:CSBackupNames(w, CSCarrier1LinkName)] isEqualToSet:expected],
          "prune: restore leaves one automatic backup");

    CSOperationResult *fromManual = CSRestoreBackup(w.links, CSCarrier1LinkName, manual, 0755);
    CHECK(fromManual.ok, "prune: restore from manual backup");
    CHECK([CSBackupNames(w, CSCarrier1LinkName) isEqualToArray:@[fromManual.savedCurrentAs ?: @""]],
          "prune: previous automatic backup replaced by the newest one");

    // With no live link there is no newer backup, so nothing may be removed.
    unlink(link1.fileSystemRepresentation);
    CSMakeSymlink(w.cmcc, [w.links stringByAppendingPathComponent:third]);
    CSOperationResult *fromMissing = CSRestoreBackup(w.links, CSCarrier1LinkName, third, 0755);
    CHECK(fromMissing.ok && !fromMissing.savedCurrentAs, "prune: restore into a missing link");
    CHECK([CSBackupNames(w, CSCarrier1LinkName) isEqualToArray:@[fromManual.savedCurrentAs ?: @""]],
          "prune: other backup survives when no newer one was made");

    CHECK([NSFileManager.defaultManager fileExistsAtPath:regularPath], "prune: non-symlink with a matching name is kept");
    CHECK([CSBackupNames(w, CSCarrier2LinkName) isEqualToArray:@[slot2]], "prune: slot2 backup is untouched");
    CSRemoveWorkspace(w);
}

static void CSTestDeleteBackups(void)
{
    CSTestWorkspace w = CSCreateWorkspace(@"delete");
    NSString *link1 = CSLinkPath(w);
    NSString *oldSwitch = @"Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak";
    NSString *oldRestore = @"Carrier1Bundle.bundle.carrierswitch.replaced-1700000000";
    NSString *manual = @"Carrier1Bundle.bundle.bak";
    NSString *slot2 = @"Carrier2Bundle.bundle.carrierswitch-20261219-100000-DDDDDD.bak";
    NSString *newest = @"Carrier1Bundle.bundle.carrierswitch-20261219-090000-EEEEEE.bak";
    NSString *regular = @"Carrier1Bundle.bundle.carrierswitch-notalink.bak";
    NSString *regularPath = [w.links stringByAppendingPathComponent:regular];
    CSMakeSymlink(w.cmcc, link1);
    CSMakeSymlink(w.cmcc, [w.links stringByAppendingPathComponent:CSCarrier2LinkName]);
    CSMakeSymlink(w.original, [w.links stringByAppendingPathComponent:oldSwitch]);
    CSMakeSymlink(w.nonPublic, [w.links stringByAppendingPathComponent:oldRestore]);
    CSMakeSymlink(w.original, [w.links stringByAppendingPathComponent:manual]);
    CSMakeSymlink(w.original, [w.links stringByAppendingPathComponent:slot2]);
    [@"keep" writeToFile:regularPath atomically:NO encoding:NSUTF8StringEncoding error:nil];

    // The newest backup is the one renamed last, whatever its name says.
    sleep(2);
    NSString *staging = [w.links stringByAppendingPathComponent:@"staging"];
    CSMakeSymlink(w.nonPublic, staging);
    rename(staging.fileSystemRepresentation,
           [w.links stringByAppendingPathComponent:newest].fileSystemRepresentation);
    NSArray<CSBackupItem *> *items = CSInspectWorkspace(w.links, CSCarrier1LinkName).backups;
    CHECK(items.count == 4 && [items.firstObject.name isEqualToString:newest], "delete: newest backup is listed first");
    for (CSBackupItem *item in items) {
        CHECK(item.automatic == ![item.name isEqualToString:manual], "delete: automatic flag");
    }

    NSSet *all = [NSSet setWithArray:@[oldSwitch, oldRestore, manual, newest]];
    NSArray<NSArray<NSString *> *> *rejected = @[
        @[], @[oldSwitch, slot2], @[oldSwitch, regular], @[CSCarrier1LinkName],
        @[@"../46002"], @[oldSwitch, @"Carrier1Bundle.bundle.carrierswitch-nope.bak"],
    ];
    for (NSArray<NSString *> *names in rejected) {
        CHECK(!CSDeleteBackups(w.links, CSCarrier1LinkName, names).ok, "delete: invalid selection rejected");
        CHECK([[NSSet setWithArray:CSBackupNames(w, CSCarrier1LinkName)] isEqualToSet:all],
              "delete: rejected selection removes nothing");
    }
    CHECK(!CSDeleteBackups(w.links, @"Operator1Bundle.bundle", @[oldSwitch]).ok, "delete: invalid slot link rejected");

    CSOperationResult *many = CSDeleteBackups(w.links, CSCarrier1LinkName, @[oldSwitch, oldRestore, oldSwitch]);
    CHECK(many.ok && many.warnings.count == 0, "delete: several old backups");
    CHECK([[NSSet setWithArray:CSBackupNames(w, CSCarrier1LinkName)] isEqualToSet:([NSSet setWithArray:@[newest, manual]])],
          "delete: only the selected backups are gone");
    CHECK(many.directoryModeAfter == 0755, "delete: open directory stays open");

    chmod(w.links.fileSystemRepresentation, 0555);
    CSOperationResult *locked = CSDeleteBackups(w.links, CSCarrier1LinkName, @[manual]);
    CHECK(locked.ok && locked.warnings.count == 0, "delete: works from a locked directory");
    CHECK(locked.directoryModeAfter == 0555 && locked.lockedAfter, "delete: directory is locked again");
    CHECK([CSBackupNames(w, CSCarrier1LinkName) isEqualToArray:@[newest]], "delete: manual backup removed on request");

    // Without a usable live link the backup is the only way back.
    chmod(w.links.fileSystemRepresentation, 0755);
    unlink(link1.fileSystemRepresentation);
    CHECK(!CSDeleteBackups(w.links, CSCarrier1LinkName, @[newest]).ok, "delete: refused while the live link is missing");
    CSMakeDirectory(link1);
    CHECK(!CSDeleteBackups(w.links, CSCarrier1LinkName, @[newest]).ok, "delete: refused while the live link is a folder");
    CHECK([CSBackupNames(w, CSCarrier1LinkName) isEqualToArray:@[newest]], "delete: last backup survives");
    rmdir(link1.fileSystemRepresentation);
    CSMakeSymlink(w.cmcc, link1);
    CHECK(CSDeleteBackups(w.links, CSCarrier1LinkName, @[newest]).ok, "delete: last backup can be removed");
    CHECK(CSBackupNames(w, CSCarrier1LinkName).count == 0, "delete: no backups left");

    CHECK(CSPathIsSymlinkTo(link1, w.cmcc), "delete: live link untouched");
    CHECK([NSFileManager.defaultManager fileExistsAtPath:w.original] &&
          [NSFileManager.defaultManager fileExistsAtPath:w.nonPublic], "delete: backup targets untouched");
    CHECK([NSFileManager.defaultManager fileExistsAtPath:regularPath], "delete: non-symlink untouched");
    CHECK([CSBackupNames(w, CSCarrier2LinkName) isEqualToArray:@[slot2]], "delete: slot2 backup untouched");
    CSRemoveWorkspace(w);
}

static void CSTestOverlaySARoamingPatchAndRestore(void)
{
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [NSString stringWithFormat:@"CarrierSwitchTests-overlay-%@", NSUUID.UUID.UUIDString]];
    NSString *links = [root stringByAppendingPathComponent:@"BundleLinks"];
    NSString *prefs = [root stringByAppendingPathComponent:@"Library/Preferences"];
    NSString *overlayDir = [root stringByAppendingPathComponent:@"Overlay"];
    CSMakeDirectory(links);
    CSMakeDirectory(prefs);
    CSMakeDirectory(overlayDir);

    NSString *ovFile = [overlayDir stringByAppendingPathComponent:@"device+carrier+45412+V53+74.0.2.plist"];
    NSString *ovOldVer = [overlayDir stringByAppendingPathComponent:@"device+carrier+45412+V53+73.0.plist"];
    NSString *ovOtherCarrier = [overlayDir stringByAppendingPathComponent:@"device+carrier+46000+V53+74.0.2.plist"];
    NSDictionary *orig = @{
        @"CarrierName": @"CMHK",
        @"SupportsImsCapability": @YES,
        @"IMSConfig": @{ @"Voice": @{ @"EnableVolteByDefault": @YES } },
        @"AllowEDGEEditing": @YES,
    };
    NSData *origData = [NSPropertyListSerialization dataWithPropertyList:orig
                                                                  format:NSPropertyListXMLFormat_v1_0
                                                                 options:0
                                                                   error:nil];
    [origData writeToFile:ovFile atomically:YES];
    [origData writeToFile:ovOldVer atomically:YES];
    NSData *otherData = [NSPropertyListSerialization dataWithPropertyList:@{ @"CarrierName": @"CMCC" }
                                                                   format:NSPropertyListXMLFormat_v1_0
                                                                  options:0
                                                                    error:nil];
    [otherData writeToFile:ovOtherCarrier atomically:YES];
    NSString *carrierLink = [prefs stringByAppendingPathComponent:@"com.apple.carrier_1.plist"];
    CSMakeSymlink(@"../../Overlay/device+carrier+45412+V53+74.0.2.plist", carrierLink);

    CSOverlayStatus *before = CSInspectOverlay(root, 1);
    CHECK(before.overlayReadable, "overlay: readable before patch");
    CHECK(!before.isPatched, "overlay: not patched initially");
    CHECK(!before.hasBackup, "overlay: no backup initially");

    CSOverlayOperationResult *applied = CSApplyOverlaySARoamingWithName(root, 1, YES, @"CMHK 5G");
    CHECK(applied.ok, "overlay: apply succeeds");
    CHECK([applied.status.customCarrierName isEqualToString:@"CMHK 5G"], "overlay: customCarrierName set");
    CHECK(applied.status.isPatched, "overlay: status shows patched");
    CHECK(applied.status.allowSAOnWiFi, "overlay: AllowSAOnWiFiAssociation enabled");
    CHECK(applied.status.show5GSA, "overlay: Show5GStandaloneSwitch enabled");
    CHECK(applied.status.enable5GSAByDefault, "overlay: Enable5GStandaloneByDefault enabled");
    CHECK([applied.status.derPriFileName isEqualToString:CSNonPublicDerPriRelPath], "overlay: DerPriFileName points to NonPublic");
    CHECK([applied.status.derPriFileVersion isEqualToString:CSNonPublicDerPriVersion], "overlay: DerPriFileVersion matches");
    CHECK(applied.status.hasBackup, "overlay: original backup created");
    CHECK(applied.status.overlayDirLocked, "overlay: Overlay directory locked");
    CHECK(applied.status.lockedDirCount == 4 && applied.status.totalDirCount == 4, "overlay: all 4 dirs locked");
    CHECK([applied.status.carrierName isEqualToString:@"CMHK"], "overlay: carrierName read from plist");

    // Verify 4-dir master unlock/lock works without touching the Overlay patch.
    CSOverlayOperationResult *unlocked = CSSetCarrierDirsLocked(root, NO, 1);
    CHECK(unlocked.ok, "overlay: 4-dir unlock succeeds");
    CHECK(!unlocked.status.overlayDirLocked && unlocked.status.lockedDirCount == 0, "overlay: all 4 dirs unlocked");
    CHECK(unlocked.status.isPatched, "overlay: patch remains intact after unlock");

    CSOverlayOperationResult *relocked = CSSetCarrierDirsLocked(root, YES, 1);
    CHECK(relocked.ok, "overlay: 4-dir re-lock succeeds");
    CHECK(relocked.status.overlayDirLocked && relocked.status.lockedDirCount == 4, "overlay: all 4 dirs re-locked");

    // Verify original IMSConfig & CarrierName are preserved intact AND VoNR / SMS-NR were merged.
    NSDictionary *patchedDict = [NSDictionary dictionaryWithContentsOfFile:ovFile];
    CHECK([patchedDict[@"CarrierName"] isEqualToString:@"CMHK"], "overlay: CarrierName preserved");
    CHECK([patchedDict[@"SupportsImsCapability"] boolValue] == YES, "overlay: IMS capability preserved");
    CHECK([patchedDict[@"IMSConfig"][@"Voice"][@"EnableVolteByDefault"] boolValue] == YES, "overlay: VoLTE preserved");
    CHECK([patchedDict[@"SupportsVoNR"] boolValue] == YES, "overlay: SupportsVoNR enabled");
    CHECK([patchedDict[@"ShowVoNRSwitch"] boolValue] == YES, "overlay: ShowVoNRSwitch enabled");
    CHECK([patchedDict[@"IMSConfig"][@"Voice"][@"EnableVoNRByDefault"] boolValue] == YES, "overlay: EnableVoNRByDefault enabled");
    CHECK([patchedDict[@"IMSConfig"][@"SMS"][@"SupportedDomains"][@"NR"] boolValue] == YES, "overlay: SMS over NR enabled");
    CHECK([patchedDict[@"OverrideOperatorName"] isEqualToString:@"CMHK 5G"], "overlay: OverrideOperatorName set");
    CHECK([patchedDict[@"OverrideRoamingOperatorName"] isEqualToString:@"CMHK 5G"], "overlay: OverrideRoamingOperatorName set");
    CHECK([patchedDict[@"SupportedSIMs"] containsObject:@"46000"], "overlay: SupportedSIMs includes 46000 for roaming override");

    // Standalone rename updates only name fields while keeping 5G SA / PRI intact.
    CSOverlayOperationResult *renamed = CSSetOverlayCustomCarrierName(root, 1, @"HK 5GA", YES);
    CHECK(renamed.ok, "overlay: standalone rename succeeds");
    CHECK([renamed.status.customCarrierName isEqualToString:@"HK 5GA"], "overlay: standalone rename reflected in status");
    CHECK(renamed.status.isPatched, "overlay: 5G SA patch remains intact after standalone rename");
    NSDictionary *renamedDict = [NSDictionary dictionaryWithContentsOfFile:ovFile];
    CHECK([renamedDict[@"OverrideRoamingOperatorName"] isEqualToString:@"HK 5GA"], "overlay: standalone OverrideRoamingOperatorName updated");
    CHECK([renamedDict[@"DerPriFileName"] isEqualToString:CSNonPublicDerPriRelPath], "overlay: DerPriFileName untouched by standalone rename");

    // Standalone clear resets only name fields while keeping 5G SA / PRI intact.
    CSOverlayOperationResult *clearedName = CSSetOverlayCustomCarrierName(root, 1, @"", YES);
    CHECK(clearedName.ok, "overlay: standalone name reset succeeds");
    CHECK(clearedName.status.customCarrierName == nil, "overlay: customCarrierName cleared after reset");
    CHECK(clearedName.status.isPatched, "overlay: 5G SA patch remains intact after name reset");

    // Standalone 5G indicator switch (NRPlus -> 5G+, NRCA -> 5GA, reset -> default).
    CSOverlayOperationResult *indPlus = CSSetOverlay5GIndicator(root, 1, @"NRPlus", YES);
    CHECK(indPlus.ok, "overlay: 5G indicator NRPlus succeeds");
    CHECK([indPlus.status.dataIndicator5G isEqualToString:@"NRPlus"], "overlay: dataIndicator5G reads NRPlus");
    CHECK(indPlus.status.isPatched, "overlay: 5G SA patch remains intact after indicator switch");

    CSOverlayOperationResult *indCA = CSSetOverlay5GIndicator(root, 1, @"NRCA", YES);
    CHECK(indCA.ok, "overlay: 5G indicator NRCA succeeds");
    CHECK([indCA.status.dataIndicator5G isEqualToString:@"NRCA"], "overlay: dataIndicator5G reads NRCA");

    CSOverlayOperationResult *indBad = CSSetOverlay5GIndicator(root, 1, @"INVALID", YES);
    CHECK(!indBad.ok, "overlay: invalid 5G indicator rejected");

    CSOverlayOperationResult *indReset = CSSetOverlay5GIndicator(root, 1, @"", YES);
    CHECK(indReset.ok, "overlay: 5G indicator reset succeeds");
    CHECK(indReset.status.dataIndicator5G == nil, "overlay: dataIndicator5G restored to nil");

    // Verify only the active Overlay was modified; older version (73.0) and other PLMN (46000) stay untouched.
    NSData *oldVerAfter = [NSData dataWithContentsOfFile:ovOldVer];
    CHECK([oldVerAfter isEqualToData:origData], "overlay: inactive older version 73.0 untouched");
    NSData *otherAfter = [NSData dataWithContentsOfFile:ovOtherCarrier];
    CHECK([otherAfter isEqualToData:otherData], "overlay: other carrier PLMN untouched");

    // Restore original Overlay and confirm unlock + cleanup.
    CSOverlayOperationResult *restored = CSRestoreOverlayBackup(root, 1);
    CHECK(restored.ok, "overlay: restore succeeds");
    CHECK(!restored.status.isPatched, "overlay: no longer patched after restore");
    CHECK(!restored.status.hasBackup, "overlay: backup removed after restore");
    CHECK(!restored.status.overlayDirLocked, "overlay: Overlay directory unlocked after restore");

    NSData *restoredData = [NSData dataWithContentsOfFile:ovFile];
    CHECK([restoredData isEqualToData:origData], "overlay: restored bytes match original exactly");
    NSData *restoredOldVer = [NSData dataWithContentsOfFile:ovOldVer];
    CHECK([restoredOldVer isEqualToData:origData], "overlay: same-PLMN 73.0 restored to original exactly");

    // Verify Mainland China SIM (46000) keeps native PRI untouched while enabling 5G SA / VoNR.
    NSString *slot2Link = [prefs stringByAppendingPathComponent:@"com.apple.carrier_2.plist"];
    NSDictionary *cnOrig = @{
        @"CarrierName": @"CMCC",
        @"DerPriFileName": @"overrides_V53_V54_V57.der.pri",
        @"DerPriFileVersion": @"6.2.161",
        @"DataIndicatorOverrideForNRMmwave": @"NRCA",
        @"IMSConfig": @{ @"Voice": @{ @"EnableVolteByDefault": @YES } }
    };
    NSData *cnData = [NSPropertyListSerialization dataWithPropertyList:cnOrig format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    [cnData writeToFile:ovOtherCarrier atomically:YES];
    symlink(ovOtherCarrier.fileSystemRepresentation, slot2Link.fileSystemRepresentation);

    CSOverlayOperationResult *cnApplied = CSApplyOverlaySARoaming(root, 2, YES);
    CHECK(cnApplied.ok, "overlay: mainland SIM apply succeeds");
    CHECK(cnApplied.status.isMainlandChinaCarrier, "overlay: slot 2 detected as mainland China carrier");
    CHECK(cnApplied.status.isPatched, "overlay: mainland SIM status shows patched");
    CHECK([cnApplied.status.derPriFileName isEqualToString:@"overrides_V53_V54_V57.der.pri"], "overlay: mainland SIM preserves native DerPriFileName");
    CHECK([cnApplied.status.derPriFileVersion isEqualToString:@"6.2.161"], "overlay: mainland SIM preserves native DerPriFileVersion");
    CHECK([cnApplied.status.dataIndicator5G isEqualToString:@"NRCA"], "overlay: mainland SIM preserves NRCA indicator");

    // Verify dynamic NonPublicNetwork.bundle PRI resolution across Qualcomm hardware generations.
    NSString *mockNpn = [root stringByAppendingPathComponent:@"MockNPN.bundle"];
    [NSFileManager.defaultManager createDirectoryAtPath:mockNpn withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *relOut = nil, *verOut = nil;
    CHECK(!CSResolveNonPublicPriForBundle(mockNpn, ovFile, &relOut, &verOut),
          "overlay: empty NonPublicNetwork.bundle (non-Qualcomm) returns NO");

    [[NSData dataWithBytes:"PRI" length:3] writeToFile:[mockNpn stringByAppendingPathComponent:@"overrides_V50.der.pri"] atomically:YES];
    NSDictionary *v50Plist = @{ @"DerPriFileName": @"overrides_V50.der.pri", @"DerPriFileVersion": @"0.1.140" };
    [[NSPropertyListSerialization dataWithPropertyList:v50Plist format:NSPropertyListXMLFormat_v1_0 options:0 error:nil]
        writeToFile:[mockNpn stringByAppendingPathComponent:@"overrides_V50.plist"] atomically:YES];
    CHECK(CSResolveNonPublicPriForBundle(mockNpn, @"device+carrier+45412+V50+70.0.plist", &relOut, &verOut),
          "overlay: V50 NonPublicNetwork.bundle resolves dynamically");
    CHECK([relOut hasSuffix:@"NonPublicNetwork.bundle/overrides_V50.der.pri"], "overlay: dynamic relPath matches V50");
    CHECK([verOut isEqualToString:@"0.1.140"], "overlay: dynamic version matches V50");
    CHECK(CSIsNonPublicDerPriPath(relOut), "overlay: CSIsNonPublicDerPriPath matches dynamic V50 path");

    // Verify dual-baseband iPhone 18 Pro NonPublicNetwork.bundle (Apple C2 V63/V64s/V68 + Qualcomm V64):
    // V64 must exact-match overrides_V64.der.pri and NEVER collide with V64s!
    NSString *dualNpn = [root stringByAppendingPathComponent:@"DualNPN.bundle"];
    [NSFileManager.defaultManager createDirectoryAtPath:dualNpn withIntermediateDirectories:YES attributes:nil error:nil];
    [[NSData dataWithBytes:"C2PRI" length:5] writeToFile:[dualNpn stringByAppendingPathComponent:@"overrides_V63_V64s_V68.der.pri"] atomically:YES];
    [[NSPropertyListSerialization dataWithPropertyList:@{ @"DerPriFileName": @"overrides_V63_V64s_V68.der.pri", @"DerPriFileVersion": @"0.0.1" }
                                                format:NSPropertyListXMLFormat_v1_0 options:0 error:nil]
        writeToFile:[dualNpn stringByAppendingPathComponent:@"overrides_V63_V64s_V68.plist"] atomically:YES];
    [[NSData dataWithBytes:"QCPRI" length:5] writeToFile:[dualNpn stringByAppendingPathComponent:@"overrides_V64.der.pri"] atomically:YES];
    [[NSPropertyListSerialization dataWithPropertyList:@{ @"DerPriFileName": @"overrides_V64.der.pri", @"DerPriFileVersion": @"6.0.161" }
                                                format:NSPropertyListXMLFormat_v1_0 options:0 error:nil]
        writeToFile:[dualNpn stringByAppendingPathComponent:@"overrides_V64.plist"] atomically:YES];

    CHECK(CSResolveNonPublicPriForBundle(dualNpn, @"device+carrier+45412+V64s+74.0.plist", &relOut, &verOut),
          "overlay: Apple C2 V64s resolves dynamically");
    CHECK([relOut hasSuffix:@"NonPublicNetwork.bundle/overrides_V63_V64s_V68.der.pri"], "overlay: V64s selects Apple C2 PRI");
    CHECK([verOut isEqualToString:@"0.0.1"], "overlay: V64s selects Apple C2 PRI version 0.0.1");

    CHECK(CSResolveNonPublicPriForBundle(dualNpn, @"device+carrier+45412+V63+74.0.plist", &relOut, &verOut),
          "overlay: Apple C2 V63 resolves dynamically");
    CHECK([relOut hasSuffix:@"NonPublicNetwork.bundle/overrides_V63_V64s_V68.der.pri"], "overlay: V63 selects Apple C2 PRI");

    CHECK(CSResolveNonPublicPriForBundle(dualNpn, @"device+carrier+45412+V68+74.0.plist", &relOut, &verOut),
          "overlay: Apple C2 V68 resolves dynamically");
    CHECK([relOut hasSuffix:@"NonPublicNetwork.bundle/overrides_V63_V64s_V68.der.pri"], "overlay: V68 selects Apple C2 PRI");

    CHECK(CSResolveNonPublicPriForBundle(dualNpn, @"device+carrier+45412+V64+74.0.plist", &relOut, &verOut),
          "overlay: Qualcomm V64 resolves dynamically without colliding with V64s");
    CHECK([relOut hasSuffix:@"NonPublicNetwork.bundle/overrides_V64.der.pri"], "overlay: V64 selects Qualcomm PRI");
    CHECK([verOut isEqualToString:@"6.0.161"], "overlay: V64 selects Qualcomm PRI version 6.0.161");

    CHECK(!CSResolveNonPublicPriForBundle(dualNpn, @"device+carrier+45412+V99+74.0.plist", &relOut, &verOut),
          "overlay: unknown hardware token refuses to guess when multiple PRIs coexist");

    // Verify Apple in-house baseband detection (known C1/C1X/C2 tokens + dynamic dyn_cps. probe).
    CHECK(CSIsAppleInHouseBasebandForBundle(dualNpn, @"device+carrier+45412+V59+74.0.plist"),
          "overlay: V59 (16e C1) detected as Apple in-house baseband");
    CHECK(CSIsAppleInHouseBasebandForBundle(dualNpn, @"device+carrier+45412+D23+74.0.plist"),
          "overlay: D23 (17 Air C1X) detected as Apple in-house baseband");
    CHECK(CSIsAppleInHouseBasebandForBundle(dualNpn, @"device+carrier+45412+V64s+74.0.plist"),
          "overlay: V64s (18 Pro C2) detected as Apple in-house baseband");
    CHECK(!CSIsAppleInHouseBasebandForBundle(dualNpn, @"device+carrier+45412+V64+74.0.plist"),
          "overlay: V64 (18 Pro US Qualcomm) NOT detected as Apple in-house baseband");
    CHECK(!CSIsAppleInHouseBasebandForBundle(dualNpn, @"device+carrier+45412+V53+74.0.plist"),
          "overlay: V53 (17 Pro Qualcomm) NOT detected as Apple in-house baseband");

    NSString *futureAppleNpn = [root stringByAppendingPathComponent:@"FutureAppleNPN.bundle"];
    [NSFileManager.defaultManager createDirectoryAtPath:futureAppleNpn withIntermediateDirectories:YES attributes:nil error:nil];
    const char *applePriBytes = "DER...dyn_cps.ps_features.allow_nr_sa_roaming...";
    [[NSData dataWithBytes:applePriBytes length:strlen(applePriBytes)]
        writeToFile:[futureAppleNpn stringByAppendingPathComponent:@"overrides_V77.der.pri"] atomically:YES];
    CHECK(CSIsAppleInHouseBasebandForBundle(futureAppleNpn, @"device+carrier+45412+V77+75.0.plist"),
          "overlay: future Apple C-series PRI with dyn_cps. detected dynamically");

    // Verify CMCC_cn.bundle PRI resolution for Apple in-house basebands (Mainland CMCC 5G-A mode).
    NSString *dualCmcc = [root stringByAppendingPathComponent:@"DualCMCC.bundle"];
    [NSFileManager.defaultManager createDirectoryAtPath:dualCmcc withIntermediateDirectories:YES attributes:nil error:nil];
    [[NSData dataWithBytes:"C2CMCC" length:6] writeToFile:[dualCmcc stringByAppendingPathComponent:@"overrides_V63_V64s_V68.der.pri"] atomically:YES];
    [[NSPropertyListSerialization dataWithPropertyList:@{ @"DerPriFileName": @"overrides_V63_V64s_V68.der.pri", @"DerPriFileVersion": @"2.2.1" }
                                                format:NSPropertyListXMLFormat_v1_0 options:0 error:nil]
        writeToFile:[dualCmcc stringByAppendingPathComponent:@"overrides_V63_V64s_V68.plist"] atomically:YES];
    [[NSData dataWithBytes:"QCCMCC" length:6] writeToFile:[dualCmcc stringByAppendingPathComponent:@"overrides_V64.der.pri"] atomically:YES];
    [[NSPropertyListSerialization dataWithPropertyList:@{ @"DerPriFileName": @"overrides_V64.der.pri", @"DerPriFileVersion": @"6.2.161" }
                                                format:NSPropertyListXMLFormat_v1_0 options:0 error:nil]
        writeToFile:[dualCmcc stringByAppendingPathComponent:@"overrides_V64.plist"] atomically:YES];

    CHECK(CSResolveCMCCPriForBundle(dualCmcc, @"device+carrier+45412+V64s+74.0.plist", &relOut, &verOut),
          "overlay: CMCC_cn PRI resolves for Apple C2 V64s");
    CHECK([relOut hasSuffix:@"CMCC_cn.bundle/overrides_V63_V64s_V68.der.pri"], "overlay: CMCC_cn relPath matches C2 PRI");
    CHECK([verOut isEqualToString:@"2.2.1"], "overlay: CMCC_cn version matches 2.2.1");
    CHECK(CSIsCMCCDerPriPath(relOut), "overlay: CSIsCMCCDerPriPath recognizes CMCC_cn PRI path");
    CHECK(!CSIsNonPublicDerPriPath(relOut), "overlay: CMCC_cn PRI path is distinct from NonPublic PRI path");
    CHECK(!CSResolveCMCCPriForBundle(dualCmcc, @"device+carrier+45412+V99+74.0.plist", &relOut, &verOut),
          "overlay: CMCC_cn refuses to guess for unknown hardware token when multiple PRIs coexist");
    NSString *missingDir = [root stringByAppendingPathComponent:@"SandboxBlockedSystemBundle"];
    // Sandboxed iOS builds cannot list /System/Library/Carrier Bundles/iPhone/*; verify exact hardware-token fallback!
    CHECK(CSResolveCMCCPriForBundle(missingDir, @"device+carrier+45412+V63+74.0.plist", &relOut, &verOut),
          "overlay: sandbox fallback resolves CMCC_cn PRI for HK 18 Pro V63");
    CHECK([relOut hasSuffix:@"CMCC_cn.bundle/overrides_V63_V64s_V68.der.pri"], "overlay: sandbox V63 CMCC_cn relPath");
    CHECK([verOut isEqualToString:@"0.2.1"], "overlay: sandbox V63 CMCC_cn version 0.2.1");

    CHECK(CSResolveNonPublicPriForBundle(missingDir, @"device+carrier+45412+V63+74.0.plist", &relOut, &verOut),
          "overlay: sandbox fallback resolves NonPublic PRI for HK 18 Pro V63");
    CHECK([relOut hasSuffix:@"NonPublicNetwork.bundle/overrides_V63_V64s_V68.der.pri"], "overlay: sandbox V63 NonPublic relPath");
    CHECK([verOut isEqualToString:@"0.0.1"], "overlay: sandbox V63 NonPublic version 0.0.1");

    CHECK(CSResolveNonPublicPriForBundle(missingDir, @"device+carrier+45412+V64+74.0.plist", &relOut, &verOut),
          "overlay: sandbox fallback resolves NonPublic PRI for US 18 Pro V64");
    CHECK([relOut hasSuffix:@"NonPublicNetwork.bundle/overrides_V64.der.pri"], "overlay: sandbox V64 NonPublic relPath");
    CHECK([verOut isEqualToString:@"6.0.161"], "overlay: sandbox V64 NonPublic version 6.0.161");

    CHECK(CSResolveCMCCPriForBundle(missingDir, @"device+carrier+45412+D23+74.0.plist", &relOut, &verOut),
          "overlay: sandbox fallback resolves CMCC_cn PRI for 17 Air D23");
    CHECK([relOut hasSuffix:@"CMCC_cn.bundle/overrides_D23.der.pri"], "overlay: sandbox D23 CMCC_cn relPath");

    CHECK(CSResolveCMCCPriForBundle(missingDir, @"device+carrier+45412+V59+74.0.plist", &relOut, &verOut),
          "overlay: sandbox fallback resolves CMCC_cn PRI for 16e V59");
    CHECK([relOut hasSuffix:@"CMCC_cn.bundle/overrides_V59.der.pri"], "overlay: sandbox V59 CMCC_cn relPath");
    CHECK([verOut isEqualToString:@"2.2.1"], "overlay: sandbox V59 CMCC_cn version 2.2.1");

    CHECK(!CSResolveCMCCPriForBundle(missingDir, @"device+carrier+45412+V99+74.0.plist", &relOut, &verOut),
          "overlay: sandbox CMCC_cn returns NO for unknown hardware token without overlay file");
    CHECK(!CSResolveNonPublicPriForBundle(missingDir, @"device+carrier+45412+V99+74.0.plist", &relOut, &verOut),
          "overlay: sandbox NonPublic also blocks unknown hardware token instead of guessing V53");

    // Verify firmware-verified sandbox lookup for iPhone 14 / 15 / 16 series.
    CHECK(CSResolveNonPublicPriForBundle(missingDir, @"device+carrier+45412+D93+74.0.plist", &relOut, &verOut),
          "overlay: sandbox fallback resolves NonPublic PRI for 16 Pro D93");
    CHECK([relOut hasSuffix:@"NonPublicNetwork.bundle/overrides_D93_D94_D47_D48.der.pri"], "overlay: sandbox D93 relPath");
    CHECK([verOut isEqualToString:@"0.1.163"], "overlay: sandbox D93 version 0.1.163");

    CHECK(CSResolveNonPublicPriForBundle(missingDir, @"device+carrier+45412+D83+74.0.plist", &relOut, &verOut),
          "overlay: sandbox fallback resolves NonPublic PRI for 15 Pro D83");
    CHECK([relOut hasSuffix:@"NonPublicNetwork.bundle/overrides_D83_D84_D37_D38.der.pri"], "overlay: sandbox D83 relPath");
    CHECK([verOut isEqualToString:@"0.1.166"], "overlay: sandbox D83 version 0.1.166");

    CHECK(CSResolveNonPublicPriForBundle(missingDir, @"device+carrier+45412+D73+74.0.plist", &relOut, &verOut),
          "overlay: sandbox fallback resolves NonPublic PRI for 14 Pro D73");
    CHECK([relOut hasSuffix:@"NonPublicNetwork.bundle/overrides_D73_D74_D27_D28.der.pri"], "overlay: sandbox D73 relPath");
    CHECK([verOut isEqualToString:@"0.1.165"], "overlay: sandbox D73 version 0.1.165");

    // Verify secondary sandbox fallback: deriving DerPriFileName basename from the device's own Overlay plist for unknown future token.
    NSString *x99Ov = [root stringByAppendingPathComponent:@"device+carrier+45412+X99+74.0.plist"];
    [[NSPropertyListSerialization dataWithPropertyList:@{ @"DerPriFileName": @"overrides_X98_X99.der.pri", @"DerPriFileVersion": @"7.0.1" }
                                                format:NSPropertyListXMLFormat_v1_0 options:0 error:nil]
        writeToFile:x99Ov atomically:YES];
    CHECK(CSResolveNonPublicPriForBundle(missingDir, x99Ov, &relOut, &verOut),
          "overlay: sandbox fallback derives NonPublic PRI basename from Overlay plist for future token X99");
    CHECK([relOut hasSuffix:@"NonPublicNetwork.bundle/overrides_X98_X99.der.pri"], "overlay: derived X99 relPath matches");

    [NSFileManager.defaultManager removeItemAtPath:root error:nil];
}

int main(void)
{
    @autoreleasepool {
        CSTestInspectAndLockedSwitch();
        CSTestSwitchWithoutLock();
        CSTestMissingTargetLeavesLinkUntouched();
        CSTestExistingBackupNameIsNotReplaced();
        CSTestNonSymlinkLinkIsNotTouched();
        CSTestMultipleSwitchesAndOriginalBackup();
        CSTestManualBackupAndErrors();
        CSTestDirectoryReadOnlyFailureRestoresMode();
        CSTestSecondSlotIsIndependent();
        CSTestCandidateResolutionAndLinkValidation();
        CSTestUnverifiableTargetAllowsSwitch();
        CSTestManualLockToggle();
        CSTestOnlyNewestAutomaticBackupIsKept();
        CSTestDeleteBackups();
        CSTestOverlaySARoamingPatchAndRestore();
    }
    if (failures) {
        fprintf(stderr, "\n%d of %d checks failed\n", failures, checks);
        return 1;
    }
    printf("PASS: %d checks\n", checks);
    return 0;
}
