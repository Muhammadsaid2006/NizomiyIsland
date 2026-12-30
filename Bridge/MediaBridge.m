#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <stdio.h>
#import <string.h>

typedef void (*MRRegisterFn)(dispatch_queue_t);
typedef void (*MRGetInfoFn)(dispatch_queue_t, void (^)(NSDictionary *));
typedef void (*MRGetPlayingFn)(dispatch_queue_t, void (^)(Boolean));
typedef void (*MRGetClientFn)(dispatch_queue_t, void (^)(id));
typedef void (*MRGetClientsFn)(dispatch_queue_t, void (^)(NSArray *));
typedef id   (*MRGetLocalOriginFn)(void);
typedef CFStringRef (*MRClientGetBidFn)(id);
typedef CFStringRef (*MRClientGetNameFn)(id);
typedef int  (*MRClientGetPidFn)(id);
typedef id   (*MRQueueReqCreateFn)(int, int);
typedef void (*MRQueueReqSetBoolFn)(id, BOOL);
typedef void (*MRQueueReqSetDoubleFn)(id, double);
typedef void (*MRQueueAsyncFn)(id, id, dispatch_queue_t, void (^)(id, CFErrorRef));
typedef id   (*MRQueueGetItemFn)(id, int);
typedef NSDictionary *(*MRItemCopyInfoFn)(id);
typedef void (*MRGetStateForPlayerFn)(id, dispatch_queue_t, void (^)(uint32_t));
typedef Boolean (*MRSendCommandFn)(uint32_t, CFDictionaryRef);
typedef void (*MRSendCommandToPlayer6Fn)(uint32_t, CFDictionaryRef, id, uint32_t, dispatch_queue_t, void (^)(uint32_t, CFArrayRef));
typedef void (*MRSetElapsedFn)(double);

static void *gHandle = NULL;
static MRRegisterFn fnRegister = NULL;
static MRGetInfoFn fnGetInfo = NULL;
static MRGetPlayingFn fnGetPlaying = NULL;
static MRGetClientFn fnGetClient = NULL;
static MRGetClientsFn fnGetClients = NULL;
static MRGetLocalOriginFn fnGetLocalOrigin = NULL;
static MRClientGetBidFn fnClientGetBid = NULL;
static MRClientGetNameFn fnClientGetName = NULL;
static MRClientGetPidFn fnClientGetPid = NULL;
static MRQueueReqCreateFn fnReqCreate = NULL;
static MRQueueReqSetBoolFn fnReqSetMeta = NULL;
static MRQueueReqSetDoubleFn fnReqSetArtW = NULL;
static MRQueueReqSetDoubleFn fnReqSetArtH = NULL;
static MRQueueAsyncFn fnQueueAsync = NULL;
static MRQueueGetItemFn fnQueueGetItem = NULL;
static MRItemCopyInfoFn fnItemCopyInfo = NULL;
static MRGetStateForPlayerFn fnGetStateForPlayer = NULL;
static MRSendCommandFn fnSendCommand = NULL;
static MRSendCommandToPlayer6Fn fnSendCommandToPlayer = NULL;
static MRSetElapsedFn fnSetElapsed = NULL;

static dispatch_queue_t gWorkQueue = NULL;
static dispatch_queue_t gEmitQueue = NULL;
static dispatch_source_t gDebounceTimer = NULL;
static NSMutableDictionary<NSString *, NSString *> *gArtworkHashByBundle = nil;
static NSMutableDictionary<NSString *, NSNumber *> *gEmptyArtCountByBundle = nil;
static NSMutableDictionary<NSString *, id> *gPlayerPathByBundle = nil;
static NSString *gLastPrimaryBundleId = @"";

static NSString *fnvHash(NSData *data) {
    if (!data || data.length == 0) return @"";
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    uint64_t h = 1469598103934665603ULL;
    NSUInteger step = data.length > 4096 ? (data.length / 2048) : 1;
    for (NSUInteger i = 0; i < data.length; i += step) {
        h ^= bytes[i];
        h *= 1099598103934665603ULL;
    }
    return [NSString stringWithFormat:@"%lu-%llx", (unsigned long)data.length, h];
}

