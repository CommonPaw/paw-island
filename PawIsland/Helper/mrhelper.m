// Loaded inside /usr/bin/perl (which macOS allows to use MediaRemote).
// Prints one JSON object per line on change: every player that has something playing or paused.
// Reads "toggle|next|previous <id>" and "seek <id> <seconds>" on stdin. When stdin closes or on SIGTERM
// the running command is finished, so that no override is left behind, and then it exits.
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>
#import <objc/message.h>
#include <unistd.h>

typedef void (*RegisterFn)(dispatch_queue_t);
typedef void (*GetPIDFn)(dispatch_queue_t, void (^)(int));
typedef void (*GetClientsFn)(dispatch_queue_t, void (^)(NSArray *));
typedef id (*GetOriginFn)(void);
typedef void (*GetPlayersFn)(id client, id origin, dispatch_queue_t, void (^)(NSArray *));
typedef void (*GetInfoFn)(id path, BOOL artwork, dispatch_queue_t, void (^)(NSDictionary *));
typedef void (*GetStateFn)(id path, dispatch_queue_t, void (^)(unsigned));
typedef int (*SendFn)(int command, NSDictionary *options, id path, int, dispatch_queue_t, void (^)(unsigned, id));
typedef void (*OverrideFn)(NSString *bundle);

static GetPIDFn getPID;
static GetClientsFn getClients;
static GetOriginFn getOrigin;
static GetPlayersFn getPlayers;
static GetInfoFn getInfo;
static GetStateFn getState;
static SendFn sendToPlayer;
static OverrideFn setOverride;
static NSMutableDictionary<NSNumber *, NSString *> *clients;  // id -> bundle of the process that registered
static NSMutableDictionary<NSNumber *, NSNumber *> *pids;     // id -> its pid
// The current app as last seen with no override of ours in place.
static int stableCurrentPID;
static NSMutableArray<NSArray *> *commands;
static BOOL busy, exiting;
static NSString *markerPath;
static dispatch_queue_t queue;
static NSString *lastLine;
static BOOL pending, running, again;

static NSMutableDictionary<NSString *, NSNumber *> *tokens;   // "pid player" -> id
static NSMutableDictionary<NSNumber *, id> *paths;            // id -> MRPlayerPath to ask about it
static NSMutableDictionary<NSNumber *, id> *targets;          // id -> MRPlayerPath to command it
static NSMutableDictionary<NSNumber *, NSString *> *artKeys;  // id -> track whose artwork was sent
static NSMutableDictionary<NSNumber *, NSNumber *> *artTries;
static int nextToken = 1;

static const NSUInteger kMaxClients = 8, kMaxPlayers = 4, kMaxListed = 8;

static NSString *smallArtwork(NSData *data) {
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return nil;
    NSDictionary *options = @{ (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                               (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
                               (id)kCGImageSourceThumbnailMaxPixelSize: @256 };
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!image) return nil;
    NSMutableData *out = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)out, CFSTR("public.jpeg"), 1, NULL);
    CGImageDestinationAddImage(dest, image, NULL);
    CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(image);
    return [out base64EncodedStringWithOptions:0];
}

// JSON has no infinity or NaN (live streams report an infinite duration); NSJSONSerialization would throw.
static NSNumber *finite(id value, double fallback) {
    double d = [value isKindOfClass:NSNumber.class] ? [value doubleValue] : fallback;
    return @(isfinite(d) ? d : 0);
}

static NSString *string(id value) { return [value isKindOfClass:NSString.class] ? value : @""; }

static id valueOf(id object, NSString *key) {
    @try { return [object valueForKey:key]; } @catch (NSException *e) { return nil; }
}

static id makePath(id origin, id client, id player) {
    Class cls = NSClassFromString(@"MRPlayerPath");
    return ((id (*)(id, SEL, id, id, id))objc_msgSend)([cls alloc], NSSelectorFromString(@"initWithOrigin:client:player:"), origin, client, player);
}

