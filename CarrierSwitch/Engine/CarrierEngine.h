#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const CSCarrierBundlesRootPath;
FOUNDATION_EXPORT NSString * const CSCarrierBundleLinksPath;
FOUNDATION_EXPORT NSString * const CSCarrier1LinkName;
FOUNDATION_EXPORT NSString * const CSCarrier2LinkName;
FOUNDATION_EXPORT NSString * const CSCMCCBundlePath;
FOUNDATION_EXPORT NSString * const CSCMCCNamedBundlePath;
FOUNDATION_EXPORT NSString * const CSCMHKBundlePath;
FOUNDATION_EXPORT NSString * const CSCMHKNamedBundlePath;
FOUNDATION_EXPORT NSString * const CSNonPublicBundlePath;
FOUNDATION_EXPORT NSString * const CSNonPublicDerPriRelPath;
FOUNDATION_EXPORT NSString * const CSNonPublicDerPriVersion;

/// PRI source for non-mainland roaming SIMs when patching Overlay.
typedef NS_ENUM(NSInteger, CSPriSource) {
    /// Default: NonPublicNetwork.bundle (universal 5G SA roaming for Qualcomm & Apple C-series).
    CSPriSourceNonPublic = 0,
    /// Apple in-house baseband (C1/C1X/C2) only: CMCC_cn.bundle (Mainland CMCC 5G-A tuning + feat_ehplmn_cmcc).
    CSPriSourceCMCC NS_SWIFT_NAME(cmcc) = 1,
};

/// Returns YES if derPriFileName points to any NonPublicNetwork.bundle *.der.pri file.
FOUNDATION_EXPORT BOOL CSIsNonPublicDerPriPath(NSString *_Nullable derPriFileName);

/// Returns YES if derPriFileName points to any CMCC_cn.bundle *.der.pri file.
FOUNDATION_EXPORT BOOL CSIsCMCCDerPriPath(NSString *_Nullable derPriFileName);

/// Returns YES if the device's overlayPath / NonPublicNetwork.bundle corresponds to an
/// Apple in-house baseband (C1/C1X/C2: V59, D23, V63, V64s, V68, or a resolved .der.pri
/// containing Apple's dyn_cps.* configuration schema).
FOUNDATION_EXPORT BOOL CSIsAppleInHouseBasebandForBundle(NSString *nonPublicBundleDir,
                                                         NSString *_Nullable overlayPath);

/// Dynamically resolves the device's NonPublicNetwork.bundle *.der.pri relative path and version
/// (exact-token matching optional overlayPath hardware token like "V53", "V64", or "V64s" when multiple exist).
/// Supports both Qualcomm and Apple in-house (C1/C1X/C2) basebands that ship a matching .der.pri.
/// Returns NO when NonPublicNetwork.bundle exists on-device without a matching .der.pri.
FOUNDATION_EXPORT BOOL CSResolveNonPublicPriForBundle(NSString *nonPublicBundleDir,
                                                      NSString *_Nullable overlayPath,
                                                      NSString *_Nullable *_Nullable relPathOut,
                                                      NSString *_Nullable *_Nullable versionOut);

/// Dynamically resolves the device's CMCC_cn.bundle *.der.pri relative path and version
/// using exact hardware-token matching. Used for Apple in-house baseband Mainland CMCC 5G-A mode.
FOUNDATION_EXPORT BOOL CSResolveCMCCPriForBundle(NSString *cmccBundleDir,
                                                 NSString *_Nullable overlayPath,
                                                 NSString *_Nullable *_Nullable relPathOut,
                                                 NSString *_Nullable *_Nullable versionOut);

typedef NS_ENUM(NSInteger, CSLinkKind) {
    CSLinkKindMissing = 0,
    CSLinkKindSymbolicLink,
    CSLinkKindDirectory,
    CSLinkKindRegularFile,
    CSLinkKindOther,
};

@interface CSBackupItem : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *target;
/// YES for names this app generates, NO for backups made by hand.
@property (nonatomic, assign) BOOL automatic;
/// When the link got its backup name (the inode change time).
@property (nonatomic, assign) time_t savedAt;
@end

