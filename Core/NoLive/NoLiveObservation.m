// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 NoLive Contributors (syscl)
// Derived from NoLive v26.12.21, src/macos_bridge.m, commit ca2f13d24f8c259d469856ec197e29fd7da56e51.
// Modified by MacZhang on 2026-12-19 and 2026-12-22 for ByePill. Read-only observations,
// zero-permission menu-extra recreation signal, headless IOKit power/display delivery
// and lightweight same-UID helper process discovery. See NOTICE and CREDITS.txt.

#import "NoLiveObservation.h"
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/IOMessage.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#include <libproc.h>
#include <math.h>
#include <notify.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <unistd.h>

extern int sandbox_check(pid_t pid, const char *operation, int type, ...);

static const int kBPSandboxFilterPath = 1;
static const int kBPSandboxCheckNoReport = 0x40000000;

static CFStringRef const kAXVisualSupportBundleID =
    CFSTR("com.apple.accessibility.AXVisualSupportAgent");
static CFStringRef const kStatusItemVisibleCCKey =
    CFSTR("NSStatusItem VisibleCC Item-0");

static NSString *ax_anyhost_plist_path(void) {
    static NSString *cached = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cached = [NSHomeDirectory()
            stringByAppendingPathComponent:
                @"Library/Preferences/com.apple.accessibility.AXVisualSupportAgent.plist"];
    });
    return cached;
}

static BOOL ax_anyhost_permitted(const char *operation) {
    NSString *plistPath = ax_anyhost_plist_path();
    int flags = kBPSandboxFilterPath | kBPSandboxCheckNoReport;
    struct stat st;
    const char *target = (stat(plistPath.fileSystemRepresentation, &st) == 0)
        ? plistPath.fileSystemRepresentation
        : plistPath.stringByDeletingLastPathComponent.fileSystemRepresentation;
    return target && sandbox_check(getpid(), operation, flags, target) == 0;
}

