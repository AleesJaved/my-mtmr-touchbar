#import <Foundation/Foundation.h>
#include <dirent.h>
#include <unistd.h>

static BOOL ReadExact(void *buffer, size_t length) {
    uint8_t *cursor = buffer;
    while (length > 0) {
        size_t count = fread(cursor, 1, length, stdin);
        if (count == 0) return NO;
        cursor += count;
        length -= count;
    }
    return YES;
}

static BOOL WriteMessage(NSDictionary *message) {
    NSError *error = nil;
    NSData *payload = [NSJSONSerialization dataWithJSONObject:message options:0 error:&error];
    if (!payload || payload.length > UINT32_MAX) return NO;
    uint32_t length = CFSwapInt32HostToLittle((uint32_t)payload.length);
    if (fwrite(&length, sizeof(length), 1, stdout) != 1) return NO;
    if (fwrite(payload.bytes, 1, payload.length, stdout) != payload.length) return NO;
    return fflush(stdout) == 0;
}

static void WriteSessions(NSString *cacheDirectory, NSArray *sessions) {
    NSMutableString *output = [NSMutableString string];
    for (id value in sessions) {
        if (![value isKindOfClass:NSDictionary.class]) continue;
        NSNumber *tabID = value[@"tabId"];
        NSString *state = value[@"state"];
        NSString *kind = value[@"kind"];
        NSString *title = value[@"title"];
        NSString *favicon = value[@"favicon"];
        NSNumber *active = value[@"active"];
        if (![tabID isKindOfClass:NSNumber.class] || ![state isKindOfClass:NSString.class]) continue;
        long long identifier = tabID.longLongValue;
        if (identifier < 0 || (![state isEqualToString:@"playing"] && ![state isEqualToString:@"paused"])) continue;
        // New bridge versions identify the selected tab.  Keep every playing
        // tab, but do not treat old paused background videos as active media.
        // The key is optional so an already-running older bridge continues to
        // work until Zen is restarted to load the update.
        if ([state isEqualToString:@"paused"] &&
            [active isKindOfClass:NSNumber.class] && !active.boolValue) continue;
        if (![kind isKindOfClass:NSString.class] ||
            (![kind isEqualToString:@"song"] && ![kind isEqualToString:@"podcast"] &&
             ![kind isEqualToString:@"video"])) kind = @"video";
        if (![title isKindOfClass:NSString.class]) title = @"Media";
        title = [[title componentsSeparatedByCharactersInSet:
            [NSCharacterSet characterSetWithCharactersInString:@"\t\r\n"]]
            componentsJoinedByString:@" "];
        if (title.length > 160) title = [title substringToIndex:160];
        if (![favicon isKindOfClass:NSString.class]) favicon = @"";
        favicon = [[favicon componentsSeparatedByCharactersInSet:
            [NSCharacterSet characterSetWithCharactersInString:@"\t\r\n"]]
            componentsJoinedByString:@""];
        if (favicon.length > 262144) favicon = @"";
        [output appendFormat:@"zen\t%lld\t0\t%@\t%@\t%@\t%@\n",
         identifier, state, kind, title, favicon];
    }
    NSString *path = [cacheDirectory stringByAppendingPathComponent:@"zen-sessions.tsv"];
    [output writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static NSArray *CollectCommands(NSString *cacheDirectory) {
    NSString *directory = [cacheDirectory stringByAppendingPathComponent:@"zen-requests"];
    [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
    NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:directory error:nil] ?: @[];
    NSMutableArray *commands = [NSMutableArray array];
    for (NSString *name in [names sortedArrayUsingSelector:@selector(compare:)]) {
        if (![name hasPrefix:@"request."] || ![name hasSuffix:@".state"]) continue;
        NSString *path = [directory stringByAppendingPathComponent:name];
        NSString *line = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
        NSArray<NSString *> *fields = [line componentsSeparatedByString:@"\t"];
        if (fields.count >= 2 && [fields[0] isEqualToString:@"zen"] &&
            [fields[1] isEqualToString:@"active"]) {
            NSString *action = fields.count >= 4 ? fields[3] : @"toggle";
            action = [action stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            [commands addObject:@{@"active": @YES, @"action": action}];
        } else if (fields.count >= 2 && [fields[0] isEqualToString:@"zen"]) {
            NSScanner *scanner = [NSScanner scannerWithString:fields[1]];
            long long tabID = -1;
            if ([scanner scanLongLong:&tabID] && scanner.isAtEnd && tabID >= 0) {
                NSString *action = fields.count >= 4 ? fields[3] : @"toggle";
                action = [action stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                [commands addObject:@{@"tabId": @(tabID), @"action": action}];
            }
        }
        [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    }
    return commands;
}

static void FinalizeInstallation(void) {
    NSString *directory = [[[NSProcessInfo processInfo] arguments].firstObject stringByDeletingLastPathComponent];
    NSString *script = [directory stringByAppendingPathComponent:@"zen_finalize_bridge.sh"];
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:script]) return;
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/bash"];
    task.arguments = @[script];
    task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    [task launchAndReturnError:nil];
}

int main(void) {
    @autoreleasepool {
        FinalizeInstallation();
        const char *cacheOverride = getenv("MTMR_ZEN_CACHE_DIR");
        NSString *cacheDirectory = cacheOverride && cacheOverride[0] == '/'
            ? [NSString stringWithUTF8String:cacheOverride]
            : [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/MTMR/clean-preset/media-cache"];
        [[NSFileManager defaultManager] createDirectoryAtPath:cacheDirectory withIntermediateDirectories:YES attributes:nil error:nil];
        while (true) {
            uint32_t littleLength = 0;
            if (!ReadExact(&littleLength, sizeof(littleLength))) break;
            uint32_t length = CFSwapInt32LittleToHost(littleLength);
            if (length == 0 || length > 1024 * 1024) break;
            NSMutableData *data = [NSMutableData dataWithLength:length];
            if (!ReadExact(data.mutableBytes, length)) break;
            NSDictionary *message = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if (![message isKindOfClass:NSDictionary.class]) {
                if (!WriteMessage(@{@"type": @"error"})) break;
                continue;
            }
            NSString *type = message[@"type"];
            if ([type isEqualToString:@"sessions"]) {
                NSArray *sessions = message[@"sessions"];
                if ([sessions isKindOfClass:NSArray.class]) WriteSessions(cacheDirectory, sessions);
                if (!WriteMessage(@{@"type": @"ack"})) break;
            } else {
                NSArray *commands = CollectCommands(cacheDirectory);
                if (!WriteMessage(@{@"type": @"status", @"active": @YES, @"commands": commands})) break;
            }
        }
    }
    return 0;
}
