#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <errno.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef int32_t (*display_get_brightness_fn)(CGDirectDisplayID, float *);
typedef int32_t (*display_set_brightness_fn)(CGDirectDisplayID, float);

static CGDirectDisplayID builtin_display_id(void) {
    CGDirectDisplayID displays[32];
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(32, displays, &count) != kCGErrorSuccess) return kCGNullDirectDisplay;
    for (uint32_t index = 0; index < count; index++) {
        if (CGDisplayIsBuiltin(displays[index])) return displays[index];
    }
    return kCGNullDirectDisplay;
}

static int load_api(display_get_brightness_fn *getter, display_set_brightness_fn *setter) {
    void *handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW | RTLD_LOCAL);
    if (handle == NULL) return 1;
    *getter = (display_get_brightness_fn)dlsym(handle, "DisplayServicesGetBrightness");
    *setter = (display_set_brightness_fn)dlsym(handle, "DisplayServicesSetBrightness");
    return *getter == NULL || *setter == NULL;
}

static int get_value(display_get_brightness_fn getter, CGDirectDisplayID display_id, float *value) {
    return getter(display_id, value) != 0 || !isfinite(*value);
}

int main(int argc, char **argv) {
    display_get_brightness_fn getter = NULL;
    display_set_brightness_fn setter = NULL;
    CGDirectDisplayID display_id = builtin_display_id();
    if (display_id == kCGNullDirectDisplay) {
        fputs("No built-in display is online.\n", stderr);
        return 3;
    }
    if (load_api(&getter, &setter) != 0) {
        fputs("DisplayServices brightness API is unavailable.\n", stderr);
        return 4;
    }

    if (argc == 2 && strcmp(argv[1], "get") == 0) {
        float value = 0.0f;
        if (get_value(getter, display_id, &value) != 0) return 5;
        printf("%.6f\n", value);
        return 0;
    }

    if (argc == 3 && strcmp(argv[1], "set") == 0) {
        char *end = NULL;
        errno = 0;
        double requested = strtod(argv[2], &end);
        if (errno != 0 || end == argv[2] || *end != '\0' || requested < 0.0 || requested > 1.0) return 2;
        return setter(display_id, (float)requested) == 0 ? 0 : 6;
    }

    if (argc == 2 && strcmp(argv[1], "test") == 0) {
        float before = 0.0f;
        if (get_value(getter, display_id, &before) != 0) return 5;
        float requested = before > 0.08f ? before - 0.04f : before + 0.04f;
        if (setter(display_id, requested) != 0) return 6;
        usleep(250000);
        float observed = 0.0f;
        int observed_ok = get_value(getter, display_id, &observed) == 0 && fabsf(observed - requested) <= 0.02f;
        setter(display_id, before);
        usleep(150000);
        float restored = 0.0f;
        int restored_ok = get_value(getter, display_id, &restored) == 0 && fabsf(restored - before) <= 0.02f;
        if (!observed_ok || !restored_ok) return 7;
        printf("built-in display %u: %.3f -> %.3f -> %.3f\n", display_id, before, observed, restored);
        return 0;
    }

    fprintf(stderr, "Usage: %s get | set LEVEL | test\n", argv[0]);
    return 2;
}