BOOL BPMenuExtraRecreatedSignal(void) {
    if (!ax_anyhost_permitted("file-read-data")) return NO;
    CFPreferencesSynchronize(
        kAXVisualSupportBundleID, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPropertyListRef val = CFPreferencesCopyValue(
        kStatusItemVisibleCCKey,
        kAXVisualSupportBundleID,
        kCFPreferencesCurrentUser,
        kCFPreferencesAnyHost);
    if (!val) return NO;
    BOOL isTrue = (CFGetTypeID(val) == CFBooleanGetTypeID()) &&
                  CFBooleanGetValue((CFBooleanRef)val);
    CFRelease(val);
    return isTrue;
}

BOOL BPMenuExtraNeedsArming(void) {
    CFPreferencesSynchronize(
        kAXVisualSupportBundleID, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost);
    CFPropertyListRef val = CFPreferencesCopyValue(
        kStatusItemVisibleCCKey,
        kAXVisualSupportBundleID,
        kCFPreferencesCurrentUser,
        kCFPreferencesCurrentHost);
    if (!val) return YES;
    BOOL armedFalse = (CFGetTypeID(val) == CFBooleanGetTypeID()) &&
                      !CFBooleanGetValue((CFBooleanRef)val);
    CFRelease(val);
    return !armedFalse;
}

BOOL BPResetMenuExtraRecreatedSignal(BOOL clearKeys) {
    CFPropertyListRef val = clearKeys ? NULL : kCFBooleanFalse;
    CFPreferencesSetValue(
        kStatusItemVisibleCCKey,
        val,
        kAXVisualSupportBundleID,
        kCFPreferencesCurrentUser,
        kCFPreferencesCurrentHost);
    CFPreferencesSynchronize(
        kAXVisualSupportBundleID,
        kCFPreferencesCurrentUser,
        kCFPreferencesCurrentHost);

    if (!ax_anyhost_permitted("file-write-data")) {
        return NO;
    }
    CFPreferencesSetValue(
        kStatusItemVisibleCCKey,
        val,
        kAXVisualSupportBundleID,
        kCFPreferencesCurrentUser,
        kCFPreferencesAnyHost);
    return CFPreferencesSynchronize(
               kAXVisualSupportBundleID,
               kCFPreferencesCurrentUser,
               kCFPreferencesAnyHost)
        ? YES
        : NO;
}

BOOL BPDisplayIsLocked(void) {
    NSDictionary *session = CFBridgingRelease(CGSessionCopyCurrentDictionary());
    if (![session isKindOfClass:[NSDictionary class]]) return NO;
    id locked = session[@"CGSSessionScreenIsLocked"];
    if ([locked isKindOfClass:[NSNumber class]] && ((NSNumber *)locked).boolValue) {
        return YES;
    }
    id onConsole = session[@"kCGSSessionOnConsoleKey"];
    if ([onConsole isKindOfClass:[NSNumber class]] && !((NSNumber *)onConsole).boolValue) {
        return YES;
    }
    return NO;
}

BPMenuObservation BPClassifyOtherMenuRole(NSString *role, BOOL systemBar) {
    if ([role isEqualToString:NSAccessibilityMenuBarItemRole] ||
        [role isEqualToString:NSAccessibilityMenuBarRole] ||
        (systemBar && [role isEqualToString:NSAccessibilityWindowRole])) {
        return BPMenuObservationNotDetected;
    }
    return BPMenuObservationUnverified;
}

static BOOL pid_matches_bundle_path(pid_t pid, NSString *suffix) {
    char pathBuf[PROC_PIDPATHINFO_MAXSIZE] = {0};
    if (proc_pidpath(pid, pathBuf, sizeof(pathBuf)) <= 0) return NO;
    NSString *path = [NSString stringWithUTF8String:pathBuf];
    return path != nil && [path hasSuffix:suffix];
}

// A different window can occlude the icon. Read only its role, never its text.
static BPMenuObservation classify_other_hit(AXUIElementRef hit, pid_t pid) {
    CFTypeRef value = NULL;
    AXUIElementSetMessagingTimeout(hit, 0.2f);
    AXError error = AXUIElementCopyAttributeValue(hit, kAXRoleAttribute, &value);
    id role = CFBridgingRelease(value);
    if (error != kAXErrorSuccess || ![role isKindOfClass:NSString.class]) {
        return BPMenuObservationUnverified;
    }
    BOOL isSystemBar = pid_matches_bundle_path(pid, @"/MenuBarAgent.app/Contents/MacOS/MenuBarAgent") ||
                       pid_matches_bundle_path(pid, @"/System/Library/CoreServices/MenuBarAgent");
    if (!isSystemBar && NSApp != nil) {
        NSString *owner = [NSRunningApplication runningApplicationWithProcessIdentifier:pid].bundleIdentifier;
        isSystemBar = [owner isEqualToString:@"com.apple.MenuBarAgent"];
    }
    return BPClassifyOtherMenuRole(role, isSystemBar);
}

static pid_t find_single_user_process_by_suffix(NSString *suffix) {
    int byteCount = proc_listpids(PROC_ALL_PIDS, 0, NULL, 0);
    if (byteCount <= 0) return 0;
    size_t cap = (size_t)byteCount / sizeof(pid_t) + 16;
    pid_t *pids = (pid_t *)calloc(cap, sizeof(pid_t));
    if (!pids) return 0;
    int actual = proc_listpids(PROC_ALL_PIDS, 0, pids, (int)(cap * sizeof(pid_t)));
    uid_t uid = getuid();
    pid_t found = 0;
    int matches = 0;
    int count = actual > 0 ? (int)((size_t)actual / sizeof(pid_t)) : 0;
    for (int i = 0; i < count; ++i) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;
        struct proc_bsdinfo info;
        if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != (int)sizeof(info)) continue;
        if (info.pbi_uid != uid || info.pbi_status == SZOMB) continue;
        if (pid_matches_bundle_path(pid, suffix)) {
            found = pid;
            matches += 1;
        }
    }
    free(pids);
    return matches == 1 ? found : 0;
}

