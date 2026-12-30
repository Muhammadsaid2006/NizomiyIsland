#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <stdio.h>
#import <string.h>

typedef void (*MRRegisterFn)(dispatch_queue_t);
typedef void (*MRGetInfoFn)(dispatch_queue_t, void (^)(NSDictionary *));
typedef void (*MRGetPlayingFn)(dispatch_queue_t, void (^)(Boolean));
typedef void (*MRGetClientFn)(dispatch_queue_t, void (^)(id));
typedef Boolean (*MRSendCommandFn)(uint32_t, CFDictionaryRef);
typedef void (*MRSetElapsedFn)(double);

static void *gHandle = NULL;
static MRRegisterFn fnRegister = NULL;
static MRGetInfoFn fnGetInfo = NULL;
static MRGetPlayingFn fnGetPlaying = NULL;
static MRGetClientFn fnGetClient = NULL;
static MRSendCommandFn fnSendCommand = NULL;
static MRSetElapsedFn fnSetElapsed = NULL;

static dispatch_queue_t gWorkQueue = NULL;
static dispatch_queue_t gEmitQueue = NULL;
static BOOL gIsPlaying = NO;
static NSString *gBundleId = @"";
static NSString *gAppName = @"";
static NSString *gLastArtworkHash = @"";
static NSString *gLastArtworkBase64 = @"";

static NSString *shaLikeHash(NSData *data) {
    if (!data || data.length == 0) return @"";
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    uint64_t h = 1469598103934665603ULL;
    NSUInteger step = data.length > 4096 ? (data.length / 2048) : 1;
    for (NSUInteger i = 0; i < data.length; i += step) {
        h ^= bytes[i];
        h *= 1099511628211ULL;
    }
    return [NSString stringWithFormat:@"%lu-%llx", (unsigned long)data.length, h];
}

static void fetchClientInfo(void (^completion)(void)) {
    if (!fnGetClient) {
        if (completion) completion();
        return;
    }
    fnGetClient(gWorkQueue, ^(id client) {
        NSString *bid = @"";
        NSString *name = @"";
        if (client) {
            SEL bidSel = NSSelectorFromString(@"bundleIdentifier");
            SEL nameSel = NSSelectorFromString(@"displayName");
            if ([client respondsToSelector:bidSel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                id v = [client performSelector:bidSel];
                if ([v isKindOfClass:[NSString class]]) bid = v;
#pragma clang diagnostic pop
            }
            if ([client respondsToSelector:nameSel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                id v = [client performSelector:nameSel];
                if ([v isKindOfClass:[NSString class]]) name = v;
#pragma clang diagnostic pop
            }
        }
        gBundleId = bid ?: @"";
        gAppName = name ?: @"";
        if (completion) completion();
    });
}

static void emitSnapshot(void) {
    if (!fnGetInfo || !fnGetPlaying) return;
    fnGetPlaying(gWorkQueue, ^(Boolean playing) {
        gIsPlaying = playing ? YES : NO;
        fetchClientInfo(^{
            fnGetInfo(gWorkQueue, ^(NSDictionary *info) {
                dispatch_async(gEmitQueue, ^{
                    NSMutableDictionary *payload = [NSMutableDictionary dictionary];
                    NSString *title = [info[@"kMRMediaRemoteNowPlayingInfoTitle"] isKindOfClass:[NSString class]]
                        ? info[@"kMRMediaRemoteNowPlayingInfoTitle"] : @"";
                    NSString *artist = [info[@"kMRMediaRemoteNowPlayingInfoArtist"] isKindOfClass:[NSString class]]
                        ? info[@"kMRMediaRemoteNowPlayingInfoArtist"] : @"";
                    NSString *album = [info[@"kMRMediaRemoteNowPlayingInfoAlbum"] isKindOfClass:[NSString class]]
                        ? info[@"kMRMediaRemoteNowPlayingInfoAlbum"] : @"";

                    NSNumber *duration = [info[@"kMRMediaRemoteNowPlayingInfoDuration"] isKindOfClass:[NSNumber class]]
                        ? info[@"kMRMediaRemoteNowPlayingInfoDuration"] : @(0);
                    NSNumber *elapsed = [info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"] isKindOfClass:[NSNumber class]]
                        ? info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"] : @(0);
                    NSNumber *rate = [info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] isKindOfClass:[NSNumber class]]
                        ? info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] : @(gIsPlaying ? 1.0 : 0.0);

                    NSDate *tsDate = [info[@"kMRMediaRemoteNowPlayingInfoTimestamp"] isKindOfClass:[NSDate class]]
                        ? info[@"kMRMediaRemoteNowPlayingInfoTimestamp"] : [NSDate date];
                    double tsEpoch = [tsDate timeIntervalSince1970];

                    NSData *artData = [info[@"kMRMediaRemoteNowPlayingInfoArtworkData"] isKindOfClass:[NSData class]]
                        ? info[@"kMRMediaRemoteNowPlayingInfoArtworkData"] : nil;
                    NSString *artHash = shaLikeHash(artData);

                    payload[@"title"] = title;
                    payload[@"artist"] = artist;
                    payload[@"album"] = album;
                    payload[@"duration"] = duration;
                    payload[@"elapsedTime"] = elapsed;
                    payload[@"playbackRate"] = rate;
                    payload[@"timestamp"] = @(tsEpoch);
                    payload[@"isPlaying"] = @(gIsPlaying || ([rate doubleValue] > 0.01));
                    payload[@"bundleId"] = gBundleId ?: @"";
                    payload[@"appName"] = gAppName ?: @"";
                    payload[@"artworkHash"] = artHash;

                    if (artData && artData.length > 0 && artData.length < 3 * 1024 * 1024) {
                        if (![artHash isEqualToString:gLastArtworkHash]) {
                            gLastArtworkHash = artHash;
                            gLastArtworkBase64 = [artData base64EncodedStringWithOptions:0];
                            payload[@"artworkBase64"] = gLastArtworkBase64;
                        }
                    } else if (artHash.length == 0 && gLastArtworkHash.length > 0) {
                        gLastArtworkHash = @"";
                        gLastArtworkBase64 = @"";
                        payload[@"artworkCleared"] = @(YES);
                    }

                    NSError *err = nil;
                    NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:&err];
                    if (json && !err) {
                        fwrite(json.bytes, 1, json.length, stdout);
                        fputc('\n', stdout);
                        fflush(stdout);
                    }
                });
            });
        });
    });
}

