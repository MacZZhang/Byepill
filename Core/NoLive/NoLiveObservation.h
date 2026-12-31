// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 NoLive Contributors (syscl)
// Derived from NoLive v26.12.21, src/macos_bridge.m, commit ca2f13d24f8c259d469856ec197e29fd7da56e51.
// Modified by MacZhang on 2026-12-19 for ByePill. Read-only observations,
// three possible results and cancellable event delivery. See NOTICE and CREDITS.txt.

#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
typedef NS_ENUM(NSInteger, BPMenuObservation) {
    BPMenuObservationUnverified,
    BPMenuObservationVisible,
    BPMenuObservationNotDetected,
};
FOUNDATION_EXPORT BPMenuObservation BPReadMenuIcon(void);
FOUNDATION_EXPORT BPMenuObservation BPClassifyOtherMenuRole(NSString * _Nullable role, BOOL systemBar);
FOUNDATION_EXPORT BOOL BPDisplayIsLocked(void);

/// Zero-permission AXVisualSupportAgent fallback menu extra recreation signal.
FOUNDATION_EXPORT BOOL BPMenuExtraRecreatedSignal(void);
FOUNDATION_EXPORT BOOL BPMenuExtraNeedsArming(void);
FOUNDATION_EXPORT BOOL BPResetMenuExtraRecreatedSignal(BOOL clearKeys);

/// Lightweight same-UID process queries that do not initialize NSApplication or LaunchServices.
@interface BPMonitorProcess : NSObject
@property (nonatomic, readonly) pid_t processIdentifier;
@property (nonatomic, readonly, nullable) NSDate *launchDate;
@property (nonatomic, readonly, nullable) NSURL *executableURL;
@property (nonatomic, readonly, nullable) NSURL *bundleURL;
@end

FOUNDATION_EXPORT NSArray<BPMonitorProcess *> *BPFindMonitorProcesses(void);
FOUNDATION_EXPORT BOOL BPOtherMenuBarTipsMonitorRunning(void);

/// Delivery and invalidation take place on the main queue.
@interface BPDisplayObserver : NSObject
- (instancetype)initWithWorkspace:(nullable NSNotificationCenter *)workspace
                      distributed:(NSNotificationCenter *)distributed
                      systemPower:(BOOL)systemPower
                          handler:(void (^)(NSNotificationName))handler NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithWorkspace:(NSNotificationCenter *)workspace
                      distributed:(NSNotificationCenter *)distributed
                          handler:(void (^)(NSNotificationName))handler;
- (instancetype)init NS_UNAVAILABLE;
- (void)invalidate;
@end

/// Main-queue Darwin notify observer with deterministic token cleanup.
@interface BPDarwinObserver : NSObject
- (nullable instancetype)initWithName:(NSString *)name handler:(void (^)(void))handler;
- (instancetype)init NS_UNAVAILABLE;
- (void)invalidate;
@end
NS_ASSUME_NONNULL_END