/// Optional check used silently only when the user already granted Protection Override.
BPMenuObservation BPReadMenuIcon(void) {
    if (!AXIsProcessTrusted()) return BPMenuObservationUnverified;
    pid_t axPID = 0;
    NSRunningApplication *axApp = nil;
    if (NSApp != nil) {
        NSArray<NSRunningApplication *> *agents =
            [NSRunningApplication runningApplicationsWithBundleIdentifier:(__bridge NSString *)kAXVisualSupportBundleID];
        if (agents.count != 1 || agents.firstObject.terminated) return BPMenuObservationUnverified;
        axApp = agents.firstObject;
        axPID = axApp.processIdentifier;
    } else {
        axPID = find_single_user_process_by_suffix(
            @"/AXVisualSupportAgent.app/Contents/MacOS/AXVisualSupportAgent");
        if (axPID <= 0) return BPMenuObservationUnverified;
    }

    AXUIElementRef appEl = AXUIElementCreateApplication(axPID);
    if (!appEl) return BPMenuObservationUnverified;
    AXUIElementSetMessagingTimeout(appEl, 0.2f);

    CFTypeRef extrasVal = NULL;
    if (AXUIElementCopyAttributeValue(appEl, CFSTR("AXExtrasMenuBar"), &extrasVal) != kAXErrorSuccess ||
        !extrasVal || CFGetTypeID(extrasVal) != AXUIElementGetTypeID()) {
        if (extrasVal) CFRelease(extrasVal);
        CFRelease(appEl);
        return BPMenuObservationUnverified;
    }

    AXUIElementSetMessagingTimeout((AXUIElementRef)extrasVal, 0.2f);
    CFTypeRef childrenVal = NULL;
    AXError err = AXUIElementCopyAttributeValue(
        (AXUIElementRef)extrasVal, kAXChildrenAttribute, &childrenVal);
    CFRelease(extrasVal);
    CFRelease(appEl);
    if (err != kAXErrorSuccess || !childrenVal) {
        if (childrenVal) CFRelease(childrenVal);
        return BPMenuObservationUnverified;
    }

    NSArray *children = CFBridgingRelease(childrenVal);
    if (![children isKindOfClass:[NSArray class]]) return BPMenuObservationUnverified;
    BOOL terminated = axApp ? axApp.terminated : (kill(axPID, 0) != 0);
    if (children.count == 0) return terminated ? BPMenuObservationUnverified : BPMenuObservationNotDetected;
    if (children.count > 8) return BPMenuObservationUnverified;

    AXUIElementRef systemWide = AXUIElementCreateSystemWide();
    if (!systemWide) return BPMenuObservationUnverified;
    AXUIElementSetMessagingTimeout(systemWide, 0.2f);

    BPMenuObservation result = BPMenuObservationNotDetected;
    for (id child in children) {
        if (CFGetTypeID((__bridge CFTypeRef)child) != AXUIElementGetTypeID()) {
            result = BPMenuObservationUnverified;
            continue;
        }
        BPMenuObservation sample = BPMenuObservationUnverified;
        AXUIElementRef childEl = (__bridge AXUIElementRef)child;
        AXUIElementSetMessagingTimeout(childEl, 0.2f);
        CFTypeRef posVal = NULL;
        CFTypeRef sizeVal = NULL;
        if (AXUIElementCopyAttributeValue(childEl, kAXPositionAttribute, &posVal) == kAXErrorSuccess &&
            AXUIElementCopyAttributeValue(childEl, kAXSizeAttribute, &sizeVal) == kAXErrorSuccess &&
            posVal && sizeVal &&
            CFGetTypeID(posVal) == AXValueGetTypeID() &&
            CFGetTypeID(sizeVal) == AXValueGetTypeID()) {
            CGPoint pt = CGPointZero;
            CGSize sz = CGSizeZero;
            if (AXValueGetValue((AXValueRef)posVal, kAXValueTypeCGPoint, &pt) &&
                AXValueGetValue((AXValueRef)sizeVal, kAXValueTypeCGSize, &sz) &&
                sz.width > 4.0 && sz.height > 4.0) {
                AXUIElementRef hitEl = NULL;
                CGPoint center = CGPointMake(pt.x + sz.width * 0.5, pt.y + sz.height * 0.5);
                uint32_t count = 0;
                if (isfinite(center.x) && isfinite(center.y) &&
                    CGGetDisplaysWithPoint(center, 0, NULL, &count) == kCGErrorSuccess && count > 0 &&
                    AXUIElementCopyElementAtPosition(
                        systemWide,
                        (float)(pt.x + sz.width * 0.5),
                        (float)(pt.y + sz.height * 0.5),
                        &hitEl) == kAXErrorSuccess && hitEl) {
                    pid_t hitPID = 0;
                    if (AXUIElementGetPid(hitEl, &hitPID) == kAXErrorSuccess && hitPID > 0) {
                        sample = hitPID == axPID ? BPMenuObservationVisible : classify_other_hit(hitEl, hitPID);
                    }
                }
                if (hitEl) CFRelease(hitEl);
            }
        }
        if (posVal) CFRelease(posVal);
        if (sizeVal) CFRelease(sizeVal);
        if (sample == BPMenuObservationVisible) {
            result = sample;
            break;
        }
        if (sample == BPMenuObservationUnverified) result = sample;
    }

    CFRelease(systemWide);
    BOOL stillDead = axApp ? axApp.terminated : (kill(axPID, 0) != 0);
    return stillDead ? BPMenuObservationUnverified : result;
}