static void handleCommandLine(NSString *line) {
    NSString *cmd = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (cmd.length == 0) return;

    if ([cmd isEqualToString:@"playpause"] && fnSendCommand) {
        fnSendCommand(2, NULL);
    } else if ([cmd isEqualToString:@"play"] && fnSendCommand) {
        fnSendCommand(0, NULL);
    } else if ([cmd isEqualToString:@"pause"] && fnSendCommand) {
        fnSendCommand(1, NULL);
    } else if ([cmd isEqualToString:@"next"] && fnSendCommand) {
        fnSendCommand(4, NULL);
    } else if ([cmd isEqualToString:@"prev"] && fnSendCommand) {
        fnSendCommand(5, NULL);
    } else if ([cmd hasPrefix:@"seek:"] && fnSetElapsed) {
        double secs = [[cmd substringFromIndex:5] doubleValue];
        if (secs >= 0) {
            fnSetElapsed(secs);
        }
    } else if ([cmd isEqualToString:@"refresh"]) {
        emitSnapshot();
        return;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(180 * NSEC_PER_MSEC)), gWorkQueue, ^{
        emitSnapshot();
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

        fnRegister    = (MRRegisterFn)dlsym(gHandle, "MRMediaRemoteRegisterForNowPlayingNotifications");
        fnGetInfo     = (MRGetInfoFn)dlsym(gHandle, "MRMediaRemoteGetNowPlayingInfo");
        fnGetPlaying  = (MRGetPlayingFn)dlsym(gHandle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
        fnGetClient   = (MRGetClientFn)dlsym(gHandle, "MRMediaRemoteGetNowPlayingClient");
        fnSendCommand = (MRSendCommandFn)dlsym(gHandle, "MRMediaRemoteSendCommand");
        fnSetElapsed  = (MRSetElapsedFn)dlsym(gHandle, "MRMediaRemoteSetElapsedTime");

        gWorkQueue = dispatch_queue_create("uz.nizomiy.mediabridge.work", DISPATCH_QUEUE_SERIAL);
        gEmitQueue = dispatch_queue_create("uz.nizomiy.mediabridge.emit", DISPATCH_QUEUE_SERIAL);

        if (fnRegister) {
            fnRegister(gWorkQueue);
        }

        NSArray<NSString *> *notifNames = @[
            @"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
            @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
            @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
            @"kMRMediaRemoteNowPlayingPlaybackQueueDidChangeNotification",
            @"_kMRMediaRemoteNowPlayingInfoDidChangeNotification"
        ];

        for (NSString *name in notifNames) {
            [[NSNotificationCenter defaultCenter] addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification * _Nonnull note) {
                emitSnapshot();
            }];
        }

        // Initial snapshot
        emitSnapshot();

        // Low-frequency fallback sync (every 3s) for apps like Chrome/Yandex that update elapsed time silently
        dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gWorkQueue);
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), 3 * NSEC_PER_SEC, 500 * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(timer, ^{
            emitSnapshot();
        });
        dispatch_resume(timer);

        // Stdin reader thread for commands; exits cleanly when parent app closes pipe
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            char buf[512];
            while (fgets(buf, sizeof(buf), stdin) != NULL) {
                NSString *line = [NSString stringWithUTF8String:buf];
                if (line) {
                    handleCommandLine(line);
                }
            }
            exit(0);
        });

        [[NSRunLoop mainRunLoop] run];
    }
}