static void emit(NSDictionary *out) {
    if (![NSJSONSerialization isValidJSONObject:out]) return;
    NSData *json = [NSJSONSerialization dataWithJSONObject:out options:NSJSONWritingSortedKeys error:nil];
    if (!json) return;
    NSString *line = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    if ([line isEqualToString:lastLine]) return;
    lastLine = line;
    fputs(line.UTF8String, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

static void refresh(void);

static void finished(void) {
    running = NO;
    if (again) { again = NO; refresh(); }
}

// Keeps only players that are still there, then adds artwork where the track is new, and prints.
static void publish(NSMutableDictionary<NSNumber *, NSMutableDictionary *> *found, int currentPID) {
    NSArray *ids = [found.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
        BOOL pa = [found[a][@"playing"] boolValue], pb = [found[b][@"playing"] boolValue];
        if (pa != pb) return pa ? NSOrderedAscending : NSOrderedDescending;
        return [found[b][@"timestamp"] compare:found[a][@"timestamp"]];
    }];
    if (ids.count > kMaxListed) ids = [ids subarrayWithRange:NSMakeRange(0, kMaxListed)];
    for (NSNumber *old in artKeys.allKeys) if (![ids containsObject:old]) { [artKeys removeObjectForKey:old]; }
    for (NSNumber *old in artTries.allKeys) if (![ids containsObject:old]) { [artTries removeObjectForKey:old]; }

    dispatch_group_t group = dispatch_group_create();
    for (NSNumber *token in ids) {
        NSMutableDictionary *player = found[token];
        NSString *key = [NSString stringWithFormat:@"%@\x01%@\x01%@", player[@"title"], player[@"artist"], player[@"album"]];
        player[@"artworkKey"] = key;
        if (![key isEqualToString:artKeys[token]]) { artKeys[token] = key; artTries[token] = @0; }
        int tries = artTries[token].intValue;
        if (tries < 0 || tries >= 3 || !paths[token]) continue;  // sent already, or this track has none
        artTries[token] = @(tries + 1);
        dispatch_group_enter(group);
        __block BOOL answered = NO;
        getInfo(paths[token], YES, queue, ^(NSDictionary *info) {
            if (answered) return;
            answered = YES;
            NSData *art = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
            if ([art isKindOfClass:NSData.class] && art.length) {
                NSString *encoded = smallArtwork(art);
                if (encoded) { player[@"artwork"] = encoded; artTries[token] = @(-1); }
            }
            dispatch_group_leave(group);
        });
    }
    __block BOOL printed = NO;
    void (^print)(void) = ^{
        if (printed) return;
        printed = YES;
        NSMutableArray *list = [NSMutableArray array];
        for (NSNumber *token in ids) [list addObject:[found[token] copy]];
        emit(@{ @"currentPID": @(currentPID), @"players": list });
        finished();
    };
    dispatch_group_notify(group, queue, print);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), queue, print);
}

static void refresh(void) {
    pending = NO;
    if (running) { again = YES; return; }
    running = YES;

    NSMutableDictionary<NSNumber *, NSMutableDictionary *> *found = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, id> *seen = [NSMutableDictionary dictionary];
    // A path without a player means "whichever player of that app is active".
    NSMutableSet<NSNumber *> *defaults = [NSMutableSet set];
    NSMutableDictionary<NSNumber *, id> *seenActive = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, NSString *> *seenClients = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, NSNumber *> *seenPIDs = [NSMutableDictionary dictionary];
    __block int currentPID = 0;
    __block BOOL done = NO;
    dispatch_group_t group = dispatch_group_create();
    void (^complete)(void) = ^{
        if (done) return;
        done = YES;
        [paths setDictionary:seen];
        // An app with one listed player is commanded through its active player, which is what reaches it.
        [targets removeAllObjects];
        for (NSNumber *token in seen) {
            int listed = 0;
            for (NSNumber *other in found) if ([seenPIDs[other] isEqual:seenPIDs[token]]) listed++;
            targets[token] = listed <= 1 || [defaults containsObject:token] ? seenActive[token] : seen[token];
        }
        [clients setDictionary:seenClients];
        [pids setDictionary:seenPIDs];
        for (NSString *key in tokens.allKeys) if (!seen[tokens[key]]) [tokens removeObjectForKey:key];
        publish(found, currentPID);
    };

    dispatch_group_enter(group);
    getPID(queue, ^(int pid) {
        // While a command has the override, the "current" app is only the command's target.
        if (!busy) stableCurrentPID = pid;
        currentPID = stableCurrentPID;
        dispatch_group_leave(group);
    });

    dispatch_group_enter(group);
    getClients(queue, ^(NSArray *clients) {
        id origin = getOrigin();
        NSUInteger count = MIN(clients.count, kMaxClients);
        for (NSUInteger c = 0; c < count; c++) {
            id client = clients[c];
            int pid = [valueOf(client, @"processIdentifier") intValue];
            NSString *bundle = string(valueOf(client, @"parentApplicationBundleIdentifier"));
            if (!bundle.length) bundle = string(valueOf(client, @"bundleIdentifier"));
            dispatch_group_enter(group);
            getPlayers(client, origin, queue, ^(NSArray *players) {
                NSArray *list = players.count ? players : @[ NSNull.null ];
                for (NSUInteger i = 0; i < MIN(list.count, kMaxPlayers); i++) {
                    id player = list[i] == NSNull.null ? nil : list[i];
                    NSString *identifier = string(valueOf(player, @"identifier"));
                    // Ask about this very player: leaving it out would answer for the active one, and an app
                    // like Music, with an empty default player and a real one, would be listed twice.
                    id path = makePath(origin, client, player), active = makePath(origin, client, nil);
                    if (!path || !active) continue;
                    NSString *key = [NSString stringWithFormat:@"%d %@", pid, identifier];
                    NSNumber *token = tokens[key];
                    if (!token) { token = @(nextToken++); tokens[key] = token; }
                    seen[token] = path;
                    // Commands never reach a default player that is named in the path.
                    seenActive[token] = active;
                    if ([identifier isEqualToString:@"MediaRemote-DefaultPlayer"]) [defaults addObject:token];
                    seenClients[token] = string(valueOf(client, @"bundleIdentifier"));
                    seenPIDs[token] = @(pid);
                    dispatch_group_enter(group);
                    getState(path, queue, ^(unsigned state) {
                        getInfo(path, NO, queue, ^(NSDictionary *info) {
                            NSString *title = string(info[@"kMRMediaRemoteNowPlayingInfoTitle"]);
                            NSDate *stamp = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
                            double rate = finite(info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"], 0).doubleValue;
                            BOOL playing = state == 1 || (state == 0 && rate > 0);
                            // Without a title it is still listed if it is playing, or paused with something loaded.
                            if (title.length || playing || (state == 2 && info.count)) {
                                found[token] = [@{
                                    @"id": token, @"pid": @(pid), @"bundle": bundle, @"title": title,
                                    @"artist": string(info[@"kMRMediaRemoteNowPlayingInfoArtist"]),
                                    @"album": string(info[@"kMRMediaRemoteNowPlayingInfoAlbum"]),
                                    @"duration": finite(info[@"kMRMediaRemoteNowPlayingInfoDuration"], 0),
                                    @"elapsed": finite(info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"], 0),
                                    @"timestamp": finite(@([stamp isKindOfClass:NSDate.class] ? stamp.timeIntervalSince1970 : 0), 0),
                                    @"rate": @(rate), @"playing": @(playing) } mutableCopy];
                            }
                            dispatch_group_leave(group);
                        });
                    });
                }
                dispatch_group_leave(group);
            });
        }
        dispatch_group_leave(group);
    });
    dispatch_group_notify(group, queue, complete);
    // A player that never answers must not stall the list.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), queue, complete);
}

// Coalesces bursts of notifications.
static void schedule(void) {
    dispatch_async(queue, ^{
        if (pending) return;
        pending = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_MSEC), queue, ^{ refresh(); });
    });
}