// MARK: - Lightweight Same-UID Process Discovery

@implementation BPMonitorProcess
- (instancetype)initWithPID:(pid_t)pid
                   launched:(nullable NSDate *)launched
              executableURL:(nullable NSURL *)executableURL
                  bundleURL:(nullable NSURL *)bundleURL {
    if (!(self = [super init])) return nil;
    _processIdentifier = pid;
    _launchDate = launched;
    _executableURL = executableURL;
    _bundleURL = bundleURL;
    return self;
}
@end

static BOOL process_has_argument(pid_t pid, const char *needle) {
    int mib[3] = {CTL_KERN, KERN_PROCARGS2, pid};
    size_t size = 0;
    if (sysctl(mib, 3, NULL, &size, NULL, 0) != 0 || size < sizeof(int) || size > 262144) {
        return NO;
    }
    char *buf = (char *)malloc(size);
    if (!buf) return NO;
    if (sysctl(mib, 3, buf, &size, NULL, 0) != 0 || size < sizeof(int)) {
        free(buf);
        return NO;
    }
    int argc = 0;
    memcpy(&argc, buf, sizeof(int));
    size_t pos = sizeof(int);
    // Skip exec_path and trailing NUL padding.
    while (pos < size && buf[pos] != '\0') pos++;
    while (pos < size && buf[pos] == '\0') pos++;

    BOOL matched = NO;
    for (int arg = 0; arg < argc && pos < size; ++arg) {
        const char *current = buf + pos;
        size_t maxLen = size - pos;
        size_t len = strnlen(current, maxLen);
        if (len < maxLen && strcmp(current, needle) == 0) {
            matched = YES;
            break;
        }
        pos += len + 1;
    }
    free(buf);
    return matched;
}