@interface CSWorkspaceStatus : NSObject
@property (nonatomic, copy) NSString *directoryPath;
@property (nonatomic, assign) BOOL directoryExists;
@property (nonatomic, assign) BOOL directoryReadable;
@property (nonatomic, assign) BOOL accessReady;
@property (nonatomic, copy, nullable) NSString *accessError;
@property (nonatomic, copy) NSString *directoryModeString;
@property (nonatomic, assign) unsigned int directoryMode;
@property (nonatomic, assign) CSLinkKind linkKind;
@property (nonatomic, copy, nullable) NSString *linkTarget;
@property (nonatomic, assign) BOOL linkTargetExists;
@property (nonatomic, assign) BOOL linkTargetIsDirectory;
/// This slot's backup symlinks, newest first.
@property (nonatomic, copy) NSArray<CSBackupItem *> *backups;
@property (nonatomic, copy) NSString *hotdogStatus;
@property (nonatomic, assign) NSInteger hotdogCarrierState;
@property (nonatomic, assign) BOOL worseQueryAvailable;
@property (nonatomic, copy, nullable) NSString *appGroupIdentifier;
@property (nonatomic, copy) NSString *linkName;
@end

@interface CSOperationResult : NSObject
@property (nonatomic, assign) BOOL ok;
@property (nonatomic, copy) NSString *message;
@property (nonatomic, strong, nullable) CSWorkspaceStatus *status;
@property (nonatomic, copy, nullable) NSString *backupName;
@property (nonatomic, copy, nullable) NSString *previousTarget;
@property (nonatomic, copy, nullable) NSString *resultingTarget;
@property (nonatomic, assign) unsigned int directoryModeBefore;
@property (nonatomic, assign) unsigned int directoryModeAfter;
@property (nonatomic, assign) BOOL lockedAfter;
@property (nonatomic, assign) BOOL rollbackAttempted;
@property (nonatomic, assign) BOOL rollbackSucceeded;
@property (nonatomic, copy, nullable) NSString *savedCurrentAs;
@property (nonatomic, copy) NSArray<NSString *> *warnings;
@end

/// Reads one slot's live state (Carrier1Bundle.bundle or Carrier2Bundle.bundle)
/// without changing anything.
FOUNDATION_EXPORT CSWorkspaceStatus *CSInspectWorkspace(NSString *directoryPath,
                                                        NSString *linkName);

/// Backs up linkName, creates a symlink to target, verifies it, and optionally
/// removes every write bit from the BundleLinks directory. After a verified
/// switch only the newest automatic backup of this slot is kept.
FOUNDATION_EXPORT CSOperationResult *CSSwitchLink(NSString *directoryPath,
                                                   NSString *linkName,
                                                   NSString *target,
                                                   NSString *backupName,
                                                   BOOL lockDirectory);

/// Resolves the first existing candidate (numeric and named bundle layouts
/// vary between iOS releases) and switches to it.
FOUNDATION_EXPORT NSString *_Nullable CSTargetPathFromCandidates(NSArray<NSString *> *candidates);
FOUNDATION_EXPORT CSOperationResult *CSSwitchLinkToCandidates(NSString *directoryPath,
                                                               NSString *linkName,
                                                               NSArray<NSString *> *targetCandidates,
                                                               NSString *backupName,
                                                               BOOL lockDirectory);

/// Locks/unlocks just the BundleLinks directory (0555 / owner-writable).
FOUNDATION_EXPORT CSOperationResult *CSSetBundleLinksLocked(NSString *directoryPath,
                                                           BOOL locked,
                                                           NSString *linkName);

/// Restores one of the backup symlinks found by CSInspectWorkspace. The
/// currently active link is kept under a generated name and becomes the slot's
/// only automatic backup. Hand-made backups are never removed. The directory mode
/// is restored to restoreDirectoryMode after the operation.
FOUNDATION_EXPORT CSOperationResult *CSRestoreBackup(NSString *directoryPath,
                                                     NSString *linkName,
                                                     NSString *backupName,
                                                     unsigned int restoreDirectoryMode);

/// Deletes the named backup symlinks of one slot, automatic or hand-made. The
/// carrier bundles they point to are never touched. Nothing is deleted when a
/// name is not a listed backup, or when the live link is missing or not a
/// symlink, because a backup is then the only way back. A locked directory is
/// unlocked for the deletion and gets its mode back afterwards.
FOUNDATION_EXPORT CSOperationResult *CSDeleteBackups(NSString *directoryPath,
                                                     NSString *linkName,
                                                     NSArray<NSString *> *backupNames);

/// Human-readable description of a carrier path, used by the UI.
FOUNDATION_EXPORT NSString *CSDisplayNameForTarget(NSString *_Nullable target);

/// Asks the private CoreTelephony subscription API for the SIM slot currently
/// providing cellular data. Keys: slot (1/2, or 0 when unknown), source, detail.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *CSDetectActiveDataSlot(void);

#pragma mark - Overlay 5G SA Roaming Patch

