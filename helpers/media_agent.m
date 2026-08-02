#import <Foundation/Foundation.h>

@interface MediaSessionAgent : NSObject
@property(nonatomic, strong) NSTask *currentTask;
@property(nonatomic, copy) NSString *helperDirectory;
@property(nonatomic, copy) NSString *superProductivityStatePath;
@property(nonatomic) BOOL superProductivityRequestRunning;
@property(nonatomic) NSUInteger superProductivityFailureCount;
- (void)runCycleIfNeeded:(NSTimer *)timer;
@end

static MediaSessionAgent *GlobalMediaAgent = nil;

static void MediaPanelOpened(CFNotificationCenterRef center, void *observer,
                             CFStringRef name, const void *object,
                             CFDictionaryRef userInfo) {
    (void)center;
    (void)observer;
    (void)name;
    (void)object;
    (void)userInfo;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 75 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        [GlobalMediaAgent runCycleIfNeeded:nil];
    });
}

@implementation MediaSessionAgent

- (instancetype)init {
    self = [super init];
    if (self != nil) {
        NSString *bundlePath = NSBundle.mainBundle.bundlePath;
        _helperDirectory = [bundlePath stringByDeletingLastPathComponent];
        _superProductivityStatePath = [_helperDirectory stringByAppendingPathComponent:@"super-productivity.state"];
    }
    return self;
}

- (void)pollSuperProductivity:(NSTimer *)timer {
    (void)timer;
    if (self.superProductivityRequestRunning) return;
    self.superProductivityRequestRunning = YES;
    NSURL *url = [NSURL URLWithString:@"http://127.0.0.1:3876/task-control/current"];
    NSMutableURLRequest *urlRequest = [NSMutableURLRequest requestWithURL:url];
    urlRequest.timeoutInterval = 1.0;
    NSURLSessionDataTask *request = [[NSURLSession sharedSession]
        dataTaskWithRequest:urlRequest
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSString *state = nil;
            NSInteger statusCode = [response isKindOfClass:NSHTTPURLResponse.class]
                ? ((NSHTTPURLResponse *)response).statusCode : 0;
            if (data != nil && error == nil && statusCode >= 200 && statusCode < 300) {
                NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                id task = [json isKindOfClass:NSDictionary.class] ? json[@"data"] : nil;
                if (task == NSNull.null) {
                    state = @"IDLE\n";
                } else if ([task isKindOfClass:NSDictionary.class]) {
                    NSString *title = [task[@"title"] isKindOfClass:NSString.class] ? task[@"title"] : @"Task";
                    NSString *identifier = [task[@"id"] isKindOfClass:NSString.class] ? task[@"id"] : @"";
                    title = [[title componentsSeparatedByCharactersInSet:
                        [NSCharacterSet characterSetWithCharactersInString:@"\t\r\n"]]
                        componentsJoinedByString:@" "];
                    state = [NSString stringWithFormat:@"ACTIVE\t%@\t%@\n", title, identifier];
                }
            }
            if (state != nil) {
                self.superProductivityFailureCount = 0;
            } else {
                self.superProductivityFailureCount++;
                if (self.superProductivityFailureCount >= 3) state = @"IDLE\n";
            }
            if (state != nil) {
                NSString *previous = [NSString stringWithContentsOfFile:
                    self.superProductivityStatePath encoding:NSUTF8StringEncoding error:nil];
                if (![state isEqualToString:previous] &&
                    [state writeToFile:self.superProductivityStatePath atomically:YES
                            encoding:NSUTF8StringEncoding error:nil]) {
                    CFNotificationCenterPostNotification(
                        CFNotificationCenterGetDarwinNotifyCenter(),
                        CFSTR("io.local.mtmr.status-changed"), NULL, NULL, true);
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                self.superProductivityRequestRunning = NO;
            });
        }];
    [request resume];
}

- (void)runCycleIfNeeded:(NSTimer *)timer {
    (void)timer;
    if (self.currentTask != nil) {
        return;
    }

    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/bash"];
    task.arguments = @[
        [self.helperDirectory stringByAppendingPathComponent:@"media_agent_cycle.sh"],
        self.helperDirectory
    ];
    task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;

    __weak MediaSessionAgent *weakSelf = self;
    task.terminationHandler = ^(NSTask *finishedTask) {
        (void)finishedTask;
        dispatch_async(dispatch_get_main_queue(), ^{
            weakSelf.currentTask = nil;
            CFNotificationCenterPostNotification(
                CFNotificationCenterGetDarwinNotifyCenter(),
                CFSTR("io.local.mtmr.media-cache-changed"), NULL, NULL, true);
        });
    };

    NSError *error = nil;
    self.currentTask = task;
    if (![task launchAndReturnError:&error]) {
        self.currentTask = nil;
    }
}

@end

int main(void) {
    @autoreleasepool {
        MediaSessionAgent *agent = [[MediaSessionAgent alloc] init];
        GlobalMediaAgent = agent;
        BOOL mediaEnabled = ![NSProcessInfo.processInfo.environment[@"MTMR_ENABLE_MEDIA"]
            isEqualToString:@"0"];
        BOOL productivityEnabled = ![NSProcessInfo.processInfo.environment[@"MTMR_ENABLE_PRODUCTIVITY"]
            isEqualToString:@"0"];
        if (mediaEnabled) {
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(), NULL, MediaPanelOpened,
                CFSTR("io.local.mtmr.show-media-panel"), NULL,
                CFNotificationSuspensionBehaviorDeliverImmediately);
            [NSTimer scheduledTimerWithTimeInterval:2.0
                                             target:agent
                                           selector:@selector(runCycleIfNeeded:)
                                           userInfo:nil
                                            repeats:YES];
            [agent runCycleIfNeeded:nil];
        }
        if (productivityEnabled) {
            [NSTimer scheduledTimerWithTimeInterval:1.5
                                             target:agent
                                           selector:@selector(pollSuperProductivity:)
                                           userInfo:nil
                                            repeats:YES];
            [agent pollSuperProductivity:nil];
        }
        NSPort *idlePort = nil;
        if (!mediaEnabled && !productivityEnabled) {
            // Keep launchd's helper alive without a timer or polling loop when
            // both optional background features are disabled.
            idlePort = [NSPort port];
            [NSRunLoop.currentRunLoop addPort:idlePort forMode:NSDefaultRunLoopMode];
        }
        [NSRunLoop.currentRunLoop run];
        (void)idlePort;
    }
    return 0;
}