NSArray<BPMonitorProcess *> *BPFindMonitorProcesses(void) {
    int byteCount = proc_listpids(PROC_ALL_PIDS, 0, NULL, 0);
    if (byteCount <= 0) return @[];
    size_t cap = (size_t)byteCount / sizeof(pid_t) + 16;
    pid_t *pids = (pid_t *)calloc(cap, sizeof(pid_t));
    if (!pids) return @[];
    int actual = proc_listpids(PROC_ALL_PIDS, 0, pids, (int)(cap * sizeof(pid_t)));
    uid_t uid = getuid();
    NSMutableArray<BPMonitorProcess *> *result = [NSMutableArray array];
    int count = actual > 0 ? (int)((size_t)actual / sizeof(pid_t)) : 0;
    NSString *suffix = @"/ByePillMonitor.app/Contents/MacOS/ByePillMonitor";

    for (int i = 0; i < count; ++i) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;
        struct proc_bsdinfo info;
        if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != (int)sizeof(info)) continue;
        if (info.pbi_uid != uid || info.pbi_status == SZOMB) continue;

        char pathBuf[PROC_PIDPATHINFO_MAXSIZE] = {0};
        if (proc_pidpath(pid, pathBuf, sizeof(pathBuf)) <= 0) continue;
        NSString *path = [NSString stringWithUTF8String:pathBuf];
        if (!path || ![path hasSuffix:suffix]) continue;
        if (!process_has_argument(pid, "--display-session")) continue;

        NSTimeInterval start = (NSTimeInterval)info.pbi_start_tvsec +
                               (NSTimeInterval)info.pbi_start_tvusec / 1000000.0;
        NSDate *launched = start > 0 ? [NSDate dateWithTimeIntervalSince1970:start] : nil;
        NSURL *exeURL = [NSURL fileURLWithPath:path isDirectory:NO];
        NSURL *bundleURL = exeURL.URLByDeletingLastPathComponent
                               .URLByDeletingLastPathComponent
                               .URLByDeletingLastPathComponent;
        BPMonitorProcess *proc = [[BPMonitorProcess alloc] initWithPID:pid
                                                              launched:launched
                                                         executableURL:exeURL
                                                             bundleURL:bundleURL];
        if (proc) [result addObject:proc];
    }
    free(pids);
    return result;
}

BOOL BPOtherMenuBarTipsMonitorRunning(void) {
    if (NSApp != nil) {
        for (NSRunningApplication *app in [NSRunningApplication
                 runningApplicationsWithBundleIdentifier:@"com.maczhang.MenuBarTips.Monitor"]) {
            if (!app.terminated) return YES;
        }
        return NO;
    }
    return find_single_user_process_by_suffix(
               @"/MenuBarTipsMonitor.app/Contents/MacOS/MenuBarTipsMonitor") > 0;
}

// MARK: - Display, Power & Session Observers

@interface BPDisplayObserver ()
- (void)forward:(NSNotificationName)name;
- (io_connect_t)powerRootPort;
@end

static void bp_system_power_callback(void *refcon, io_service_t service, natural_t msgType, void *msgArg) {
    (void)service;
    BPDisplayObserver *observer = (__bridge BPDisplayObserver *)refcon;
    if (!observer) return;
    switch (msgType) {
        case kIOMessageCanSystemSleep:
            IOAllowPowerChange([observer powerRootPort], (long)msgArg);
            break;
        case kIOMessageSystemWillSleep:
            IOAllowPowerChange([observer powerRootPort], (long)msgArg);
            [observer forward:NSWorkspaceWillSleepNotification];
            break;
        case kIOMessageSystemHasPoweredOn:
            [observer forward:NSWorkspaceDidWakeNotification];
            break;
        default:
            break;
    }
}

static void bp_display_power_callback(void *refcon, io_service_t service, natural_t msgType, void *msgArg) {
    (void)service;
    (void)msgArg;
    BPDisplayObserver *observer = (__bridge BPDisplayObserver *)refcon;
    if (!observer) return;
    switch (msgType) {
        case kIOMessageDeviceWillPowerOff:
            [observer forward:NSWorkspaceScreensDidSleepNotification];
            break;
        case kIOMessageDeviceHasPoweredOn:
            [observer forward:NSWorkspaceScreensDidWakeNotification];
            break;
        default:
            break;
    }
}