static NSMutableDictionary *buildPlayerDict(
    NSString *bundleId,
    NSString *appName,
    NSDictionary *info,
    BOOL isPlaying
) {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    NSString *title  = [info[@"kMRMediaRemoteNowPlayingInfoTitle"] isKindOfClass:[NSString class]] ? info[@"kMRMediaRemoteNowPlayingInfoTitle"] : @"";
    NSString *artist = [info[@"kMRMediaRemoteNowPlayingInfoArtist"] isKindOfClass:[NSString class]] ? info[@"kMRMediaRemoteNowPlayingInfoArtist"] : @"";
    NSString *album  = [info[@"kMRMediaRemoteNowPlayingInfoAlbum"] isKindOfClass:[NSString class]] ? info[@"kMRMediaRemoteNowPlayingInfoAlbum"] : @"";

    NSNumber *duration = [info[@"kMRMediaRemoteNowPlayingInfoDuration"] isKindOfClass:[NSNumber class]] ? info[@"kMRMediaRemoteNowPlayingInfoDuration"] : @(0);
    NSNumber *elapsed  = [info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"] isKindOfClass:[NSNumber class]] ? info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"] : @(0);
    NSNumber *rate     = [info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] isKindOfClass:[NSNumber class]] ? info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] : @(isPlaying ? 1.0 : 0.0);

    NSDate *tsDate = [info[@"kMRMediaRemoteNowPlayingInfoTimestamp"] isKindOfClass:[NSDate class]] ? info[@"kMRMediaRemoteNowPlayingInfoTimestamp"] : [NSDate date];
    double tsEpoch = [tsDate timeIntervalSince1970];

    NSData *artData = [info[@"kMRMediaRemoteNowPlayingInfoArtworkData"] isKindOfClass:[NSData class]] ? info[@"kMRMediaRemoteNowPlayingInfoArtworkData"] : nil;
    NSString *artHash = fnvHash(artData);

    NSString *bidKey = bundleId.length > 0 ? bundleId : @"default";
    d[@"bundleId"] = bundleId ?: @"";
    d[@"appName"] = appName ?: @"";
    d[@"title"] = title;
    d[@"artist"] = artist;
    d[@"album"] = album;
    d[@"duration"] = duration;
    d[@"elapsedTime"] = elapsed;
    d[@"playbackRate"] = rate;
    d[@"timestamp"] = @(tsEpoch);
    d[@"isPlaying"] = @(isPlaying || ([rate doubleValue] > 0.01));
    d[@"artworkHash"] = artHash;

    if (artData && artData.length > 0 && artData.length < 3 * 1024 * 1024) {
        gEmptyArtCountByBundle[bidKey] = @(0);
        NSString *prevHash = gArtworkHashByBundle[bidKey];
        if (![artHash isEqualToString:prevHash]) {
            gArtworkHashByBundle[bidKey] = artHash;
            d[@"artworkBase64"] = [artData base64EncodedStringWithOptions:0];
        }
    } else if (artHash.length == 0 && gArtworkHashByBundle[bidKey].length > 0) {
        // Avoid flashing blank artwork during the brief 200ms track-skip buffering gap
        NSInteger emptyStreak = [gEmptyArtCountByBundle[bidKey] integerValue] + 1;
        gEmptyArtCountByBundle[bidKey] = @(emptyStreak);
        if (emptyStreak >= 3) {
            [gArtworkHashByBundle removeObjectForKey:bidKey];
            d[@"artworkCleared"] = @(YES);
        }
    }

    return d;
}