@interface CSOverlayStatus : NSObject
@property (nonatomic, assign) NSInteger slot;
@property (nonatomic, copy, nullable) NSString *carrierName;
@property (nonatomic, copy, nullable) NSString *overlayPath;
@property (nonatomic, assign) BOOL overlayExists;
@property (nonatomic, assign) BOOL overlayReadable;
@property (nonatomic, assign) BOOL hasBackup;
@property (nonatomic, assign) BOOL isPatched;
@property (nonatomic, assign) BOOL isMainlandChinaCarrier;
@property (nonatomic, assign) BOOL isAppleInHouseBaseband;
@property (nonatomic, assign) BOOL allowSAOnWiFi;
@property (nonatomic, assign) BOOL show5GSA;
@property (nonatomic, assign) BOOL enable5GSAByDefault;
@property (nonatomic, assign) BOOL supportsVoNR;
@property (nonatomic, assign) BOOL smsOverNR;
@property (nonatomic, copy, nullable) NSString *derPriFileName;
@property (nonatomic, copy, nullable) NSString *derPriFileVersion;
@property (nonatomic, copy, nullable) NSString *customCarrierName;
@property (nonatomic, copy, nullable) NSString *statusBarCarrierName;
@property (nonatomic, copy, nullable) NSString *dataIndicator5G;
@property (nonatomic, assign) BOOL overlayDirLocked;
@property (nonatomic, assign) NSInteger lockedDirCount;
@property (nonatomic, assign) NSInteger totalDirCount;
@property (nonatomic, copy, nullable) NSString *errorMessage;
@end

@interface CSOverlayOperationResult : NSObject
@property (nonatomic, assign) BOOL ok;
@property (nonatomic, copy) NSString *message;
@property (nonatomic, strong, nullable) CSOverlayStatus *status;
@property (nonatomic, copy) NSArray<NSString *> *warnings;
@end

/// Inspects the active Overlay plist for a SIM slot (1 or 2) under carrierBundlesRoot.
FOUNDATION_EXPORT CSOverlayStatus *CSInspectOverlay(NSString *carrierBundlesRoot, NSInteger slot);

/// Backs up the slot's active Overlay plist (keeping all existing carrier IMS/VoLTE/APN
/// keys intact) and injects AllowSAOnWiFiAssociation, 5G SA switches, VoNR/SMS-NR, and
/// the official NonPublicNetwork .der.pri relative path for 5G SA roaming (Qualcomm & Apple C-series).
FOUNDATION_EXPORT CSOverlayOperationResult *CSApplyOverlaySARoaming(NSString *carrierBundlesRoot,
                                                                    NSInteger slot,
                                                                    BOOL lockDirectories);

FOUNDATION_EXPORT CSOverlayOperationResult *CSApplyOverlaySARoamingWithName(NSString *carrierBundlesRoot,
                                                                            NSInteger slot,
                                                                            BOOL lockDirectories,
                                                                            NSString *_Nullable customCarrierName);

FOUNDATION_EXPORT CSOverlayOperationResult *CSApplyOverlaySARoamingWithOptions(NSString *carrierBundlesRoot,
                                                                               NSInteger slot,
                                                                               BOOL lockDirectories,
                                                                               NSString *_Nullable customCarrierName,
                                                                               CSPriSource priSource);

/// Updates ONLY the status bar / roaming operator name fields in the slot's
/// active Overlay plist without touching 5G SA, VoNR, or NonPublic PRI.
/// Pass nil or empty string to reset only those name fields back to original.
FOUNDATION_EXPORT CSOverlayOperationResult *CSSetOverlayCustomCarrierName(NSString *carrierBundlesRoot,
                                                                          NSInteger slot,
                                                                          NSString *_Nullable customCarrierName,
                                                                          BOOL lockDirectories);

/// Updates ONLY DataIndicatorOverrideForNRMmwave ("NRPlus" -> 5G+, "NRCA" -> 5GA,
/// "NRUC" -> 5G UC, "NRUWB" -> 5G UW, or nil/empty to restore original/default).
FOUNDATION_EXPORT CSOverlayOperationResult *CSSetOverlay5GIndicator(NSString *carrierBundlesRoot,
                                                                    NSInteger slot,
                                                                    NSString *_Nullable indicator,
                                                                    BOOL lockDirectories);

/// Unlocks Overlay/Carrier Bundles directories and restores the original backed-up Overlay plist.
FOUNDATION_EXPORT CSOverlayOperationResult *CSRestoreOverlayBackup(NSString *carrierBundlesRoot,
                                                                   NSInteger slot);

/// Locks (0555 + uchg) or unlocks (clear uchg + 0755) all 4 carrier bundle directories together
/// so the user can toggle eSIMs freely without deleting their Overlay patch.
FOUNDATION_EXPORT CSOverlayOperationResult *CSSetCarrierDirsLocked(NSString *carrierBundlesRoot,
                                                                   BOOL locked,
                                                                   NSInteger slot);

NS_ASSUME_NONNULL_END