// Adapted from installWorkspaceObservers in NoLive. Only forward display
// events. No settings, persistence, background service or application launches.
@implementation BPDisplayObserver {
    NSNotificationCenter *_workspace;
    NSNotificationCenter *_distributed;
    NSMutableArray *_workspaceObservers;
    NSMutableArray *_distributedObservers;
    void (^_handler)(NSNotificationName);
    io_connect_t _powerRoot;
    IONotificationPortRef _powerPort;
    io_object_t _powerNotifier;
    IONotificationPortRef _displayPort;
    io_object_t _displayNotifier;
    int _lockNotifyToken;
    int _unlockNotifyToken;
}

- (instancetype)initWithWorkspace:(NSNotificationCenter *)workspace
                      distributed:(NSNotificationCenter *)distributed
                          handler:(void (^)(NSNotificationName))handler {
    return [self initWithWorkspace:workspace
                       distributed:distributed
                       systemPower:NO
                           handler:handler];
}

- (instancetype)initWithWorkspace:(nullable NSNotificationCenter *)workspace
                      distributed:(NSNotificationCenter *)distributed
                      systemPower:(BOOL)systemPower
                          handler:(void (^)(NSNotificationName))handler {
    if (!(self = [super init])) return nil;
    _workspace = workspace;
    _distributed = distributed;
    _handler = [handler copy];
    _workspaceObservers = [NSMutableArray array];
    _distributedObservers = [NSMutableArray array];
    _lockNotifyToken = NOTIFY_TOKEN_INVALID;
    _unlockNotifyToken = NOTIFY_TOKEN_INVALID;
    [self installObserversWithSystemPower:systemPower];
    return self;
}

- (io_connect_t)powerRootPort {
    return _powerRoot;
}

- (void)installObserversWithSystemPower:(BOOL)systemPower {
    __weak BPDisplayObserver *weakSelf = self;

    if (_workspace) {
        NSArray<NSNotificationName> *names = @[
            NSWorkspaceSessionDidResignActiveNotification,
            NSWorkspaceWillSleepNotification,
            NSWorkspaceScreensDidSleepNotification,
            NSWorkspaceDidWakeNotification,
            NSWorkspaceScreensDidWakeNotification,
            NSWorkspaceSessionDidBecomeActiveNotification
        ];

        for (NSNotificationName name in names) {
            id obs = [_workspace addObserverForName:name
                                             object:nil
                                              queue:[NSOperationQueue mainQueue]
                                         usingBlock:^(NSNotification *note) {
                [weakSelf forward:note.name];
            }];
            [_workspaceObservers addObject:obs];
        }
    }

    NSArray<NSNotificationName> *signals = @[
        @"com.apple.screenIsLocked", @"com.apple.screenIsUnlocked",
        @"com.apple.screensaver.didstart", @"com.apple.screensaver.didstop"
    ];
    for (NSNotificationName name in signals) {
        id obs = [_distributed addObserverForName:name
                                          object:nil
                                           queue:[NSOperationQueue mainQueue]
                                      usingBlock:^(NSNotification *note) {
            [weakSelf forward:note.name];
        }];
        [_distributedObservers addObject:obs];
    }

    if (systemPower) {
        _powerRoot = IORegisterForSystemPower(
            (__bridge void *)self, &_powerPort, bp_system_power_callback, &_powerNotifier);
        if (_powerPort) {
            CFRunLoopAddSource(
                CFRunLoopGetMain(),
                IONotificationPortGetRunLoopSource(_powerPort),
                kCFRunLoopCommonModes);
        }

        io_service_t wrangler = IOServiceGetMatchingService(
            kIOMainPortDefault, IOServiceMatching("IODisplayWrangler"));
        if (wrangler) {
            _displayPort = IONotificationPortCreate(kIOMainPortDefault);
            if (_displayPort) {
                if (IOServiceAddInterestNotification(
                        _displayPort, wrangler, kIOGeneralInterest,
                        bp_display_power_callback, (__bridge void *)self,
                        &_displayNotifier) == KERN_SUCCESS) {
                    CFRunLoopAddSource(
                        CFRunLoopGetMain(),
                        IONotificationPortGetRunLoopSource(_displayPort),
                        kCFRunLoopCommonModes);
                }
            }
            IOObjectRelease(wrangler);
        }

        int lockTok = NOTIFY_TOKEN_INVALID;
        if (notify_register_dispatch(
                "com.apple.sessionagent.screenIsLocked", &lockTok,
                dispatch_get_main_queue(), ^(int t) {
                    (void)t;
                    [weakSelf forward:@"com.apple.screenIsLocked"];
                }) == NOTIFY_STATUS_OK) {
            _lockNotifyToken = lockTok;
        }

        int unlockTok = NOTIFY_TOKEN_INVALID;
        if (notify_register_dispatch(
                "com.apple.sessionagent.screenIsUnlocked", &unlockTok,
                dispatch_get_main_queue(), ^(int t) {
                    (void)t;
                    [weakSelf forward:@"com.apple.screenIsUnlocked"];
                }) == NOTIFY_STATUS_OK) {
            _unlockNotifyToken = unlockTok;
        }
    }
}