// macOS hands a command from this process to the current now-playing app whatever the path says. Naming the
// target as the override for the length of the command reaches it. The override is global, so commands run
// strictly one at a time: override, send, wait for the reply or a timeout, clear, and only then the next.

static void setMarker(NSString *bundle) {
    if (bundle) [bundle writeToFile:markerPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    else unlink(markerPath.fileSystemRepresentation);
}

static void runNext(void);

static void commandEnded(void) {
    busy = NO;
    if (exiting) _exit(0);
    schedule();
    runNext();
}

static void runNext(void) {
    if (busy || !commands.count) return;
    NSArray *next = commands.firstObject;
    [commands removeObjectAtIndex:0];
    int command = [next[0] intValue];
    NSDictionary *options = [next[1] count] ? next[1] : nil;
    id path = targets[next[2]];
    NSString *bundle = clients[next[2]];
    if (!path) { runNext(); return; }
    busy = YES;
    BOOL override = bundle.length && setOverride;
    __block BOOL answered = NO;
    void (^finish)(void) = ^{
        if (answered) return;
        answered = YES;
        if (!override) { commandEnded(); return; }
        setOverride(nil);
        // Give the change time to arrive before the next command, or the exit.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_MSEC), queue, ^{
            setMarker(nil);
            commandEnded();
        });
    };
    if (override) { setMarker(bundle); setOverride(bundle); }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (override ? 150 : 0) * NSEC_PER_MSEC), queue, ^{
        sendToPlayer(command, options, path, 0, queue, ^(unsigned error, id replies) { finish(); });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), queue, finish);
    });
}

// A helper that died in the middle of a command left its override in place. Only a process that sets an
// override can clear it, so set it again and then clear.
static void repair(void) {
    NSString *bundle = [NSString stringWithContentsOfFile:markerPath encoding:NSUTF8StringEncoding error:nil];
    if (!bundle.length || !setOverride) return;
    setOverride(bundle);
    usleep(150000);
    setOverride(nil);
    usleep(150000);
    setMarker(nil);
}

static void leave(void) {
    exiting = YES;
    [commands removeAllObjects];
    if (!busy) _exit(0);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), queue, ^{ _exit(0); });
}