static void emitAllPlayers(void) {
    if (!fnGetInfo || !fnGetPlaying) return;

    // Step 1: Always grab the system primary now-playing client & info (guaranteed artwork & accurate rate)
    fnGetPlaying(gWorkQueue, ^(Boolean primaryPlaying) {
        fnGetClient(gWorkQueue, ^(id primaryClient) {
            NSString *primaryBid = @"";
            NSString *primaryName = @"";
            if (primaryClient) {
                if (fnClientGetBid)  primaryBid  = (__bridge NSString *)fnClientGetBid(primaryClient) ?: @"";
                if (fnClientGetName) primaryName = (__bridge NSString *)fnClientGetName(primaryClient) ?: @"";
            }
            gLastPrimaryBundleId = primaryBid ?: @"";

            fnGetInfo(gWorkQueue, ^(NSDictionary *primaryInfo) {
                // Step 2: Also query ALL active NowPlaying clients via MRPlayerPath
                Class MRPlayerPathClass = NSClassFromString(@"MRPlayerPath");
                id localOrigin = fnGetLocalOrigin ? fnGetLocalOrigin() : nil;

                if (!fnGetClients || !fnQueueAsync || !fnReqCreate || !fnQueueGetItem || !fnItemCopyInfo || !MRPlayerPathClass || !localOrigin) {
                    dispatch_async(gEmitQueue, ^{
                        NSMutableDictionary *p = buildPlayerDict(primaryBid, primaryName, primaryInfo, primaryPlaying ? YES : NO);
                        NSDictionary *root = @{ @"primaryBundleId": primaryBid, @"players": @[p] };
                        NSData *json = [NSJSONSerialization dataWithJSONObject:root options:0 error:nil];
                        if (json) { fwrite(json.bytes, 1, json.length, stdout); fputc('\n', stdout); fflush(stdout); }
                    });
                    return;
                }

                fnGetClients(gWorkQueue, ^(NSArray *clients) {
                    dispatch_group_t grp = dispatch_group_create();
                    NSMutableDictionary<NSString *, NSDictionary *> *infoByBid = [NSMutableDictionary dictionary];
                    NSMutableDictionary<NSString *, NSNumber *> *playingByBid = [NSMutableDictionary dictionary];
                    NSMutableDictionary<NSString *, NSString *> *nameByBid = [NSMutableDictionary dictionary];
                    NSMutableArray<NSString *> *orderedBids = [NSMutableArray array];
                    NSLock *lock = [[NSLock alloc] init];

                    for (id c in clients) {
                        NSString *bid = fnClientGetBid ? ((__bridge NSString *)fnClientGetBid(c) ?: @"") : @"";
                        NSString *name = fnClientGetName ? ((__bridge NSString *)fnClientGetName(c) ?: @"") : @"";
                        if (bid.length == 0) continue;

                        id path = ((id (*)(id, SEL, id, id, id))objc_msgSend)(
                            [MRPlayerPathClass alloc],
                            NSSelectorFromString(@"initWithOrigin:client:player:"),
                            localOrigin, c, nil
                        );
                        if (!path) continue;

                        [lock lock];
                        gPlayerPathByBundle[bid] = path;
                        if (![orderedBids containsObject:bid]) [orderedBids addObject:bid];
                        nameByBid[bid] = name;
                        [lock unlock];

                        id req = fnReqCreate(0, 1);
                        if (req && fnReqSetMeta) fnReqSetMeta(req, YES);
                        if (req && fnReqSetArtW) fnReqSetArtW(req, 320.0);
                        if (req && fnReqSetArtH) fnReqSetArtH(req, 320.0);

                        dispatch_group_enter(grp);
                        fnQueueAsync(req, path, gWorkQueue, ^(id q, CFErrorRef err) {
                            id item = q ? fnQueueGetItem(q, 0) : nil;
                            NSDictionary *itemInfo = item ? fnItemCopyInfo(item) : nil;
                            if (itemInfo) {
                                [lock lock];
                                infoByBid[bid] = itemInfo;
                                [lock unlock];
                            }
                            dispatch_group_leave(grp);
                        });

                        if (fnGetStateForPlayer) {
                            dispatch_group_enter(grp);
                            fnGetStateForPlayer(path, gWorkQueue, ^(uint32_t state) {
                                // 1 = kMRPlaybackStatePlaying
                                [lock lock];
                                playingByBid[bid] = @(state == 1);
                                [lock unlock];
                                dispatch_group_leave(grp);
                            });
                        }
                    }

                    dispatch_group_notify(grp, gEmitQueue, ^{
                        NSMutableArray *playersArr = [NSMutableArray array];

                        // Merge primary info into its matching bundle so artwork & elapsed time are always freshest
                        if (primaryBid.length > 0 && ![orderedBids containsObject:primaryBid]) {
                            [orderedBids insertObject:primaryBid atIndex:0];
                            nameByBid[primaryBid] = primaryName;
                        }

                        for (NSString *bid in orderedBids) {
                            NSDictionary *rawInfo = infoByBid[bid];
                            BOOL isPrimary = [bid isEqualToString:primaryBid];
                            NSMutableDictionary *merged = [NSMutableDictionary dictionary];
                            if (rawInfo) [merged addEntriesFromDictionary:rawInfo];
                            if (isPrimary && primaryInfo) {
                                // Primary info includes artwork data even when per-queue artwork setter isn't present
                                for (NSString *k in primaryInfo) {
                                    if (!merged[k] || [k isEqualToString:@"kMRMediaRemoteNowPlayingInfoArtworkData"] ||
                                        [k isEqualToString:@"kMRMediaRemoteNowPlayingInfoElapsedTime"] ||
                                        [k isEqualToString:@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] ||
                                        [k isEqualToString:@"kMRMediaRemoteNowPlayingInfoTimestamp"]) {
                                        merged[k] = primaryInfo[k];
                                    }
                                }
                            }

                            BOOL playing = playingByBid[bid] ? [playingByBid[bid] boolValue] : (isPrimary ? (primaryPlaying ? YES : NO) : NO);
                            NSMutableDictionary *pDict = buildPlayerDict(bid, nameByBid[bid] ?: bid, merged, playing);
                            NSString *t = pDict[@"title"];
                            if (t.length > 0) {
                                [playersArr addObject:pDict];
                            }
                        }

                        // Fallback if primary has title but no bundleId
                        if (playersArr.count == 0 && [primaryInfo[@"kMRMediaRemoteNowPlayingInfoTitle"] isKindOfClass:[NSString class]]) {
                            NSMutableDictionary *pDict = buildPlayerDict(primaryBid, primaryName, primaryInfo, primaryPlaying ? YES : NO);
                            [playersArr addObject:pDict];
                        }

                        NSDictionary *root = @{
                            @"primaryBundleId": primaryBid ?: @"",
                            @"players": playersArr
                        };
                        NSData *json = [NSJSONSerialization dataWithJSONObject:root options:0 error:nil];
                        if (json) {
                            fwrite(json.bytes, 1, json.length, stdout);
                            fputc('\n', stdout);
                            fflush(stdout);
                        }
                    });
                });
            });
        });
    });
}