- (void)forward:(NSNotificationName)name {
    void (^handler)(NSNotificationName) = _handler;
    if (handler) handler(name);
}

- (void)invalidate {
    _handler = nil;
    if (_workspace) {
        for (id token in _workspaceObservers) [_workspace removeObserver:token];
    }
    for (id token in _distributedObservers) [_distributed removeObserver:token];
    [_workspaceObservers removeAllObjects];
    [_distributedObservers removeAllObjects];

    if (_lockNotifyToken != NOTIFY_TOKEN_INVALID) {
        notify_cancel(_lockNotifyToken);
        _lockNotifyToken = NOTIFY_TOKEN_INVALID;
    }
    if (_unlockNotifyToken != NOTIFY_TOKEN_INVALID) {
        notify_cancel(_unlockNotifyToken);
        _unlockNotifyToken = NOTIFY_TOKEN_INVALID;
    }
    if (_displayNotifier) {
        IOObjectRelease(_displayNotifier);
        _displayNotifier = 0;
    }
    if (_displayPort) {
        CFRunLoopRemoveSource(
            CFRunLoopGetMain(),
            IONotificationPortGetRunLoopSource(_displayPort),
            kCFRunLoopCommonModes);
        IONotificationPortDestroy(_displayPort);
        _displayPort = NULL;
    }
    if (_powerNotifier) {
        IODeregisterForSystemPower(&_powerNotifier);
        _powerNotifier = 0;
    }
    if (_powerPort) {
        CFRunLoopRemoveSource(
            CFRunLoopGetMain(),
            IONotificationPortGetRunLoopSource(_powerPort),
            kCFRunLoopCommonModes);
        IONotificationPortDestroy(_powerPort);
        _powerPort = NULL;
    }
    if (_powerRoot) {
        IOServiceClose(_powerRoot);
        _powerRoot = 0;
    }
}

- (void)dealloc { [self invalidate]; }
@end

@implementation BPDarwinObserver {
    int _token;
    void (^_handler)(void);
}

- (nullable instancetype)initWithName:(NSString *)name handler:(void (^)(void))handler {
    if (!(self = [super init])) return nil;
    _token = NOTIFY_TOKEN_INVALID;
    _handler = [handler copy];
    __weak BPDarwinObserver *weakSelf = self;
    int tok = NOTIFY_TOKEN_INVALID;
    if (notify_register_dispatch(
            name.UTF8String, &tok, dispatch_get_main_queue(), ^(int t) {
                (void)t;
                [weakSelf fire];
            }) != NOTIFY_STATUS_OK) {
        return nil;
    }
    _token = tok;
    return self;
}

- (void)fire {
    void (^handler)(void) = _handler;
    if (handler) handler();
}

- (void)invalidate {
    _handler = nil;
    if (_token != NOTIFY_TOKEN_INVALID) {
        notify_cancel(_token);
        _token = NOTIFY_TOKEN_INVALID;
    }
}

- (void)dealloc { [self invalidate]; }
@end
