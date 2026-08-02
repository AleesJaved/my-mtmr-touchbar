#import <Foundation/Foundation.h>
#import <IOBluetooth/IOBluetooth.h>
#include <stdlib.h>

static const UInt8 kBudsServiceUuid[16] = {
    0x2e, 0x73, 0xa4, 0xad, 0x33, 0x2d, 0x41, 0xfc,
    0x90, 0xe2, 0x16, 0xbe, 0xf0, 0x65, 0x23, 0xf2
};

static uint16_t crc16_ccitt(const UInt8 *bytes, size_t length) {
    uint16_t crc = 0;
    for (size_t index = 0; index < length; index++) {
        crc ^= (uint16_t)bytes[index] << 8;
        for (unsigned bit = 0; bit < 8; bit++) {
            crc = (uint16_t)((crc & 0x8000U) != 0
                                 ? (crc << 1) ^ 0x1021U
                                 : crc << 1);
        }
    }
    return crc;
}

static NSString *mode_name(int mode) {
    switch (mode) {
        case 0: return @"OFF";
        case 1: return @"ANC";
        case 2: return @"AMBIENT";
        default: return nil;
    }
}

@interface BudsSession : NSObject <IOBluetoothRFCOMMChannelDelegate,
                                    IOBluetoothDeviceAsyncCallbacks>
@property(nonatomic) BOOL sdpFinished;
@property(nonatomic) IOReturn sdpStatus;
@property(nonatomic) NSInteger observedMode;
@property(nonatomic, strong) NSMutableData *incoming;
@end

@implementation BudsSession

- (instancetype)init {
    self = [super init];
    if (self != nil) {
        _sdpFinished = NO;
        _sdpStatus = kIOReturnError;
        _observedMode = -1;
        _incoming = [NSMutableData data];
    }
    return self;
}

- (void)sdpQueryComplete:(IOBluetoothDevice *)device status:(IOReturn)status {
    (void)device;
    self.sdpStatus = status;
    self.sdpFinished = YES;
}

- (void)remoteNameRequestComplete:(IOBluetoothDevice *)device status:(IOReturn)status {
    (void)device;
    (void)status;
}

- (void)connectionComplete:(IOBluetoothDevice *)device status:(IOReturn)status {
    (void)device;
    (void)status;
}

- (void)consumeFrames {
    while (self.incoming.length >= 4) {
        const UInt8 *bytes = self.incoming.bytes;
        NSUInteger start = 0;
        while (start < self.incoming.length && bytes[start] != 0xFD) start++;
        if (start > 0) {
            [self.incoming replaceBytesInRange:NSMakeRange(0, start)
                                     withBytes:NULL length:0];
            continue;
        }
        if (self.incoming.length < 4) return;
        NSUInteger size = bytes[1] | ((NSUInteger)(bytes[2] & 0x03U) << 8);
        NSUInteger packetLength = size + 4;
        if (size < 3 || packetLength > 1028) {
            [self.incoming replaceBytesInRange:NSMakeRange(0, 1)
                                     withBytes:NULL length:0];
            continue;
        }
        if (self.incoming.length < packetLength) return;
        if (bytes[packetLength - 1] == 0xDD) {
            UInt8 messageId = bytes[3];
            NSUInteger payloadLength = size - 3;
            const UInt8 *payload = bytes + 4;
            if (messageId == 119 && payloadLength >= 1 && payload[0] <= 2) {
                self.observedMode = payload[0];
            } else if (messageId == 97 && payloadLength >= 13 && payload[12] <= 2) {
                self.observedMode = payload[12];
            } else if (messageId == 66 && payloadLength >= 2 &&
                       payload[0] == 120 && payload[1] <= 2) {
                self.observedMode = payload[1];
            }
        }
        [self.incoming replaceBytesInRange:NSMakeRange(0, packetLength)
                                 withBytes:NULL length:0];
    }
}

- (void)rfcommChannelData:(IOBluetoothRFCOMMChannel *)channel
                      data:(void *)dataPointer
                    length:(size_t)dataLength {
    (void)channel;
    if (dataPointer == NULL || dataLength == 0) return;
    [self.incoming appendBytes:dataPointer length:dataLength];
    [self consumeFrames];
}

- (void)rfcommChannelClosed:(IOBluetoothRFCOMMChannel *)channel {
    (void)channel;
}

@end