static uint32_t commandCodeForName(NSString *name) {
    if ([name isEqualToString:@"play"]) return 0;
    if ([name isEqualToString:@"pause"]) return 1;
    if ([name isEqualToString:@"playpause"]) return 2;
    if ([name isEqualToString:@"next"]) return 4;
    if ([name isEqualToString:@"prev"]) return 5;
    return 999;
}

static void scheduleDebouncedEmit(int64_t delayMs) {
    dispatch_async(gWorkQueue, ^{
        if (!gDebounceTimer) {
            gDebounceTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gWorkQueue);
            dispatch_source_set_event_handler(gDebounceTimer, ^{
                dispatch_source_set_timer(gDebounceTimer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
                emitAllPlayers();
            });
            dispatch_resume(gDebounceTimer);
        }
        dispatch_source_set_timer(
            gDebounceTimer,
            dispatch_time(DISPATCH_TIME_NOW, delayMs * NSEC_PER_MSEC),
            DISPATCH_TIME_FOREVER,
            25 * NSEC_PER_MSEC
        );
    });
}

static void dispatchTargetCommand(uint32_t code, NSDictionary *options, NSString *bid, id path) {
    CFDictionaryRef optsRef = options ? (__bridge CFDictionaryRef)options : NULL;
    // Use native 1-shot MRMediaRemoteSendCommand for the primary player (zero double-skip / stutter),
    // and 6-arg MRMediaRemoteSendCommandToPlayer when targeting a secondary player.
    BOOL isPrimary = (bid.length == 0 || [bid isEqualToString:gLastPrimaryBundleId]);
    if (isPrimary && options == nil && fnSendCommand) {
        fnSendCommand(code, NULL);
        scheduleDebouncedEmit(240);
    } else if (path && fnSendCommandToPlayer) {
        fnSendCommandToPlayer(code, optsRef, path, 0, gWorkQueue, ^(uint32_t sendErr, CFArrayRef statuses) {
            // Never double-send next/prev/playpause to avoid audio stutter!
            scheduleDebouncedEmit(220);
        });
    } else if (fnSendCommand) {
        fnSendCommand(code, optsRef);
        scheduleDebouncedEmit(240);
    }
}