static void handle(NSString *line) {
    NSArray<NSString *> *parts = [line componentsSeparatedByString:@" "];
    if (parts.count < 2) return;
    NSString *verb = parts[0];
    id path = paths[@(parts[1].intValue)];
    if (!path) return;
    int command = -1;
    NSDictionary *options = nil;
    if ([verb isEqualToString:@"toggle"]) command = 2;
    else if ([verb isEqualToString:@"next"]) command = 4;
    else if ([verb isEqualToString:@"previous"]) command = 5;
    else if ([verb isEqualToString:@"seek"] && parts.count > 2) {
        command = 24;
        options = @{ @"kMRMediaRemoteOptionPlaybackPosition": @(parts[2].doubleValue) };
    }
    if (command < 0 || exiting || commands.count >= 16) return;
    [commands addObject:@[ @(command), options ?: @{}, @(parts[1].intValue) ]];
    runNext();
}

__attribute__((visibility("default"))) void mr_run(void) {
    @autoreleasepool {
        void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        if (!h) exit(2);
        RegisterFn registerFn = (RegisterFn)dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications");
        getPID = (GetPIDFn)dlsym(h, "MRMediaRemoteGetNowPlayingApplicationPID");
        getClients = (GetClientsFn)dlsym(h, "MRMediaRemoteGetNowPlayingClients");
        getOrigin = (GetOriginFn)dlsym(h, "MRMediaRemoteGetLocalOrigin");
        getPlayers = (GetPlayersFn)dlsym(h, "MRMediaRemoteGetPlayersForClient");
        getInfo = (GetInfoFn)dlsym(h, "MRMediaRemoteGetNowPlayingInfoForPlayer");
        getState = (GetStateFn)dlsym(h, "MRMediaRemoteGetPlaybackStateForPlayer");
        sendToPlayer = (SendFn)dlsym(h, "MRMediaRemoteSendCommandToPlayer");
        setOverride = (OverrideFn)dlsym(h, "MRMediaRemoteSetOverriddenNowPlayingApplication");
        if (!registerFn || !getPID || !getClients || !getOrigin || !getPlayers || !getInfo || !getState || !sendToPlayer
            || !NSClassFromString(@"MRPlayerPath")) exit(3);
        const char *marker = getenv("PAWISLAND_MR_MARKER");
        markerPath = marker ? @(marker) : [NSTemporaryDirectory() stringByAppendingPathComponent:@"pawisland-override"];
        // A closed pipe must not kill us in the middle of a command.
        signal(SIGPIPE, SIG_IGN);
        repair();
        if (getenv("PAWISLAND_MR_REPAIR")) _exit(0);
        commands = [NSMutableArray array];
        tokens = [NSMutableDictionary dictionary];
        paths = [NSMutableDictionary dictionary];
        targets = [NSMutableDictionary dictionary];
        artKeys = [NSMutableDictionary dictionary];
        artTries = [NSMutableDictionary dictionary];
        clients = [NSMutableDictionary dictionary];
        pids = [NSMutableDictionary dictionary];
        queue = dispatch_queue_create("mr", DISPATCH_QUEUE_SERIAL);
        registerFn(queue);
        static dispatch_source_t sources[2];
        int numbers[2] = { SIGTERM, SIGINT };
        for (int i = 0; i < 2; i++) {
            signal(numbers[i], SIG_IGN);
            sources[i] = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, numbers[i], 0, queue);
            dispatch_source_set_event_handler(sources[i], ^{ leave(); });
            dispatch_resume(sources[i]);
        }
        // The "Player" ones also arrive for players that are not the system's current one.
        for (NSString *name in @[ @"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                                  @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
                                  @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                                  @"kMRNowPlayingPlaybackQueueChangedNotification",
                                  @"kMRMediaRemotePlayerNowPlayingInfoDidChangeNotification",
                                  @"kMRMediaRemotePlayerIsPlayingDidChangeNotification",
                                  @"_MRMediaRemotePlayerPlaybackStateDidChangeNotification",
                                  @"kMRMediaRemoteNowPlayingApplicationDidRegister",
                                  @"kMRMediaRemoteNowPlayingApplicationDidUnregister",
                                  @"kMRMediaRemoteNowPlayingPlayerDidRegister",
                                  @"kMRMediaRemoteNowPlayingPlayerDidUnregister" ]) {
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil
                                                        usingBlock:^(NSNotification *n) { schedule(); }];
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            char buffer[256];
            while (fgets(buffer, sizeof buffer, stdin)) {
                @autoreleasepool {
                    NSString *line = [@(buffer) stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
                    dispatch_async(queue, ^{ handle(line); });
                }
            }
            dispatch_async(queue, ^{ leave(); });
        });
        schedule();
        [[NSRunLoop mainRunLoop] run];
        dispatch_main();
    }
}