static void run_loop_for(NSTimeInterval seconds) {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([limit timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
}

static int requested_mode(NSString *argument) {
    if ([argument caseInsensitiveCompare:@"off"] == NSOrderedSame) return 0;
    if ([argument caseInsensitiveCompare:@"anc"] == NSOrderedSame) return 1;
    if ([argument caseInsensitiveCompare:@"ambient"] == NSOrderedSame) return 2;
    return -1;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc == 3 && strcmp(argv[1], "find") == 0) {
            NSString *wantedName = [NSString stringWithUTF8String:argv[2]];
            for (IOBluetoothDevice *candidate in [IOBluetoothDevice pairedDevices]) {
                if ([candidate.name isEqualToString:wantedName]) {
                    printf("%s\n", candidate.addressString.UTF8String);
                    return 0;
                }
            }
            return 2;
        }
        if (argc < 3 || argc > 5) {
            fprintf(stderr, "usage: budsctl find NAME | ADDRESS channel | "
                            "ADDRESS get [CHANNEL] | ADDRESS set MODE [CHANNEL]\n");
            return 64;
        }
        NSString *address = [NSString stringWithUTF8String:argv[1]];
        NSString *operation = [NSString stringWithUTF8String:argv[2]];
        int desiredMode = -1;
        BOOL channelOnly = [operation isEqualToString:@"channel"];
        int cachedChannel = 0;
        if ([operation isEqualToString:@"set"]) {
            if (argc != 4 && argc != 5) return 64;
            desiredMode = requested_mode([NSString stringWithUTF8String:argv[3]]);
            if (desiredMode < 0) return 64;
            if (argc == 5) cachedChannel = (int)strtol(argv[4], NULL, 10);
        } else if ([operation isEqualToString:@"get"]) {
            if (argc != 3 && argc != 4) return 64;
            if (argc == 4) cachedChannel = (int)strtol(argv[3], NULL, 10);
        } else if (!channelOnly || argc != 3) {
            return 64;
        }
        if (cachedChannel < 0 || cachedChannel > 30) return 64;

        IOBluetoothDevice *device = [IOBluetoothDevice deviceWithAddressString:address];
        if (device == nil || !device.isPaired) return 3;
        if (!device.isConnected) return 4;

        BudsSession *delegate = [[BudsSession alloc] init];
        BluetoothRFCOMMChannelID channelId = (BluetoothRFCOMMChannelID)cachedChannel;
        if (channelId == 0) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            IOReturn status = [device performSDPQuery:delegate];
#pragma clang diagnostic pop
            if (status == kIOReturnSuccess) {
                for (unsigned attempt = 0; attempt < 75 && !delegate.sdpFinished; attempt++) {
                    run_loop_for(0.02);
                }
            }

            IOBluetoothSDPUUID *uuid = [IOBluetoothSDPUUID uuidWithBytes:kBudsServiceUuid
                                                                  length:sizeof(kBudsServiceUuid)];
            IOBluetoothSDPServiceRecord *record = [device getServiceRecordForUUID:uuid];
            if (record == nil) return 5;
            if ([record getRFCOMMChannelID:&channelId] != kIOReturnSuccess) return 5;
        }
        if (channelOnly) {
            printf("%u\n", (unsigned)channelId);
            return 0;
        }

        IOBluetoothRFCOMMChannel *channel = nil;
        IOReturn status = [device openRFCOMMChannelSync:&channel
                                          withChannelID:channelId delegate:delegate];
        for (unsigned attempt = 0; attempt < 75 &&
             (channel == nil || !channel.isOpen); attempt++) {
            run_loop_for(0.02);
        }
        if (channel == nil || !channel.isOpen) {
            (void)status;
            return 6;
        }

        if (desiredMode >= 0) {
            UInt8 crcInput[2] = {120, (UInt8)desiredMode};
            uint16_t crc = crc16_ccitt(crcInput, sizeof(crcInput));
            UInt8 packet[8] = {
                0xFD, 0x04, 0x00, 120, (UInt8)desiredMode,
                (UInt8)(crc & 0xFFU), (UInt8)(crc >> 8), 0xDD
            };
            status = [channel writeSync:packet length:sizeof(packet)];
            if (status != kIOReturnSuccess) {
                [channel setDelegate:nil];
                [channel closeChannel];
                return 7;
            }
            for (unsigned attempt = 0;
                 attempt < 12 && delegate.observedMode != desiredMode; attempt++) {
                run_loop_for(0.02);
            }
        } else {
            for (unsigned attempt = 0;
                 attempt < 16 && delegate.observedMode < 0; attempt++) {
                run_loop_for(0.02);
            }
        }

        [channel setDelegate:nil];
        [channel closeChannel];
        NSString *name = mode_name(delegate.observedMode >= 0
                                       ? (int)delegate.observedMode
                                       : desiredMode);
        if (name == nil) return 8;
        printf("%s\n", name.UTF8String);
        return 0;
    }
}