static void handleCommandLine(NSString *line) {
    NSString *cmd = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (cmd.length == 0) return;

    dispatch_async(gWorkQueue, ^{
        if ([cmd isEqualToString:@"refresh"]) {
            emitAllPlayers();
            return;
        }

        // Format 1: targeted player command: "target:<bundleId>:<action>"
        if ([cmd hasPrefix:@"target:"]) {
            NSString *rest = [cmd substringFromIndex:7];
            NSRange sep = [rest rangeOfString:@":"];
            if (sep.location != NSNotFound) {
                NSString *bid = [rest substringToIndex:sep.location];
                NSString *action = [rest substringFromIndex:sep.location + 1];
                id path = gPlayerPathByBundle[bid];

                if ([action hasPrefix:@"seek:"]) {
                    double secs = [[action substringFromIndex:5] doubleValue];
                    if (secs >= 0) {
                        BOOL isPrimary = (bid.length == 0 || [bid isEqualToString:gLastPrimaryBundleId]);
                        if (isPrimary && fnSetElapsed) {
                            fnSetElapsed(secs);
                            scheduleDebouncedEmit(220);
                        } else if (path && fnSendCommandToPlayer) {
                            CFStringRef *posKeyPtr = (CFStringRef *)dlsym(gHandle, "kMRMediaRemoteOptionPlaybackPosition");
                            NSString *posKey = (posKeyPtr && *posKeyPtr) ? (__bridge NSString *)(*posKeyPtr) : @"kMRMediaRemoteOptionPlaybackPosition";
                            dispatchTargetCommand(24, @{ posKey: @(secs) }, bid, path);
                        } else if (fnSetElapsed) {
                            fnSetElapsed(secs);
                            scheduleDebouncedEmit(220);
                        }
                    }
                    return;
                } else {
                    uint32_t code = commandCodeForName(action);
                    if (code != 999) {
                        dispatchTargetCommand(code, nil, bid, path);
                    }
                    return;
                }
            }
        } else if ([cmd hasPrefix:@"seek:"] && fnSetElapsed) {
            double secs = [[cmd substringFromIndex:5] doubleValue];
            if (secs >= 0) fnSetElapsed(secs);
            scheduleDebouncedEmit(220);
        } else {
            uint32_t code = commandCodeForName(cmd);
            if (code != 999 && fnSendCommand) {
                fnSendCommand(code, NULL);
                scheduleDebouncedEmit(240);
            }
        }
    });
}

