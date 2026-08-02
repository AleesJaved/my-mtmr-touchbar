// Minimal keyboard-backlight controller derived from mac-brightnessctl:
// https://github.com/rakalex/mac-brightnessctl (MIT, copyright 2024 rakalex)
#import <Foundation/Foundation.h>

@interface KeyboardBrightnessClient : NSObject
- (BOOL)isAutoBrightnessEnabledForKeyboard:(unsigned long long)keyboardID;
- (BOOL)enableAutoBrightness:(BOOL)enabled forKeyboard:(unsigned long long)keyboardID;
- (BOOL)setBrightness:(float)brightness forKeyboard:(unsigned long long)keyboardID;
- (float)brightnessForKeyboard:(unsigned long long)keyboardID;
- (BOOL)isKeyboardBuiltIn:(unsigned long long)keyboardID;
- (id)copyKeyboardBacklightIDs;
@end

static unsigned long long builtInKeyboardID(KeyboardBrightnessClient *client) {
    NSArray *identifiers = [client copyKeyboardBacklightIDs];
    for (NSNumber *identifier in identifiers) {
        unsigned long long value = identifier.unsignedLongLongValue;
        if ([client isKeyboardBuiltIn:value]) return value;
    }
    return identifiers.count > 0 ? [identifiers[0] unsignedLongLongValue] : 1;
}

static void usage(const char *program) {
    fprintf(stderr, "Usage: %s get | set LEVEL | auto-get | auto-set 0|1\n", program);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            usage(argv[0]);
            return 2;
        }

        NSBundle *framework = [NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/CoreBrightness.framework"];
        if (![framework load]) {
            fputs("CoreBrightness is unavailable.\n", stderr);
            return 3;
        }

        Class clientClass = NSClassFromString(@"KeyboardBrightnessClient");
        KeyboardBrightnessClient *client = [[clientClass alloc] init];
        if (client == nil) {
            fputs("KeyboardBrightnessClient is unavailable.\n", stderr);
            return 4;
        }
        unsigned long long keyboardID = builtInKeyboardID(client);
        NSString *command = [NSString stringWithUTF8String:argv[1]];

        if ([command isEqualToString:@"get"] && argc == 2) {
            printf("%.4f\n", [client brightnessForKeyboard:keyboardID]);
            return 0;
        }
        if ([command isEqualToString:@"auto-get"] && argc == 2) {
            printf("%d\n", [client isAutoBrightnessEnabledForKeyboard:keyboardID] ? 1 : 0);
            return 0;
        }
        if ([command isEqualToString:@"set"] && argc == 3) {
            char *end = NULL;
            double level = strtod(argv[2], &end);
            if (end == argv[2] || *end != '\0' || level < 0.0 || level > 1.0) return 2;
            return [client setBrightness:(float)level forKeyboard:keyboardID] ? 0 : 5;
        }
        if ([command isEqualToString:@"auto-set"] && argc == 3) {
            if (strcmp(argv[2], "0") != 0 && strcmp(argv[2], "1") != 0) return 2;
            return [client enableAutoBrightness:strcmp(argv[2], "1") == 0 forKeyboard:keyboardID] ? 0 : 6;
        }

        usage(argv[0]);
        return 2;
    }
}