void nizomiy_media_bridge_run(void) {
    @autoreleasepool {
        gHandle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        if (!gHandle) {
            fprintf(stderr, "{\"error\":\"dlopen_failed\"}\n");
            fflush(stderr);
            return;
        }

        fnRegister            = (MRRegisterFn)dlsym(gHandle, "MRMediaRemoteRegisterForNowPlayingNotifications");
        fnGetInfo             = (MRGetInfoFn)dlsym(gHandle, "MRMediaRemoteGetNowPlayingInfo");
        fnGetPlaying          = (MRGetPlayingFn)dlsym(gHandle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
        fnGetClient           = (MRGetClientFn)dlsym(gHandle, "MRMediaRemoteGetNowPlayingClient");
        fnGetClients          = (MRGetClientsFn)dlsym(gHandle, "MRMediaRemoteGetNowPlayingClients");
        fnGetLocalOrigin      = (MRGetLocalOriginFn)dlsym(gHandle, "MRMediaRemoteGetLocalOrigin");
        fnClientGetBid        = (MRClientGetBidFn)dlsym(gHandle, "MRNowPlayingClientGetBundleIdentifier");
        fnClientGetName       = (MRClientGetNameFn)dlsym(gHandle, "MRNowPlayingClientGetDisplayName");
        fnClientGetPid        = (MRClientGetPidFn)dlsym(gHandle, "MRNowPlayingClientGetProcessIdentifier");
        fnReqCreate           = (MRQueueReqCreateFn)dlsym(gHandle, "MRPlaybackQueueRequestCreate");
        fnReqSetMeta          = (MRQueueReqSetBoolFn)dlsym(gHandle, "MRPlaybackQueueRequestSetIncludeMetadata");
        fnReqSetArtW          = (MRQueueReqSetDoubleFn)dlsym(gHandle, "MRPlaybackQueueRequestSetArtworkWidth");
        fnReqSetArtH          = (MRQueueReqSetDoubleFn)dlsym(gHandle, "MRPlaybackQueueRequestSetArtworkHeight");
        fnQueueAsync          = (MRQueueAsyncFn)dlsym(gHandle, "MRMediaRemoteRequestNowPlayingPlaybackQueueForPlayer");
        fnQueueGetItem        = (MRQueueGetItemFn)dlsym(gHandle, "MRPlaybackQueueGetContentItemAtOffset");
        fnItemCopyInfo        = (MRItemCopyInfoFn)dlsym(gHandle, "MRContentItemCopyNowPlayingInfo");
        fnGetStateForPlayer   = (MRGetStateForPlayerFn)dlsym(gHandle, "MRMediaRemoteGetPlaybackStateForPlayer");
        fnSendCommand         = (MRSendCommandFn)dlsym(gHandle, "MRMediaRemoteSendCommand");
        fnSendCommandToPlayer = (MRSendCommandToPlayer6Fn)dlsym(gHandle, "MRMediaRemoteSendCommandToPlayer");
        fnSetElapsed          = (MRSetElapsedFn)dlsym(gHandle, "MRMediaRemoteSetElapsedTime");

        gWorkQueue = dispatch_queue_create("uz.nizomiy.mediabridge.work", DISPATCH_QUEUE_SERIAL);
        gEmitQueue = dispatch_queue_create("uz.nizomiy.mediabridge.emit", DISPATCH_QUEUE_SERIAL);
        gArtworkHashByBundle = [NSMutableDictionary dictionary];
        gEmptyArtCountByBundle = [NSMutableDictionary dictionary];
        gPlayerPathByBundle = [NSMutableDictionary dictionary];

        if (fnRegister) fnRegister(gWorkQueue);

        NSArray<NSString *> *notifNames = @[
            @"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
            @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
            @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
            @"kMRMediaRemoteNowPlayingPlaybackQueueDidChangeNotification",
            @"kMRMediaRemoteApplicationClientStateDidChange",
            @"_kMRMediaRemoteNowPlayingInfoDidChangeNotification"
        ];
        for (NSString *name in notifNames) {
            [[NSNotificationCenter defaultCenter] addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification * _Nonnull note) {
                // Coalesce burst track-skip notifications into one smooth snapshot
                scheduleDebouncedEmit(100);
            }];
        }

        emitAllPlayers();

        // Gentle 2.5s sync timer for silent elapsed-time drift & multi-client playback transitions
        dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gWorkQueue);
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 2500 * NSEC_PER_MSEC), 2500 * NSEC_PER_MSEC, 400 * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(timer, ^{ emitAllPlayers(); });
        dispatch_resume(timer);

        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            char buf[512];
            while (fgets(buf, sizeof(buf), stdin) != NULL) {
                NSString *line = [NSString stringWithUTF8String:buf];
                if (line) handleCommandLine(line);
            }
            exit(0);
        });

        [[NSRunLoop mainRunLoop] run];
    }
}
