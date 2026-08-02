#include <CoreGraphics/CoreGraphics.h>
#include <ApplicationServices/ApplicationServices.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreAudio/CoreAudio.h>
#include <AudioToolbox/AudioHardwareService.h>
#include <CoreText/CoreText.h>
#include <ImageIO/ImageIO.h>
#include <SystemConfiguration/SystemConfiguration.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <math.h>
#include <objc/runtime.h>
#include <objc/message.h>
#include <limits.h>
#include <stdio.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

typedef int32_t (*display_get_brightness_fn)(CGDirectDisplayID, float *);
typedef int32_t (*display_set_brightness_fn)(CGDirectDisplayID, float);

extern double CoreDisplay_Display_GetUserBrightness(int display_id);
extern void CoreDisplay_Display_SetUserBrightness(int display_id, double level);

/*
 * MTMR 0.27 rebuilds its NSTouchBar when the built-in close item is tapped.
 * It minimizes the old bar first, briefly exposing macOS's default bar. Hold
 * that dismissal briefly and cancel it when MTMR presents a replacement. A
 * genuine dismissal still reaches AppKit after the short grace period.
 */
typedef void (*minimize_touch_bar_fn)(id, SEL, id);
typedef void (*present_touch_bar_fn)(id, SEL, id, id);
typedef void (*present_placed_touch_bar_fn)(id, SEL, id, long long, id);

static minimize_touch_bar_fn original_minimize_touch_bar = NULL;
static present_touch_bar_fn original_present_touch_bar = NULL;
static present_placed_touch_bar_fn original_present_placed_touch_bar = NULL;
static _Atomic uint64_t transition_generation = 0;

/*
 * MTMR only ships display-brightness and volume sliders.  The preset marks
 * its narrower brightness slider as the keyboard slider; these two method
 * hooks route that one instance to CoreBrightness without starting a helper
 * process for every drag event.
 */
typedef void (*brightness_update_fn)(id, SEL);
typedef void (*brightness_change_fn)(id, SEL, id);
static brightness_update_fn original_brightness_update = NULL;
static brightness_change_fn original_brightness_change = NULL;

static id keyboard_client = NULL;
static unsigned long long keyboard_identifier = 0;
static id keyboard_slider_controller = NULL;
static id display_slider_controller = NULL;
static id main_volume_controller = NULL;
static id panel_volume_controller = NULL;
static id keyboard_button_item = NULL;
static char keyboard_route_key;
static char display_route_key;
static BOOL keyboard_slider_visible = NO;
static BOOL keyboard_slider_latched = NO;
static uint64_t keyboard_slider_last_activity_ns = 0;
static BOOL keyboard_touch_down = NO;
static BOOL keyboard_touch_origin_valid = NO;
static double keyboard_touch_origin_x = 0.0;
static double keyboard_touch_origin_y = 0.0;
static float keyboard_touch_origin_brightness = 0.0f;
static uint64_t keyboard_hold_started_ns = 0;
static unsigned keyboard_hold_moves = 0;
static unsigned keyboard_hold_applied_moves = 0;
static BOOL keyboard_hold_opened = NO;
static int keyboard_hold_open_failure = 0;

static uint64_t monotonic_nanoseconds(void);
static void close_keyboard_slider(void);

static double controller_width(id controller) {
    id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    id view = send_id(controller, sel_registerName("view"));
    if (view == nil) return -1.0;
    id constraints = send_id(view, sel_registerName("constraints"));
    if (constraints == nil) return -1.0;
    unsigned long (*send_count)(id, SEL) =
        (unsigned long (*)(id, SEL))objc_msgSend;
    id (*send_object)(id, SEL, unsigned long) =
        (id (*)(id, SEL, unsigned long))objc_msgSend;
    long (*send_long)(id, SEL) = (long (*)(id, SEL))objc_msgSend;
    double (*send_double)(id, SEL) = (double (*)(id, SEL))objc_msgSend;
    unsigned long count = send_count(constraints, sel_registerName("count"));
    for (unsigned long index = 0; index < count; index++) {
        id constraint = send_object(constraints, sel_registerName("objectAtIndex:"), index);
        if (send_long(constraint, sel_registerName("firstAttribute")) == 7) {
            return send_double(constraint, sel_registerName("constant"));
        }
    }
    return -1.0;
}

static void set_controller_width(id controller, double width) {
    if (controller == nil) return;
    id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    id view = send_id(controller, sel_registerName("view"));
    if (view == nil) return;
    id constraints = send_id(view, sel_registerName("constraints"));
    if (constraints == nil) return;
    unsigned long (*send_count)(id, SEL) =
        (unsigned long (*)(id, SEL))objc_msgSend;
    id (*send_object)(id, SEL, unsigned long) =
        (id (*)(id, SEL, unsigned long))objc_msgSend;
    long (*send_long)(id, SEL) = (long (*)(id, SEL))objc_msgSend;
    void (*send_double)(id, SEL, double) =
        (void (*)(id, SEL, double))objc_msgSend;
    unsigned long count = send_count(constraints, sel_registerName("count"));
    for (unsigned long index = 0; index < count; index++) {
        id constraint = send_object(constraints, sel_registerName("objectAtIndex:"), index);
        if (send_long(constraint, sel_registerName("firstAttribute")) == 7) {
            send_double(constraint, sel_registerName("setConstant:"), width);
            return;
        }
    }
}

static BOOL view_is_keyboard_slider(id controller) {
    if (objc_getAssociatedObject(controller, &keyboard_route_key) != nil) return YES;
    if (objc_getAssociatedObject(controller, &display_route_key) != nil) return NO;
    return controller_width(controller) > 0.0 && controller_width(controller) < 100.0;
}

static BOOL prepare_keyboard_client(void) {
    if (keyboard_client != nil && keyboard_identifier != 0) return YES;
    void *core_brightness = dlopen(
        "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness",
        RTLD_NOW | RTLD_LOCAL);
    if (core_brightness == NULL) return NO;
    Class client_class = objc_getClass("KeyboardBrightnessClient");
    if (client_class == Nil) return NO;
    id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    keyboard_client = send_id((id)client_class, sel_registerName("alloc"));
    keyboard_client = send_id(keyboard_client, sel_registerName("init"));
    if (keyboard_client == nil) return NO;

    id identifiers = send_id(keyboard_client,
                             sel_registerName("copyKeyboardBacklightIDs"));
    unsigned long (*send_count)(id, SEL) =
        (unsigned long (*)(id, SEL))objc_msgSend;
    id (*send_object)(id, SEL, unsigned long) =
        (id (*)(id, SEL, unsigned long))objc_msgSend;
    unsigned long long (*send_ull)(id, SEL) =
        (unsigned long long (*)(id, SEL))objc_msgSend;
    BOOL (*send_builtin)(id, SEL, unsigned long long) =
        (BOOL (*)(id, SEL, unsigned long long))objc_msgSend;
    unsigned long count = identifiers == nil ? 0 :
        send_count(identifiers, sel_registerName("count"));
    for (unsigned long index = 0; index < count; index++) {
        id number = send_object(identifiers, sel_registerName("objectAtIndex:"), index);
        unsigned long long candidate = send_ull(number,
            sel_registerName("unsignedLongLongValue"));
        if (send_builtin(keyboard_client, sel_registerName("isKeyboardBuiltIn:"),
                         candidate)) {
            keyboard_identifier = candidate;
            break;
        }
    }
    if (keyboard_identifier == 0 && count > 0) {
        id first = send_object(identifiers, sel_registerName("objectAtIndex:"), 0);
        keyboard_identifier = send_ull(first,
            sel_registerName("unsignedLongLongValue"));
    }
    return keyboard_identifier != 0;
}

static float keyboard_brightness(void) {
    if (!prepare_keyboard_client()) return 0.5f;
    float (*send_brightness)(id, SEL, unsigned long long) =
        (float (*)(id, SEL, unsigned long long))objc_msgSend;
    float value = send_brightness(keyboard_client,
        sel_registerName("brightnessForKeyboard:"), keyboard_identifier);
    return fmaxf(0.0f, fminf(1.0f, value));
}

static void set_keyboard_brightness(float value) {
    if (!prepare_keyboard_client()) return;
    BOOL (*send_auto)(id, SEL, BOOL, unsigned long long) =
        (BOOL (*)(id, SEL, BOOL, unsigned long long))objc_msgSend;
    BOOL (*send_brightness)(id, SEL, float, unsigned long long) =
        (BOOL (*)(id, SEL, float, unsigned long long))objc_msgSend;
    send_auto(keyboard_client,
              sel_registerName("enableAutoBrightness:forKeyboard:"),
              NO, keyboard_identifier);
    send_brightness(keyboard_client,
                    sel_registerName("setBrightness:forKeyboard:"),
                    fmaxf(0.0f, fminf(1.0f, value)), keyboard_identifier);
}

static void mtmr_update_brightness(id controller, SEL selector) {
    if (!view_is_keyboard_slider(controller)) {
        original_brightness_update(controller, selector);
        return;
    }
    id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    void (*send_float)(id, SEL, float) =
        (void (*)(id, SEL, float))objc_msgSend;
    id slider = send_id(controller, sel_registerName("view"));
    send_float(slider, sel_registerName("setFloatValue:"),
               keyboard_brightness() * 100.0f);
}

static void mtmr_change_brightness(id controller, SEL selector, id sender) {
    if (!view_is_keyboard_slider(controller)) {
        original_brightness_change(controller, selector, sender);
        return;
    }
    long (*send_long)(id, SEL) = (long (*)(id, SEL))objc_msgSend;
    long value = send_long(sender, sel_registerName("intValue"));
    set_keyboard_brightness((float)value / 100.0f);
    if (keyboard_slider_latched) {
        keyboard_slider_last_activity_ns = monotonic_nanoseconds();
    }
}

static void retain_slider_controller(id *storage, id controller) {
    if (*storage == controller) return;
    if (*storage != nil) CFRelease((CFTypeRef)*storage);
    *storage = controller;
    CFRetain((CFTypeRef)controller);
}

static void mark_slider_routing_ready(void) {
    if (keyboard_slider_controller == nil || display_slider_controller == nil) return;
    char path[PATH_MAX];
    const char *home = getenv("HOME");
    if (home == NULL) home = "";
    (void)snprintf(path, sizeof(path),
                   "%s/Library/Application Support/MTMR/clean-preset/slider-routing.ready",
                   home);
    FILE *file = fopen(path, "w");
    if (file != NULL) {
        (void)fprintf(file, "keyboard=%.0f display=%.0f\n",
                      controller_width(keyboard_slider_controller),
                      controller_width(display_slider_controller));
        (void)fclose(file);
    }
}

static void capture_brightness_controller(id controller) {
    if (controller == nil) return;
    const char *class_name = object_getClassName(controller);
    if (class_name == NULL || strstr(class_name, "BrightnessViewController") == NULL) {
        return;
    }
    double width = controller_width(controller);
    if (width > 0.0 && width < 100.0) {
        objc_setAssociatedObject(controller, &keyboard_route_key,
                                 (id)kCFBooleanTrue,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        retain_slider_controller(&keyboard_slider_controller, controller);
        if (original_brightness_update != NULL) {
            mtmr_update_brightness(controller,
                                   sel_registerName("updateBrightnessSlider"));
        }
        set_controller_width(controller, 0.0);
    } else if (width >= 100.0) {
        objc_setAssociatedObject(controller, &display_route_key,
                                 (id)kCFBooleanTrue,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        retain_slider_controller(&display_slider_controller, controller);
        if (original_brightness_update != NULL) {
            original_brightness_update(controller,
                                       sel_registerName("updateBrightnessSlider"));
        }
    }
    mark_slider_routing_ready();
}

/*
 * The player panel used to contain one self-refreshing shell item for every
 * label and control. MTMR executes all of those refreshes on one serial queue,
 * so a single slow probe delayed the whole panel. These marker buttons are now
 * ordinary MTMR buttons. One in-process reader updates all of them from the
 * session cache without spawning a process.
 */
#define MEDIA_SLOT_COUNT 12
#define MEDIA_PART_COUNT 4
#define MAIN_MEDIA_VISIBLE_COUNT 4

enum media_part {
    MEDIA_IDENTITY = 0,
    MEDIA_BACK = 1,
    MEDIA_PLAY = 2,
    MEDIA_FORWARD = 3
};

struct media_state {
    BOOL active;
    char player[16];
    int window_index;
    int tab_index;
    char player_state[16];
    char media_kind[16];
    char title[161];
    char favicon_key[65];
};

struct media_image {
    char player[16];
    id image;
};

struct favicon_image {
    char key[65];
    time_t modified;
    int badge_number;
    id image;
};

typedef id (*custom_item_init_fn)(id, SEL, id);
typedef void (*cell_highlight_fn)(id, SEL, BOOL, CGRect, id);
typedef void (*scroll_wheel_fn)(id, SEL, id);
typedef void (*touches_began_fn)(id, SEL, id);
typedef void (*touches_moved_fn)(id, SEL, id);
typedef void (*touches_cancelled_fn)(id, SEL, id);
typedef void (*touches_ended_fn)(id, SEL, id);
typedef void (*long_press_timer_fn)(id, SEL);
static custom_item_init_fn original_custom_item_init = NULL;
static cell_highlight_fn original_cell_highlight = NULL;
static brightness_change_fn original_volume_change = NULL;
static scroll_wheel_fn original_scroll_wheel = NULL;
static touches_began_fn original_touches_began = NULL;
static touches_moved_fn original_touches_moved = NULL;
static touches_cancelled_fn original_touches_cancelled = NULL;
static touches_ended_fn original_touches_ended = NULL;
static touches_began_fn original_long_touches_began = NULL;
static touches_moved_fn original_long_touches_moved = NULL;
static touches_cancelled_fn original_long_touches_cancelled = NULL;
static touches_ended_fn original_long_touches_ended = NULL;
static long_press_timer_fn original_long_press_timer = NULL;
static id media_buttons[MEDIA_SLOT_COUNT][MEDIA_PART_COUNT] = {{nil}};
static id main_media_buttons[MAIN_MEDIA_VISIBLE_COUNT] = {nil};
static id main_primary_button = nil;
static id main_primary_fallback_image = nil;
static struct media_image media_images[MEDIA_SLOT_COUNT];
static struct favicon_image favicon_images[MEDIA_SLOT_COUNT];
static id status_buttons[4] = {nil, nil, nil, nil};
static id media_audio_status_button = nil;
static id media_close_item = nil;
static BOOL media_panel_active = NO;
static unsigned media_marker_count = 0;
static unsigned main_media_marker_count = 0;
static unsigned media_panel_capture_count = 0;
static uint64_t media_last_activity_ns = 0;
static int buds_optimistic_mode = -1;
static uint64_t buds_optimistic_until_ns = 0;
static SCNetworkConnectionRef xvpn_connection = NULL;

static void note_media_activity(void);
static void render_status_buttons(void);
static uint64_t monotonic_nanoseconds(void);

static void helper_path(char *destination, size_t size, const char *suffix) {
    const char *home = getenv("HOME");
    if (home == NULL) home = "";
    (void)snprintf(destination, size,
                   "%s/Library/Application Support/MTMR/clean-preset/%s",
                   home, suffix);
}

static void write_keyboard_slider_snapshot(void) {
    static BOOL previous_visible = YES;
    static double previous_width = -2.0;
    if (keyboard_slider_controller == nil) return;
    double width = controller_width(keyboard_slider_controller);
    if (previous_visible == keyboard_slider_visible &&
        fabs(previous_width - width) < 0.1) return;
    char path[PATH_MAX];
    char temporary[PATH_MAX];
    helper_path(path, sizeof(path), "keyboard-slider.state");
    (void)snprintf(temporary, sizeof(temporary), "%s.tmp.%d", path, getpid());
    FILE *file = fopen(temporary, "w");
    if (file == NULL) return;
    (void)fprintf(file, "visible=%d width=%.0f\n",
                  keyboard_slider_visible ? 1 : 0, width);
    (void)fclose(file);
    if (rename(temporary, path) == 0) {
        previous_visible = keyboard_slider_visible;
        previous_width = width;
    }
}

static void open_keyboard_slider(void) {
    if (keyboard_slider_controller == nil) {
        keyboard_hold_open_failure = 1;
        return;
    }
    if (keyboard_button_item == nil) {
        keyboard_hold_open_failure = 2;
        return;
    }
    keyboard_hold_open_failure = 0;
    keyboard_slider_visible = YES;
    keyboard_hold_opened = YES;
    keyboard_touch_origin_brightness = keyboard_brightness();
    /* The native slider renders reliably.  Keep the original 36-point button
     * alive so its long-press recognizer continues owning the held finger. */
    set_controller_width(keyboard_button_item, 36.0);
    set_controller_width(keyboard_slider_controller, 128.0);
    mtmr_update_brightness(keyboard_slider_controller,
                           sel_registerName("updateBrightnessSlider"));
    write_keyboard_slider_snapshot();
}

static void show_keyboard_slider(CFNotificationCenterRef center, void *observer,
                                 CFStringRef name, const void *object,
                                 CFDictionaryRef user_info) {
    (void)center; (void)observer; (void)name; (void)object; (void)user_info;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (keyboard_slider_latched && keyboard_slider_visible) {
            close_keyboard_slider();
            return;
        }
        keyboard_slider_latched = YES;
        keyboard_slider_last_activity_ns = monotonic_nanoseconds();
        open_keyboard_slider();
    });
}

static void close_keyboard_slider(void) {
    keyboard_slider_latched = NO;
    keyboard_slider_last_activity_ns = 0;
    if (keyboard_button_item != nil) {
        set_controller_width(keyboard_button_item, 36.0);
    }
    keyboard_slider_visible = NO;
    set_controller_width(keyboard_slider_controller, 0.0);
    write_keyboard_slider_snapshot();
}

static void close_keyboard_slider_if_touch_ended(void) {
    if (keyboard_slider_latched && keyboard_slider_visible) {
        uint64_t now = monotonic_nanoseconds();
        if (keyboard_slider_last_activity_ns > 0 &&
            now >= keyboard_slider_last_activity_ns &&
            now - keyboard_slider_last_activity_ns >= 3 * NSEC_PER_SEC) {
            close_keyboard_slider();
        } else {
            set_controller_width(keyboard_button_item, 36.0);
            set_controller_width(keyboard_slider_controller, 128.0);
            write_keyboard_slider_snapshot();
        }
        return;
    }
    if (keyboard_slider_visible && !keyboard_touch_down) {
        close_keyboard_slider();
    } else if (keyboard_slider_visible) {
        set_controller_width(keyboard_button_item, 36.0);
        set_controller_width(keyboard_slider_controller, 128.0);
        write_keyboard_slider_snapshot();
    } else {
        write_keyboard_slider_snapshot();
    }
}

static void test_keyboard_slider_begin(CFNotificationCenterRef center,
                                       void *observer, CFStringRef name,
                                       const void *object,
                                       CFDictionaryRef user_info) {
    (void)center; (void)observer; (void)name; (void)object; (void)user_info;
    dispatch_async(dispatch_get_main_queue(), ^{
        keyboard_touch_down = YES;
        keyboard_touch_origin_valid = NO;
        open_keyboard_slider();
    });
}

static void test_keyboard_slider_end(CFNotificationCenterRef center,
                                     void *observer, CFStringRef name,
                                     const void *object,
                                     CFDictionaryRef user_info) {
    (void)center; (void)observer; (void)name; (void)object; (void)user_info;
    dispatch_async(dispatch_get_main_queue(), ^{
        keyboard_touch_down = NO;
        keyboard_touch_origin_valid = NO;
        close_keyboard_slider();
    });
}

static BOOL read_saved_audio_name(const char *relative, char *name, size_t size) {
    char path[PATH_MAX];
    helper_path(path, sizeof(path), relative);
    FILE *file = fopen(path, "r");
    if (file == NULL) return NO;
    char *result = fgets(name, (int)size, file);
    (void)fclose(file);
    if (result == NULL) return NO;
    name[strcspn(name, "\r\n")] = '\0';
    return name[0] != '\0';
}

static void write_cached_word(const char *relative, const char *value) {
    char path[PATH_MAX];
    char current[32] = "";
    helper_path(path, sizeof(path), relative);
    FILE *existing = fopen(path, "r");
    if (existing != NULL) {
        (void)fgets(current, sizeof(current), existing);
        (void)fclose(existing);
        current[strcspn(current, "\r\n")] = '\0';
    }
    if (strcmp(current, value) == 0) return;
    char temporary[PATH_MAX];
    (void)snprintf(temporary, sizeof(temporary), "%s.tmp.%d", path, getpid());
    FILE *file = fopen(temporary, "w");
    if (file == NULL) return;
    (void)fprintf(file, "%s\n", value);
    (void)fclose(file);
    (void)chmod(temporary, 0600);
    (void)rename(temporary, path);
}

static void write_xvpn_listener_ready(const char *status) {
    char path[PATH_MAX];
    helper_path(path, sizeof(path), "xvpn-listener.ready");
    FILE *file = fopen(path, "w");
    if (file == NULL) return;
    (void)fprintf(file, "%s\n", status);
    (void)fclose(file);
    (void)chmod(path, 0600);
}

static void sync_xvpn_connection_status(SCNetworkConnectionStatus status) {
    const char *state = NULL;
    if (status == kSCNetworkConnectionConnected ||
        status == kSCNetworkConnectionConnecting) {
        state = "CONNECTED";
    } else if (status == kSCNetworkConnectionDisconnected ||
               status == kSCNetworkConnectionDisconnecting) {
        state = "DISCONNECTED";
    }
    if (state == NULL) return;
    write_cached_word("vpn.state", state);
    dispatch_async(dispatch_get_main_queue(), ^{
        render_status_buttons();
    });
}

static void xvpn_connection_changed(SCNetworkConnectionRef connection,
                                     SCNetworkConnectionStatus status,
                                     void *context) {
    (void)connection;
    (void)context;
    sync_xvpn_connection_status(status);
}

static void install_xvpn_status_listener(void) {
    char path[PATH_MAX];
    char service_id[64] = "";
    helper_path(path, sizeof(path), "xvpn.service-id");
    FILE *file = fopen(path, "r");
    if (file == NULL || fgets(service_id, sizeof(service_id), file) == NULL) {
        if (file != NULL) (void)fclose(file);
        write_xvpn_listener_ready("unavailable");
        return;
    }
    (void)fclose(file);
    service_id[strcspn(service_id, "\r\n")] = '\0';
    if (service_id[0] == '\0') {
        write_xvpn_listener_ready("unavailable");
        return;
    }

    CFStringRef identifier = CFStringCreateWithCString(
        kCFAllocatorDefault, service_id, kCFStringEncodingUTF8);
    if (identifier == NULL) {
        write_xvpn_listener_ready("invalid-service-id");
        return;
    }
    SCNetworkConnectionContext context = {0, NULL, NULL, NULL, NULL};
    xvpn_connection = SCNetworkConnectionCreateWithServiceID(
        kCFAllocatorDefault, identifier, xvpn_connection_changed, &context);
    CFRelease(identifier);
    if (xvpn_connection == NULL ||
        !SCNetworkConnectionScheduleWithRunLoop(
            xvpn_connection, CFRunLoopGetMain(), kCFRunLoopCommonModes)) {
        if (xvpn_connection != NULL) {
            CFRelease(xvpn_connection);
            xvpn_connection = NULL;
        }
        write_xvpn_listener_ready("schedule-failed");
        return;
    }

    sync_xvpn_connection_status(SCNetworkConnectionGetStatus(xvpn_connection));
    write_xvpn_listener_ready("ready");
}

static void write_xvpn_ui_result(const char *result) {
    char path[PATH_MAX];
    helper_path(path, sizeof(path), "xvpn-ui-action.last");
    FILE *file = fopen(path, "w");
    if (file == NULL) return;
    (void)fprintf(file, "%s\n", result);
    (void)fclose(file);
    (void)chmod(path, 0600);
}

static void post_xvpn_mouse_click(pid_t process_id, CGPoint point) {
    (void)process_id;
    CGEventRef move = CGEventCreateMouseEvent(
        NULL, kCGEventMouseMoved, point, kCGMouseButtonLeft);
    CGEventRef down = CGEventCreateMouseEvent(
        NULL, kCGEventLeftMouseDown, point, kCGMouseButtonLeft);
    CGEventRef up = CGEventCreateMouseEvent(
        NULL, kCGEventLeftMouseUp, point, kCGMouseButtonLeft);
    if (move == NULL || down == NULL || up == NULL) {
        if (move != NULL) CFRelease(move);
        if (down != NULL) CFRelease(down);
        if (up != NULL) CFRelease(up);
        write_xvpn_ui_result("event-create-failed");
        return;
    }
    CGEventPost(kCGHIDEventTap, move);
    CGEventPost(kCGHIDEventTap, down);
    CGEventPost(kCGHIDEventTap, up);
    CFRelease(move);
    CFRelease(down);
    CFRelease(up);
    write_xvpn_ui_result("clicked");
}

static BOOL xvpn_ax_string_equals(AXUIElementRef element,
                                  CFStringRef attribute,
                                  CFStringRef expected) {
    CFTypeRef value = NULL;
    AXError error = AXUIElementCopyAttributeValue(element, attribute, &value);
    BOOL matches =
        error == kAXErrorSuccess && value != NULL &&
        CFGetTypeID(value) == CFStringGetTypeID() &&
        CFStringCompare((CFStringRef)value, expected,
                        kCFCompareCaseInsensitive) == kCFCompareEqualTo;
    if (value != NULL) CFRelease(value);
    return matches;
}

static BOOL xvpn_ax_supports_press(AXUIElementRef element) {
    CFArrayRef actions = NULL;
    AXError error = AXUIElementCopyActionNames(element, &actions);
    BOOL supports =
        error == kAXErrorSuccess && actions != NULL &&
        CFArrayContainsValue(actions, CFRangeMake(0, CFArrayGetCount(actions)),
                             kAXPressAction);
    if (actions != NULL) CFRelease(actions);
    return supports;
}

static AXUIElementRef find_xvpn_connect_control(AXUIElementRef element,
                                                unsigned depth,
                                                unsigned *budget) {
    if (element == NULL || budget == NULL || *budget == 0 || depth > 20) {
        return NULL;
    }
    (*budget)--;
    BOOL named_connect =
        xvpn_ax_string_equals(element, kAXTitleAttribute, CFSTR("Connect")) ||
        xvpn_ax_string_equals(element, kAXDescriptionAttribute, CFSTR("Connect")) ||
        xvpn_ax_string_equals(element, kAXValueAttribute, CFSTR("Connect"));
    if (named_connect && xvpn_ax_supports_press(element)) {
        CFRetain(element);
        return element;
    }

    CFTypeRef children_value = NULL;
    AXError error = AXUIElementCopyAttributeValue(
        element, kAXChildrenAttribute, &children_value);
    if (error != kAXErrorSuccess || children_value == NULL ||
        CFGetTypeID(children_value) != CFArrayGetTypeID()) {
        if (children_value != NULL) CFRelease(children_value);
        return NULL;
    }
    CFArrayRef children = (CFArrayRef)children_value;
    AXUIElementRef match = NULL;
    CFIndex count = CFArrayGetCount(children);
    for (CFIndex index = 0; index < count && match == NULL && *budget > 0; index++) {
        CFTypeRef child = CFArrayGetValueAtIndex(children, index);
        if (child == NULL || CFGetTypeID(child) != AXUIElementGetTypeID()) continue;
        match = find_xvpn_connect_control((AXUIElementRef)child,
                                          depth + 1, budget);
    }
    CFRelease(children_value);
    return match;
}

static void attempt_xvpn_window_click(pid_t process_id,
                                      unsigned attempts_remaining) {
    AXUIElementRef app_element = AXUIElementCreateApplication(process_id);
    CFTypeRef windows_value = NULL;
    AXError windows_error = AXUIElementCopyAttributeValue(
        app_element, kAXWindowsAttribute, &windows_value);
    BOOL window_available =
        windows_error == kAXErrorSuccess && windows_value != NULL &&
        CFGetTypeID(windows_value) == CFArrayGetTypeID() &&
        CFArrayGetCount((CFArrayRef)windows_value) > 0;
    if (!window_available) {
        if (windows_value != NULL) CFRelease(windows_value);
        CFRelease(app_element);
        if (attempts_remaining > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         100 * NSEC_PER_MSEC),
                           dispatch_get_main_queue(), ^{
                attempt_xvpn_window_click(process_id, attempts_remaining - 1);
            });
        } else {
            write_xvpn_ui_result("window-unavailable");
        }
        return;
    }

    AXUIElementRef window = (AXUIElementRef)CFArrayGetValueAtIndex(
        (CFArrayRef)windows_value, 0);
    CFRetain(window);
    CFTypeRef position_value = NULL;
    CFTypeRef size_value = NULL;
    CGPoint position = CGPointZero;
    CGSize size = CGSizeZero;
    AXError position_error = AXUIElementCopyAttributeValue(
        window, kAXPositionAttribute, &position_value);
    AXError size_error = AXUIElementCopyAttributeValue(
        window, kAXSizeAttribute, &size_value);
    BOOL geometry_ok =
        position_error == kAXErrorSuccess && size_error == kAXErrorSuccess &&
        position_value != NULL && size_value != NULL &&
        AXValueGetValue((AXValueRef)position_value,
                        kAXValueCGPointType, &position) &&
        AXValueGetValue((AXValueRef)size_value,
                        kAXValueCGSizeType, &size) &&
        size.width > 500.0 && size.height > 400.0;
    if (position_value != NULL) CFRelease(position_value);
    if (size_value != NULL) CFRelease(size_value);
    CFRelease(windows_value);
    CFRelease(app_element);
    if (!geometry_ok) {
        CFRelease(window);
        if (attempts_remaining > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         100 * NSEC_PER_MSEC),
                           dispatch_get_main_queue(), ^{
                attempt_xvpn_window_click(process_id, attempts_remaining - 1);
            });
        } else {
            write_xvpn_ui_result("invalid-window-geometry");
        }
        return;
    }

    unsigned search_budget = 512;
    AXUIElementRef connect_control = find_xvpn_connect_control(
        window, 0, &search_budget);
    if (connect_control != NULL) {
        CFTypeRef button_position_value = NULL;
        CFTypeRef button_size_value = NULL;
        CGPoint button_position = CGPointZero;
        CGSize button_size = CGSizeZero;
        AXError button_position_error = AXUIElementCopyAttributeValue(
            connect_control, kAXPositionAttribute, &button_position_value);
        AXError button_size_error = AXUIElementCopyAttributeValue(
            connect_control, kAXSizeAttribute, &button_size_value);
        BOOL button_geometry_ok =
            button_position_error == kAXErrorSuccess &&
            button_size_error == kAXErrorSuccess &&
            button_position_value != NULL && button_size_value != NULL &&
            AXValueGetValue((AXValueRef)button_position_value,
                            kAXValueCGPointType, &button_position) &&
            AXValueGetValue((AXValueRef)button_size_value,
                            kAXValueCGSizeType, &button_size) &&
            button_size.width > 20.0 && button_size.height > 10.0;
        if (button_position_value != NULL) CFRelease(button_position_value);
        if (button_size_value != NULL) CFRelease(button_size_value);
        CFRelease(connect_control);
        if (button_geometry_ok) {
            CGPoint button_center = CGPointMake(
                button_position.x + button_size.width / 2.0,
                button_position.y + button_size.height / 2.0);
            post_xvpn_mouse_click(process_id, button_center);
            CFRelease(window);
            return;
        }
    }

    /* X-VPN 77's single Connect/Disconnect control is fixed in the lower
     * right pane. Window readiness is checked without walking descendants;
     * exactly one click is posted after valid geometry becomes available. */
    CGPoint click_point = CGPointMake(
        position.x + size.width * 0.76,
        position.y + size.height - 116.0);
    post_xvpn_mouse_click(process_id, click_point);
    CFRelease(window);
}

static void perform_xvpn_ui_toggle(CFNotificationCenterRef center,
                                   void *observer, CFStringRef name,
                                   const void *object,
                                   CFDictionaryRef user_info) {
    (void)center; (void)observer; (void)name; (void)object; (void)user_info;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!AXIsProcessTrusted()) {
            write_xvpn_ui_result("accessibility-denied");
            return;
        }

        id (*send_id_arg)(id, SEL, id) = (id (*)(id, SEL, id))objc_msgSend;
        unsigned long (*send_count)(id, SEL) =
            (unsigned long (*)(id, SEL))objc_msgSend;
        id (*send_object)(id, SEL, unsigned long) =
            (id (*)(id, SEL, unsigned long))objc_msgSend;
        int (*send_pid)(id, SEL) = (int (*)(id, SEL))objc_msgSend;
        id applications = send_id_arg(
            (id)objc_getClass("NSRunningApplication"),
            sel_registerName("runningApplicationsWithBundleIdentifier:"),
            (id)CFSTR("com.mac.xvpn"));
        if (applications == nil ||
            send_count(applications, sel_registerName("count")) == 0) {
            write_xvpn_ui_result("app-not-running");
            return;
        }
        id application = send_object(applications,
                                     sel_registerName("objectAtIndex:"), 0);
        pid_t process_id = (pid_t)send_pid(application,
                                           sel_registerName("processIdentifier"));
        if (process_id <= 0) {
            write_xvpn_ui_result("invalid-pid");
            return;
        }
        attempt_xvpn_window_click(process_id, 50);
    });
}

static BOOL core_audio_device_named_available(const char *wanted_name) {
    AudioObjectPropertyAddress devices_address = {
        kAudioHardwarePropertyDevices,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject,
                                       &devices_address, 0, NULL,
                                       &size) != noErr ||
        size < sizeof(AudioDeviceID)) return NO;
    AudioDeviceID *devices = malloc(size);
    if (devices == NULL) return NO;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &devices_address,
                                   0, NULL, &size, devices) != noErr) {
        free(devices);
        return NO;
    }
    AudioObjectPropertyAddress name_address = {
        kAudioObjectPropertyName,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    BOOL found = NO;
    UInt32 count = size / sizeof(AudioDeviceID);
    for (UInt32 index = 0; index < count && !found; index++) {
        CFStringRef device_name = NULL;
        UInt32 name_size = sizeof(device_name);
        if (AudioObjectGetPropertyData(devices[index], &name_address, 0, NULL,
                                       &name_size, &device_name) != noErr ||
            device_name == NULL) continue;
        char name[256] = "";
        BOOL converted = CFStringGetCString(device_name, name, sizeof(name),
                                             kCFStringEncodingUTF8);
        CFRelease(device_name);
        if (converted && strcmp(name, wanted_name) == 0) found = YES;
    }
    free(devices);
    return found;
}

static void sync_earbud_availability_from_core_audio(void) {
    char earbuds_name[256] = "";
    if (!read_saved_audio_name("earbuds.name", earbuds_name,
                               sizeof(earbuds_name))) return;
    write_cached_word("earbuds.state",
                      core_audio_device_named_available(earbuds_name)
                          ? "AVAILABLE" : "UNAVAILABLE");
}

static void sync_audio_state_from_core_audio(void) {
    AudioObjectPropertyAddress default_address = {
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    AudioDeviceID device = kAudioObjectUnknown;
    UInt32 size = sizeof(device);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &default_address,
                                   0, NULL, &size, &device) != noErr ||
        device == kAudioObjectUnknown) return;

    AudioObjectPropertyAddress name_address = {
        kAudioObjectPropertyName,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    CFStringRef device_name = NULL;
    size = sizeof(device_name);
    if (AudioObjectGetPropertyData(device, &name_address, 0, NULL,
                                   &size, &device_name) != noErr ||
        device_name == NULL) return;
    char current_name[256] = "";
    BOOL converted = CFStringGetCString(device_name, current_name,
                                         sizeof(current_name),
                                         kCFStringEncodingUTF8);
    CFRelease(device_name);
    if (!converted) return;

    char earbuds_name[256] = "";
    char speakers_name[256] = "";
    if (!read_saved_audio_name("earbuds.name", earbuds_name,
                               sizeof(earbuds_name)) ||
        !read_saved_audio_name("speakers.name", speakers_name,
                               sizeof(speakers_name))) return;
    const char *state = NULL;
    if (strcmp(current_name, earbuds_name) == 0) state = "EARBUDS";
    else if (strcmp(current_name, speakers_name) == 0) state = "SPEAKERS";
    if (state == NULL) return;

    write_cached_word("audio.state", state);
}

static BOOL default_output_volume(AudioDeviceID *device_out, Float32 *volume_out) {
    AudioObjectPropertyAddress default_address = {
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    AudioDeviceID device = kAudioObjectUnknown;
    UInt32 size = sizeof(device);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &default_address,
                                   0, NULL, &size, &device) != noErr ||
        device == kAudioObjectUnknown) return NO;

    AudioObjectPropertyAddress volume_address = {
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        kAudioDevicePropertyScopeOutput,
        kAudioObjectPropertyElementMain
    };
    Float32 volume = 0.0f;
    size = sizeof(volume);
    if (AudioObjectGetPropertyData(device, &volume_address, 0, NULL,
                                   &size, &volume) != noErr) {
        volume_address.mSelector = kAudioDevicePropertyVolumeScalar;
        size = sizeof(volume);
        if (AudioObjectGetPropertyData(device, &volume_address, 0, NULL,
                                       &size, &volume) != noErr) return NO;
    }
    *device_out = device;
    *volume_out = fmaxf(0.0f, fminf(1.0f, volume));
    return YES;
}

static void set_volume_controller_value(id controller, Float32 volume) {
    if (controller == nil) return;
    id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    void (*send_float)(id, SEL, float) =
        (void (*)(id, SEL, float))objc_msgSend;
    id slider = send_id(controller, sel_registerName("view"));
    if (slider != nil) {
        send_float(slider, sel_registerName("setFloatValue:"), volume * 100.0f);
    }
}

static double volume_controller_value(id controller) {
    if (controller == nil) return -1.0;
    id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    float (*send_float)(id, SEL) = (float (*)(id, SEL))objc_msgSend;
    id slider = send_id(controller, sel_registerName("view"));
    if (slider == nil) return -1.0;
    return send_float(slider, sel_registerName("floatValue"));
}

static void write_volume_sync_snapshot(AudioDeviceID device, Float32 volume) {
    char path[PATH_MAX];
    char temporary[PATH_MAX];
    helper_path(path, sizeof(path), "volume-sync.state");
    (void)snprintf(temporary, sizeof(temporary), "%s.tmp.%d", path, getpid());
    FILE *file = fopen(temporary, "w");
    if (file == NULL) return;
    (void)fprintf(file,
                  "device=%u volume=%.4f main_width=%.0f main_value=%.1f "
                  "panel_width=%.0f panel_value=%.1f\n",
                  device, volume,
                  controller_width(main_volume_controller),
                  volume_controller_value(main_volume_controller),
                  controller_width(panel_volume_controller),
                  volume_controller_value(panel_volume_controller));
    (void)fclose(file);
    (void)rename(temporary, path);
}

static void sync_volume_sliders_from_default_output(void) {
    AudioDeviceID device = kAudioObjectUnknown;
    Float32 volume = 0.0f;
    if (!default_output_volume(&device, &volume)) return;
    set_volume_controller_value(main_volume_controller, volume);
    set_volume_controller_value(panel_volume_controller, volume);
    write_volume_sync_snapshot(device, volume);
}

static void capture_volume_controller(id controller) {
    if (controller == nil) return;
    const char *class_name = object_getClassName(controller);
    if (class_name == NULL || strstr(class_name, "VolumeViewController") == NULL) {
        return;
    }
    double width = controller_width(controller);
    id *storage = width >= 135.0 ? &panel_volume_controller : &main_volume_controller;
    retain_slider_controller(storage, controller);
    sync_volume_sliders_from_default_output();
    if (main_volume_controller != nil) {
        char path[PATH_MAX];
        helper_path(path, sizeof(path), "volume-sync.ready");
        FILE *file = fopen(path, "w");
        if (file != NULL) {
            (void)fputs("ready\n", file);
            (void)fclose(file);
        }
    }
}

static void sync_volume_after_route_change(void) {
    sync_volume_sliders_from_default_output();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        sync_volume_sliders_from_default_output();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        sync_volume_sliders_from_default_output();
    });
}

static void install_audio_output_listener(void) {
    AudioObjectPropertyAddress address = {
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    sync_audio_state_from_core_audio();
    sync_earbud_availability_from_core_audio();
    sync_volume_after_route_change();
    OSStatus default_status = AudioObjectAddPropertyListenerBlock(
        kAudioObjectSystemObject, &address, dispatch_get_main_queue(),
        ^(UInt32 count, const AudioObjectPropertyAddress *addresses) {
            (void)count;
            (void)addresses;
            sync_audio_state_from_core_audio();
            sync_earbud_availability_from_core_audio();
            sync_volume_after_route_change();
            render_status_buttons();
        });
    AudioObjectPropertyAddress devices_address = {
        kAudioHardwarePropertyDevices,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    OSStatus devices_status = AudioObjectAddPropertyListenerBlock(
        kAudioObjectSystemObject, &devices_address, dispatch_get_main_queue(),
        ^(UInt32 count, const AudioObjectPropertyAddress *addresses) {
            (void)count;
            (void)addresses;
            sync_earbud_availability_from_core_audio();
            sync_audio_state_from_core_audio();
            sync_volume_after_route_change();
            render_status_buttons();
        });
    if (default_status != noErr || devices_status != noErr) return;
    char path[PATH_MAX];
    helper_path(path, sizeof(path), "audio-listener.ready");
    FILE *file = fopen(path, "w");
    if (file != NULL) {
        (void)fputs("ready\n", file);
        (void)fclose(file);
    }
}

static void mark_main_media_ready_if_complete(void) {
    if (main_media_marker_count != MAIN_MEDIA_VISIBLE_COUNT ||
        main_primary_button == nil ||
        main_primary_fallback_image == nil) return;
    char ready_path[PATH_MAX];
    helper_path(ready_path, sizeof(ready_path), "main-media.ready");
    FILE *ready_file = fopen(ready_path, "w");
    if (ready_file != NULL) {
        (void)fputs("ready\n", ready_file);
        (void)fclose(ready_file);
    }
}

static void write_main_primary_mapping(int slot) {
    static int mapped_slot = -2;
    if (mapped_slot == slot) return;
    char path[PATH_MAX];
    char temporary[PATH_MAX];
    helper_path(path, sizeof(path), "media-cache/main-primary.slot");
    (void)snprintf(temporary, sizeof(temporary), "%s.tmp.%d", path, getpid());
    FILE *file = fopen(temporary, "w");
    if (file == NULL) return;
    if (slot >= 0) (void)fprintf(file, "%d\n", slot + 1);
    (void)fclose(file);
    if (rename(temporary, path) == 0) mapped_slot = slot;
}

static void write_main_secondary_mapping(int position, int slot) {
    static int mapped_slots[MAIN_MEDIA_VISIBLE_COUNT] = {-2, -2, -2, -2};
    if (position < 0 || position >= MAIN_MEDIA_VISIBLE_COUNT ||
        mapped_slots[position] == slot) return;
    char relative[64];
    char path[PATH_MAX];
    char temporary[PATH_MAX];
    (void)snprintf(relative, sizeof(relative),
                   "media-cache/main-secondary-%d.slot", position + 1);
    helper_path(path, sizeof(path), relative);
    (void)snprintf(temporary, sizeof(temporary), "%s.tmp.%d", path, getpid());
    FILE *file = fopen(temporary, "w");
    if (file == NULL) return;
    if (slot >= 0) (void)fprintf(file, "%d\n", slot + 1);
    (void)fclose(file);
    if (rename(temporary, path) == 0) mapped_slots[position] = slot;
}

static id string_from_utf8(const char *text) {
    id (*send_string)(id, SEL, const char *) =
        (id (*)(id, SEL, const char *))objc_msgSend;
    return send_string((id)objc_getClass("NSString"),
                       sel_registerName("stringWithUTF8String:"), text);
}

static void set_media_button_title(id item, const char *title) {
    if (item == nil) return;
    id (*send_get)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    void (*send_id)(id, SEL, id) = (void (*)(id, SEL, id))objc_msgSend;
    id button = send_get(item, sel_registerName("view"));
    if (button != nil) {
        id current = send_get(button, sel_registerName("title"));
        const char *(*send_utf8)(id, SEL) =
            (const char *(*)(id, SEL))objc_msgSend;
        const char *current_text = current == nil ? NULL :
            send_utf8(current, sel_registerName("UTF8String"));
        if (current_text != NULL && strcmp(current_text, title) == 0) return;
        send_id(button, sel_registerName("setTitle:"), string_from_utf8(title));
    }
}

static void set_media_button_image(id item, id image) {
    if (item == nil) return;
    id (*send_get)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    void (*send_id)(id, SEL, id) = (void (*)(id, SEL, id))objc_msgSend;
    id button = send_get(item, sel_registerName("view"));
    if (button != nil && send_get(button, sel_registerName("image")) != image) {
        send_id(button, sel_registerName("setImage:"), image);
    }
}

static void set_media_button_width(id item, double width) {
    if (item == nil) return;
    id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    id view = send_id(item, sel_registerName("view"));
    if (view == nil) return;
    id constraints = send_id(view, sel_registerName("constraints"));
    if (constraints == nil) return;
    unsigned long (*send_count)(id, SEL) =
        (unsigned long (*)(id, SEL))objc_msgSend;
    id (*send_object)(id, SEL, unsigned long) =
        (id (*)(id, SEL, unsigned long))objc_msgSend;
    long (*send_long)(id, SEL) = (long (*)(id, SEL))objc_msgSend;
    double (*send_get_double)(id, SEL) =
        (double (*)(id, SEL))objc_msgSend;
    void (*send_double)(id, SEL, double) =
        (void (*)(id, SEL, double))objc_msgSend;
    unsigned long count = send_count(constraints, sel_registerName("count"));
    for (unsigned long index = 0; index < count; index++) {
        id constraint = send_object(constraints, sel_registerName("objectAtIndex:"), index);
        if (send_long(constraint, sel_registerName("firstAttribute")) == 7) {
            double current = send_get_double(constraint, sel_registerName("constant"));
            if (fabs(current - width) >= 0.1) {
                send_double(constraint, sel_registerName("setConstant:"), width);
            }
            return;
        }
    }
}

static double media_button_width(id item) {
    if (item == nil) return -1.0;
    id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    id view = send_id(item, sel_registerName("view"));
    if (view == nil) return -1.0;
    id constraints = send_id(view, sel_registerName("constraints"));
    if (constraints == nil) return -1.0;
    unsigned long (*send_count)(id, SEL) =
        (unsigned long (*)(id, SEL))objc_msgSend;
    id (*send_object)(id, SEL, unsigned long) =
        (id (*)(id, SEL, unsigned long))objc_msgSend;
    long (*send_long)(id, SEL) = (long (*)(id, SEL))objc_msgSend;
    double (*send_double)(id, SEL) = (double (*)(id, SEL))objc_msgSend;
    unsigned long count = send_count(constraints, sel_registerName("count"));
    for (unsigned long index = 0; index < count; index++) {
        id constraint = send_object(constraints, sel_registerName("objectAtIndex:"), index);
        if (send_long(constraint, sel_registerName("firstAttribute")) == 7) {
            return send_double(constraint, sel_registerName("constant"));
        }
    }
    return -1.0;
}

static double media_button_image_width(id item) {
    if (item == nil) return -1.0;
    id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    id view = send_id(item, sel_registerName("view"));
    if (view == nil) return -1.0;
    id image = send_id(view, sel_registerName("image"));
    if (image == nil) return 0.0;
    CGSize (*send_size)(id, SEL) = (CGSize (*)(id, SEL))objc_msgSend;
    return send_size(image, sel_registerName("size")).width;
}

static void write_runtime_layout_snapshot(int primary_slot,
                                          const int *secondary_slots) {
    static char previous[512] = "";
    char snapshot[512];
    (void)snprintf(
        snapshot, sizeof(snapshot),
        "panel=%d primary=%d primary_width=%.0f fallback_width=%.0f "
        "secondary=%d,%d,%d,%d secondary_widths=%.0f,%.0f,%.0f,%.0f "
        "image_widths=%.0f,%.0f,%.0f,%.0f,%.0f,%.0f\n",
        media_panel_active ? 1 : 0,
        primary_slot >= 0 ? primary_slot + 1 : 0,
        media_button_width(main_primary_button),
        0.0,
        secondary_slots[0] >= 0 ? secondary_slots[0] + 1 : 0,
        secondary_slots[1] >= 0 ? secondary_slots[1] + 1 : 0,
        secondary_slots[2] >= 0 ? secondary_slots[2] + 1 : 0,
        secondary_slots[3] >= 0 ? secondary_slots[3] + 1 : 0,
        media_button_width(main_media_buttons[0]),
        media_button_width(main_media_buttons[1]),
        media_button_width(main_media_buttons[2]),
        media_button_width(main_media_buttons[3]),
        media_button_image_width(main_primary_button),
        0.0,
        media_button_image_width(main_media_buttons[0]),
        media_button_image_width(main_media_buttons[1]),
        media_button_image_width(main_media_buttons[2]),
        media_button_image_width(main_media_buttons[3]));
    if (strcmp(snapshot, previous) == 0) return;

    char path[PATH_MAX];
    char temporary[PATH_MAX];
    helper_path(path, sizeof(path), "media-cache/runtime-layout.state");
    (void)snprintf(temporary, sizeof(temporary), "%s.tmp.%d", path, getpid());
    FILE *file = fopen(temporary, "w");
    if (file == NULL) return;
    (void)fputs(snapshot, file);
    (void)fclose(file);
    if (rename(temporary, path) == 0) {
        (void)snprintf(previous, sizeof(previous), "%s", snapshot);
    }
}

static void write_runtime_panel_snapshot(const struct media_state *states) {
    static char previous[1536] = "";
    char snapshot[1536] = "";
    size_t used = 0;
    int active_count = 0;
    for (int slot = 0; slot < MEDIA_SLOT_COUNT; slot++) {
        if (states[slot].active) active_count++;
    }
    int count = snprintf(snapshot, sizeof(snapshot), "active=%d", active_count);
    if (count < 0) return;
    used = (size_t)count;
    for (int slot = 0; slot < MEDIA_SLOT_COUNT && used < sizeof(snapshot); slot++) {
        if (!states[slot].active) continue;
        count = snprintf(
            snapshot + used, sizeof(snapshot) - used,
            " slot%d=%s/%s/%.0f,%.0f,%.0f,%.0f",
            slot + 1, states[slot].media_kind, states[slot].player_state,
            media_button_width(media_buttons[slot][MEDIA_IDENTITY]),
            media_button_width(media_buttons[slot][MEDIA_BACK]),
            media_button_width(media_buttons[slot][MEDIA_PLAY]),
            media_button_width(media_buttons[slot][MEDIA_FORWARD]));
        if (count < 0 || (size_t)count >= sizeof(snapshot) - used) break;
        used += (size_t)count;
    }
    if (used + 1 < sizeof(snapshot)) {
        snapshot[used++] = '\n';
        snapshot[used] = '\0';
    }
    if (strcmp(snapshot, previous) == 0) return;
    char path[PATH_MAX];
    char temporary[PATH_MAX];
    helper_path(path, sizeof(path), "media-cache/runtime-panel.state");
    (void)snprintf(temporary, sizeof(temporary), "%s.tmp.%d", path, getpid());
    FILE *file = fopen(temporary, "w");
    if (file == NULL) return;
    (void)fputs(snapshot, file);
    (void)fclose(file);
    if (rename(temporary, path) == 0) {
        (void)snprintf(previous, sizeof(previous), "%s", snapshot);
    }
}

static void normalize_media_image_size(id image) {
    if (image == nil) return;
    void (*send_size)(id, SEL, CGSize) =
        (void (*)(id, SEL, CGSize))objc_msgSend;
    send_size(image, sel_registerName("setSize:"), CGSizeMake(24.0, 24.0));
}

static id image_for_player(const char *player) {
    for (int index = 0; index < MEDIA_SLOT_COUNT; index++) {
        if (media_images[index].image != nil &&
            strcmp(media_images[index].player, player) == 0) {
            return media_images[index].image;
        }
    }

    int empty_index = -1;
    for (int index = 0; index < MEDIA_SLOT_COUNT; index++) {
        if (media_images[index].image == nil) {
            empty_index = index;
            break;
        }
    }
    if (empty_index < 0) return nil;

    char relative[64];
    char path[PATH_MAX];
    (void)snprintf(relative, sizeof(relative), "%s-app.png", player);
    helper_path(path, sizeof(path), relative);
    id path_string = string_from_utf8(path);
    id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    id (*send_id_arg)(id, SEL, id) = (id (*)(id, SEL, id))objc_msgSend;
    id allocation = send_id((id)objc_getClass("NSImage"), sel_registerName("alloc"));
    id image = send_id_arg(allocation, sel_registerName("initWithContentsOfFile:"),
                           path_string);
    if (image == nil) return nil;
    normalize_media_image_size(image);
    (void)snprintf(media_images[empty_index].player,
                   sizeof(media_images[empty_index].player), "%s", player);
    media_images[empty_index].image = image;
    return image;
}

static id create_badged_favicon(const char *path, int badge_number) {
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(
        kCFAllocatorDefault, (const UInt8 *)path, (CFIndex)strlen(path), false);
    if (url == NULL) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithURL(url, NULL);
    CFRelease(url);
    if (source == NULL) return nil;
    CGImageRef base_image = CGImageSourceCreateImageAtIndex(source, 0, NULL);
    CFRelease(source);
    if (base_image == NULL) return nil;

    const size_t pixels = 56;
    CGColorSpaceRef color_space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(
        NULL, pixels, pixels, 8, 0, color_space,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(color_space);
    if (context == NULL) {
        CGImageRelease(base_image);
        return nil;
    }
    CGContextDrawImage(context, CGRectMake(0, 0, pixels, pixels), base_image);
    CGImageRelease(base_image);

    CGRect badge_rect = CGRectMake(34.0, 0.0, 22.0, 22.0);
    CGContextSetRGBFillColor(context, 0.05, 0.05, 0.05, 0.92);
    CGContextFillEllipseInRect(context, badge_rect);
    CGContextSetRGBStrokeColor(context, 1.0, 1.0, 1.0, 0.95);
    CGContextSetLineWidth(context, 1.5);
    CGContextStrokeEllipseInRect(context, CGRectInset(badge_rect, 0.75, 0.75));

    char number_text[4];
    (void)snprintf(number_text, sizeof(number_text), "%d", badge_number);
    CFStringRef number = CFStringCreateWithCString(
        kCFAllocatorDefault, number_text, kCFStringEncodingUTF8);
    CTFontRef font = CTFontCreateWithName(CFSTR("Helvetica-Bold"),
                                         badge_number >= 10 ? 11.0 : 13.0, NULL);
    CGColorRef white = CGColorCreateGenericRGB(1.0, 1.0, 1.0, 1.0);
    const void *attribute_keys[] = {kCTFontAttributeName,
                                    kCTForegroundColorAttributeName};
    const void *attribute_values[] = {font, white};
    CFDictionaryRef attributes = CFDictionaryCreate(
        kCFAllocatorDefault, attribute_keys, attribute_values, 2,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFAttributedStringRef attributed = CFAttributedStringCreate(
        kCFAllocatorDefault, number, attributes);
    CTLineRef line = CTLineCreateWithAttributedString(attributed);
    CGRect text_bounds = CTLineGetBoundsWithOptions(line,
        kCTLineBoundsUseGlyphPathBounds);
    const CGFloat center_x = CGRectGetMidX(badge_rect);
    const CGFloat center_y = CGRectGetMidY(badge_rect);
    CGContextSetTextPosition(context,
        center_x - CGRectGetMidX(text_bounds),
        center_y - CGRectGetMidY(text_bounds));
    CTLineDraw(line, context);

    CFRelease(line);
    CFRelease(attributed);
    CFRelease(attributes);
    CGColorRelease(white);
    CFRelease(font);
    CFRelease(number);

    CGImageRef composed_image = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    if (composed_image == NULL) return nil;
    id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    id (*send_image_size)(id, SEL, CGImageRef, CGSize) =
        (id (*)(id, SEL, CGImageRef, CGSize))objc_msgSend;
    id allocation = send_id((id)objc_getClass("NSImage"), sel_registerName("alloc"));
    id image = send_image_size(allocation, sel_registerName("initWithCGImage:size:"),
                               composed_image, CGSizeMake(24.0, 24.0));
    CGImageRelease(composed_image);
    return image;
}

static id image_for_favicon(int slot, const char *key, int badge_number) {
    if (slot < 0 || slot >= MEDIA_SLOT_COUNT || strlen(key) != 64 ||
        strspn(key, "0123456789abcdef") != 64) return nil;

    char relative[128];
    char path[PATH_MAX];
    (void)snprintf(relative, sizeof(relative), "media-cache/favicons/%s.png", key);
    helper_path(path, sizeof(path), relative);
    struct stat info = {0};
    if (stat(path, &info) != 0 || info.st_size <= 0) return nil;

    struct favicon_image *cached = &favicon_images[slot];
    if (cached->image != nil && strcmp(cached->key, key) == 0 &&
        cached->modified == info.st_mtimespec.tv_sec &&
        cached->badge_number == badge_number) {
        return cached->image;
    }

    id image = nil;
    if (badge_number > 0) {
        image = create_badged_favicon(path, badge_number);
    } else {
        id path_string = string_from_utf8(path);
        id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
        id (*send_id_arg)(id, SEL, id) = (id (*)(id, SEL, id))objc_msgSend;
        id allocation = send_id((id)objc_getClass("NSImage"),
                                sel_registerName("alloc"));
        image = send_id_arg(allocation,
                            sel_registerName("initWithContentsOfFile:"), path_string);
    }
    if (image == nil) return nil;
    normalize_media_image_size(image);
    if (cached->image != nil) CFRelease((CFTypeRef)cached->image);
    (void)snprintf(cached->key, sizeof(cached->key), "%s", key);
    cached->modified = info.st_mtimespec.tv_sec;
    cached->badge_number = badge_number;
    cached->image = image;
    return image;
}

static id image_for_media_state(int slot, const struct media_state *state,
                                int badge_number) {
    if ((strcmp(state->player, "chrome") == 0 ||
         strcmp(state->player, "brave") == 0 ||
         strcmp(state->player, "arc") == 0 ||
         strcmp(state->player, "safari") == 0 ||
         strcmp(state->player, "zen") == 0) && state->favicon_key[0] != '\0') {
        id favicon = image_for_favicon(slot, state->favicon_key, badge_number);
        if (favicon != nil) return favicon;
    }
    return image_for_player(state->player);
}

static int favicon_badge_for_slot(const struct media_state *states, int slot) {
    const struct media_state *state = &states[slot];
    if (!state->active || state->favicon_key[0] == '\0') return 0;
    int duplicate_count = 0;
    int ordinal = 0;
    for (int candidate = 0; candidate < MEDIA_SLOT_COUNT; candidate++) {
        if (!states[candidate].active ||
            strcmp(states[candidate].favicon_key, state->favicon_key) != 0) continue;
        duplicate_count++;
        if (candidate <= slot) ordinal++;
    }
    return duplicate_count > 1 ? ordinal : 0;
}

static BOOL read_media_state(int slot, struct media_state *state) {
    memset(state, 0, sizeof(*state));
    char relative[64];
    char path[PATH_MAX];
    (void)snprintf(relative, sizeof(relative), "media-cache/slot-%d.state", slot + 1);
    helper_path(path, sizeof(path), relative);
    FILE *file = fopen(path, "r");
    if (file == NULL) return NO;
    char line[512];
    char *result = fgets(line, sizeof(line), file);
    (void)fclose(file);
    if (result == NULL || line[0] == '\0' || line[0] == '\n') return NO;
    int fields = sscanf(line,
                        "%15[^\t]\t%d\t%d\t%15[^\t]\t%15[^\t]\t%160[^\t\n]\t%64[^\n]",
                        state->player, &state->window_index, &state->tab_index,
                        state->player_state, state->media_kind, state->title,
                        state->favicon_key);
    state->active = fields >= 6;
    if (state->active) {
        char optimistic_relative[64];
        char optimistic_path[PATH_MAX];
        (void)snprintf(optimistic_relative, sizeof(optimistic_relative),
                       "media-cache/slot-%d.optimistic", slot + 1);
        helper_path(optimistic_path, sizeof(optimistic_path), optimistic_relative);
        FILE *optimistic_file = fopen(optimistic_path, "r");
        if (optimistic_file != NULL) {
            char expected_state[16] = "";
            long long expires_at = 0;
            int optimistic_fields = fscanf(optimistic_file, "%15[^\t]\t%lld",
                                           expected_state, &expires_at);
            (void)fclose(optimistic_file);
            if (optimistic_fields == 2 && expires_at >= (long long)time(NULL) &&
                (strcmp(expected_state, "playing") == 0 ||
                 strcmp(expected_state, "paused") == 0)) {
                (void)snprintf(state->player_state,
                               sizeof(state->player_state), "%s", expected_state);
            }
        }
    }
    return state->active;
}

static void abbreviated_title(const char *source, char *destination, size_t size) {
    if (size == 0) return;
    size_t length = strlen(source);
    if (length <= 15) {
        (void)snprintf(destination, size, "%s", source[0] == '\0' ? "Media" : source);
        return;
    }
    size_t bytes = 14;
    while (bytes > 0 && ((unsigned char)source[bytes] & 0xc0U) == 0x80U) bytes--;
    (void)snprintf(destination, size, "%.*s…", (int)bytes, source);
}

static BOOL read_helper_line(const char *relative, char *line, size_t size,
                             struct stat *info) {
    char path[PATH_MAX];
    helper_path(path, sizeof(path), relative);
    if (info != NULL && stat(path, info) != 0) return NO;
    FILE *file = fopen(path, "r");
    if (file == NULL) return NO;
    char *result = fgets(line, (int)size, file);
    (void)fclose(file);
    if (result == NULL) return NO;
    line[strcspn(line, "\r\n")] = '\0';
    return YES;
}

static void render_status_buttons(void) {
    char line[512] = "";
    BOOL earbuds_available = NO;
    const char *audio_title = "";
    if (read_helper_line("earbuds.state", line, sizeof(line), NULL) &&
        strcmp(line, "AVAILABLE") == 0) {
        earbuds_available = YES;
        audio_title = "🔊";
        line[0] = '\0';
        if (read_helper_line("audio.state", line, sizeof(line), NULL) &&
            strcmp(line, "EARBUDS") == 0) {
            audio_title = "🎧";
        }
    }
    set_media_button_title(status_buttons[2], audio_title);
    set_media_button_title(media_audio_status_button, audio_title);
    set_media_button_width(status_buttons[2], earbuds_available ? 38.0 : 0.0);
    set_media_button_width(media_audio_status_button,
                           earbuds_available ? 36.0 : 0.0);

    const char *buds_title = "";
    if (earbuds_available) {
        int mode = -1;
        uint64_t now = monotonic_nanoseconds();
        if (buds_optimistic_mode >= 0 && now < buds_optimistic_until_ns) {
            mode = buds_optimistic_mode;
        } else {
            buds_optimistic_mode = -1;
            line[0] = '\0';
            (void)read_helper_line("buds.state", line, sizeof(line), NULL);
            if (strcmp(line, "OFF") == 0) mode = 0;
            else if (strcmp(line, "AMBIENT") == 0) mode = 2;
            else mode = 1;
        }
        if (mode == 0) {
            buds_title = "○";
        } else if (mode == 2) {
            buds_title = "🥛";
        } else {
            buds_title = "🔇";
        }
    }
    set_media_button_title(status_buttons[3], buds_title);
    set_media_button_width(status_buttons[3], earbuds_available ? 34.0 : 0.0);

    line[0] = '\0';
    const char *vpn_title = "🔓";
    if (read_helper_line("vpn.state", line, sizeof(line), NULL) &&
        strcmp(line, "CONNECTED") == 0) {
        vpn_title = "🔒";
    }
    set_media_button_title(status_buttons[1], vpn_title);

    char task_title[64] = "▶ Start";
    struct stat info = {0};
    line[0] = '\0';
    if (read_helper_line("super-productivity.state", line, sizeof(line), &info) &&
        time(NULL) - info.st_mtimespec.tv_sec <= 5 &&
        strncmp(line, "ACTIVE\t", 7) == 0) {
        char *title = line + 7;
        char *next_tab = strchr(title, '\t');
        if (next_tab != NULL) *next_tab = '\0';
        if (title[0] != '\0') {
            size_t bytes = strlen(title);
            if (bytes > 14) {
                bytes = 14;
                while (bytes > 0 && ((unsigned char)title[bytes] & 0xc0U) == 0x80U) {
                    bytes--;
                }
                (void)snprintf(task_title, sizeof(task_title), "◉ %.*s…",
                               (int)bytes, title);
            } else {
                (void)snprintf(task_title, sizeof(task_title), "◉ %s", title);
            }
        }
    }
    set_media_button_title(status_buttons[0], task_title);
}

static void render_media_buttons(void) {
    struct media_state states[MEDIA_SLOT_COUNT];
    for (int slot = 0; slot < MEDIA_SLOT_COUNT; slot++) {
        (void)read_media_state(slot, &states[slot]);
    }

    for (int slot = 0; slot < MEDIA_SLOT_COUNT; slot++) {
        struct media_state *state = &states[slot];
        if (!state->active) {
            for (int part = 0; part < MEDIA_PART_COUNT; part++) {
                set_media_button_title(media_buttons[slot][part], "");
                set_media_button_image(media_buttons[slot][part], nil);
                set_media_button_width(media_buttons[slot][part], 0.0);
            }
            continue;
        }

        int same_player_count = 0;
        for (int candidate = 0; candidate < MEDIA_SLOT_COUNT; candidate++) {
            if (states[candidate].active &&
                strcmp(states[candidate].player, state->player) == 0) {
                same_player_count++;
            }
        }
        char identity_title[64] = "";
        if (same_player_count > 1) {
            abbreviated_title(state->title, identity_title, sizeof(identity_title));
        }
        set_media_button_image(media_buttons[slot][MEDIA_IDENTITY],
                               image_for_media_state(
                                   slot, state, favicon_badge_for_slot(states, slot)));
        set_media_button_title(media_buttons[slot][MEDIA_IDENTITY], identity_title);
        set_media_button_width(media_buttons[slot][MEDIA_IDENTITY],
                               same_player_count > 1 ? 122.0 : 38.0);

        BOOL song = strcmp(state->media_kind, "song") == 0;
        BOOL playing = strcmp(state->player_state, "playing") == 0;
        set_media_button_title(media_buttons[slot][MEDIA_BACK], song ? "⏮" : "↶10");
        set_media_button_title(media_buttons[slot][MEDIA_PLAY], playing ? "⏸" : "▶");
        set_media_button_title(media_buttons[slot][MEDIA_FORWARD], song ? "⏭" : "↷10");
        set_media_button_width(media_buttons[slot][MEDIA_BACK], 42.0);
        set_media_button_width(media_buttons[slot][MEDIA_PLAY], 36.0);
        set_media_button_width(media_buttons[slot][MEDIA_FORWARD], 42.0);
    }
    write_runtime_panel_snapshot(states);
}

static void render_main_media_buttons(void) {
    static int pinned_primary_slot = -1;
    struct media_state states[MEDIA_SLOT_COUNT];
    for (int slot = 0; slot < MEDIA_SLOT_COUNT; slot++) {
        (void)read_media_state(slot, &states[slot]);
    }
    if (pinned_primary_slot < 0 ||
        pinned_primary_slot >= MEDIA_SLOT_COUNT ||
        !states[pinned_primary_slot].active) {
        pinned_primary_slot = -1;
        for (int slot = 0; slot < MEDIA_SLOT_COUNT; slot++) {
            if (states[slot].active &&
                strcmp(states[slot].player_state, "playing") == 0) {
                pinned_primary_slot = slot;
                break;
            }
        }
        if (pinned_primary_slot < 0) {
            /* No session is currently playing.  Keep the ordinary fallback
             * button instead of promoting an arbitrary stale paused tab. */
        }
    } else if (strcmp(states[pinned_primary_slot].player_state, "playing") != 0) {
        for (int slot = 0; slot < MEDIA_SLOT_COUNT; slot++) {
            if (states[slot].active &&
                strcmp(states[slot].player_state, "playing") == 0) {
                pinned_primary_slot = slot;
                break;
            }
        }
    }
    int primary_slot = pinned_primary_slot;
    id primary_image = primary_slot >= 0 ? image_for_media_state(
        primary_slot, &states[primary_slot],
        favicon_badge_for_slot(states, primary_slot)) : nil;
    BOOL promote_primary = primary_slot >= 0 && primary_image != nil &&
        main_primary_button != nil;

    set_media_button_title(main_primary_button, "");
    set_media_button_image(main_primary_button,
                           promote_primary ? primary_image : main_primary_fallback_image);
    set_media_button_width(main_primary_button, 34.0);
    write_main_primary_mapping(promote_primary ? primary_slot : -1);

    int secondary_slots[MAIN_MEDIA_VISIBLE_COUNT] = {-1, -1, -1, -1};
    int visible_count = 0;
    for (int slot = 0; slot < MEDIA_SLOT_COUNT; slot++) {
        struct media_state *state = &states[slot];
        BOOL active = state->active &&
            strcmp(state->player_state, "playing") == 0;
        if (!active || (promote_primary && slot == primary_slot) ||
            visible_count >= MAIN_MEDIA_VISIBLE_COUNT) continue;
        id image = image_for_media_state(
            slot, state, favicon_badge_for_slot(states, slot));
        if (image == nil) continue;
        set_media_button_title(main_media_buttons[visible_count], "");
        set_media_button_image(main_media_buttons[visible_count], image);
        set_media_button_width(main_media_buttons[visible_count], 34.0);
        write_main_secondary_mapping(visible_count, slot);
        secondary_slots[visible_count] = slot;
        visible_count++;
    }
    for (int position = visible_count;
         position < MAIN_MEDIA_VISIBLE_COUNT; position++) {
        set_media_button_title(main_media_buttons[position], "");
        set_media_button_image(main_media_buttons[position], nil);
        set_media_button_width(main_media_buttons[position], 0.0);
        write_main_secondary_mapping(position, -1);
    }
    write_runtime_layout_snapshot(promote_primary ? primary_slot : -1,
                                  secondary_slots);
}

static void toggle_play_state_for_view(id pressed_view) {
    if (pressed_view == nil) return;
    id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    for (int slot = 0; slot < MEDIA_SLOT_COUNT; slot++) {
        id play_item = media_buttons[slot][MEDIA_PLAY];
        if (play_item == nil ||
            send_id(play_item, sel_registerName("view")) != pressed_view) continue;

        struct media_state state = {0};
        if (!read_media_state(slot, &state)) return;
        const char *next_state = strcmp(state.player_state, "playing") == 0
            ? "paused" : "playing";
        char relative[64];
        char path[PATH_MAX];
        char temporary[PATH_MAX];
        (void)snprintf(relative, sizeof(relative),
                       "media-cache/slot-%d.optimistic", slot + 1);
        helper_path(path, sizeof(path), relative);
        (void)snprintf(temporary, sizeof(temporary), "%s.tmp.%d", path, getpid());
        FILE *file = fopen(temporary, "w");
        if (file != NULL) {
            (void)fprintf(file, "%s\t%lld\n", next_state,
                          (long long)time(NULL) + 3);
            (void)fclose(file);
            (void)rename(temporary, path);
        }
        set_media_button_title(play_item,
                               strcmp(next_state, "playing") == 0 ? "⏸" : "▶");
        return;
    }
}

static void mtmr_highlight_button_cell(id cell, SEL selector, BOOL highlighted,
                                       CGRect frame, id view) {
    if (media_panel_active) note_media_activity();
    original_cell_highlight(cell, selector, highlighted, frame, view);
    if (keyboard_button_item != nil) {
        id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
        if (send_id(keyboard_button_item, sel_registerName("view")) == view) {
            set_media_button_title(keyboard_button_item, "");
        }
    }
    render_status_buttons();
    render_main_media_buttons();
    if (media_panel_active) render_media_buttons();
}

static void mtmr_change_volume(id controller, SEL selector, id sender) {
    if (media_panel_active) note_media_activity();
    original_volume_change(controller, selector, sender);
}

static void mtmr_scroll_wheel(id scroll_view, SEL selector, id event) {
    if (media_panel_active) note_media_activity();
    original_scroll_wheel(scroll_view, selector, event);
}

static BOOL recognizer_is_keyboard_button(id recognizer) {
    if (recognizer == nil || keyboard_button_item == nil) return NO;
    id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    return send_id(recognizer, sel_registerName("view")) ==
        send_id(keyboard_button_item, sel_registerName("view"));
}

static BOOL recognizer_is_keyboard_long_press(id recognizer) {
    if (!recognizer_is_keyboard_button(recognizer)) return NO;
    const char *class_name = object_getClassName(recognizer);
    return class_name != NULL &&
        strstr(class_name, "LongPressGestureRecognizer") != NULL;
}

static void write_keyboard_hold_trace(const char *event_name) {
    char path[PATH_MAX];
    char temporary[PATH_MAX];
    helper_path(path, sizeof(path), "keyboard-hold.last");
    (void)snprintf(temporary, sizeof(temporary), "%s.tmp.%d", path, getpid());
    FILE *file = fopen(temporary, "w");
    if (file == NULL) return;
    uint64_t now = monotonic_nanoseconds();
    unsigned long long elapsed_ms = keyboard_hold_started_ns > 0 &&
        now >= keyboard_hold_started_ns
        ? (unsigned long long)((now - keyboard_hold_started_ns) / NSEC_PER_MSEC)
        : 0ULL;
    (void)fprintf(file,
                  "event=%s elapsed_ms=%llu down=%d opened=%d moves=%u "
                  "applied=%u failure=%d slider_width=%.0f brightness=%.4f\n",
                  event_name, elapsed_ms, keyboard_touch_down ? 1 : 0,
                  keyboard_hold_opened ? 1 : 0, keyboard_hold_moves,
                  keyboard_hold_applied_moves, keyboard_hold_open_failure,
                  controller_width(keyboard_slider_controller),
                  keyboard_brightness());
    (void)fclose(file);
    (void)rename(temporary, path);
}

static BOOL keyboard_touch_location(id recognizer, id event,
                                    double *x, double *y) {
    if (recognizer == nil || event == nil || x == NULL || y == NULL) return NO;
    id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    id view = send_id(recognizer, sel_registerName("view"));
    if (view == nil) return NO;
    id (*send_touches)(id, SEL, unsigned long, id) =
        (id (*)(id, SEL, unsigned long, id))objc_msgSend;
    id touches = send_touches(event,
                              sel_registerName("touchesMatchingPhase:inView:"),
                              ~0UL, view);
    if (touches == nil) return NO;
    id touch = send_id(touches, sel_registerName("anyObject"));
    if (touch == nil) return NO;
    CGPoint (*send_point)(id, SEL) =
        (CGPoint (*)(id, SEL))objc_msgSend;
    CGSize (*send_size)(id, SEL) =
        (CGSize (*)(id, SEL))objc_msgSend;
    CGPoint normalized = send_point(touch, sel_registerName("normalizedPosition"));
    CGSize device = send_size(touch, sel_registerName("deviceSize"));
    if (device.width <= 0.0 || device.height <= 0.0) return NO;
    *x = normalized.x * device.width;
    *y = normalized.y * device.height;
    return YES;
}

static void begin_keyboard_touch(id recognizer, id event) {
    /* Only the recognizer that owns the hold controls this state.  The tap
     * recognizer can cancel independently and must not tear down a live hold. */
    if (!recognizer_is_keyboard_long_press(recognizer)) return;
    keyboard_touch_down = YES;
    keyboard_hold_moves = 0;
    keyboard_hold_applied_moves = 0;
    keyboard_hold_opened = NO;
    keyboard_hold_open_failure = 0;
    keyboard_hold_started_ns = monotonic_nanoseconds();
    keyboard_touch_origin_valid = keyboard_touch_location(
        recognizer, event, &keyboard_touch_origin_x, &keyboard_touch_origin_y);
    keyboard_touch_origin_brightness = keyboard_brightness();
    /* Direct Touch Bar tracking can suppress every main-thread timer until
     * finger-up.  Reveal synchronously on press-down: a tap merely flashes the
     * control, while a held touch can drag immediately without a second tap. */
    open_keyboard_slider();
    write_keyboard_hold_trace("open");
}

static void update_keyboard_touch(id recognizer, id event) {
    if (!recognizer_is_keyboard_long_press(recognizer) || !keyboard_touch_down) {
        return;
    }
    keyboard_hold_moves++;
    if (!keyboard_slider_visible) open_keyboard_slider();
    if (!keyboard_touch_origin_valid) return;
    double x = 0.0;
    double y = 0.0;
    if (!keyboard_touch_location(recognizer, event, &x, &y)) return;

    /* Horizontal drag matches macOS's Touch Bar controls. Vertical drag is
     * supported too, so the compact physical height can be used naturally. */
    double horizontal_delta = (x - keyboard_touch_origin_x) / 92.0;
    double vertical_delta = (y - keyboard_touch_origin_y) / 24.0;
    double delta = fabs(vertical_delta) > fabs(horizontal_delta)
        ? vertical_delta : horizontal_delta;
    float value = fmaxf(0.0f, fminf(1.0f,
        keyboard_touch_origin_brightness + (float)delta));
    id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    void (*send_float)(id, SEL, float) =
        (void (*)(id, SEL, float))objc_msgSend;
    id slider = send_id(keyboard_slider_controller, sel_registerName("view"));
    if (slider != nil) {
        send_float(slider, sel_registerName("setFloatValue:"), value * 100.0f);
    }
    set_keyboard_brightness(value);
    keyboard_hold_applied_moves++;
}

static void end_keyboard_touch(id recognizer) {
    if (!recognizer_is_keyboard_long_press(recognizer)) return;
    keyboard_touch_down = NO;
    keyboard_touch_origin_valid = NO;
    close_keyboard_slider();
    write_keyboard_hold_trace("end");
}

static void toggle_buds_visual_for_view(id pressed_view) {
    if (pressed_view == nil || status_buttons[3] == nil) return;
    id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    if (send_id(status_buttons[3], sel_registerName("view")) != pressed_view) return;

    char availability[32] = "";
    if (!read_helper_line("earbuds.state", availability,
                          sizeof(availability), NULL) ||
        strcmp(availability, "AVAILABLE") != 0) return;
    char state[32] = "";
    (void)read_helper_line("buds.state", state, sizeof(state), NULL);
    if (strcmp(state, "ANC") == 0) buds_optimistic_mode = 0;
    else if (strcmp(state, "OFF") == 0) buds_optimistic_mode = 2;
    else buds_optimistic_mode = 1;
    buds_optimistic_until_ns = monotonic_nanoseconds() + NSEC_PER_SEC;
    const char *title = buds_optimistic_mode == 0 ? "○" :
        (buds_optimistic_mode == 2 ? "🥛" : "🔇");
    set_media_button_title(status_buttons[3], title);
}

static void mtmr_touches_began(id recognizer, SEL selector, id event) {
    begin_keyboard_touch(recognizer, event);
    original_touches_began(recognizer, selector, event);
}

static void mtmr_touches_moved(id recognizer, SEL selector, id event) {
    update_keyboard_touch(recognizer, event);
    original_touches_moved(recognizer, selector, event);
}

static void mtmr_touches_cancelled(id recognizer, SEL selector, id event) {
    end_keyboard_touch(recognizer);
    original_touches_cancelled(recognizer, selector, event);
}

static void mtmr_touches_ended(id recognizer, SEL selector, id event) {
    end_keyboard_touch(recognizer);
    id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    id pressed_view = send_id(recognizer, sel_registerName("view"));
    toggle_buds_visual_for_view(pressed_view);
    if (media_panel_active) {
        note_media_activity();
        toggle_play_state_for_view(pressed_view);
    }
    original_touches_ended(recognizer, selector, event);
    render_main_media_buttons();
    if (media_panel_active) render_media_buttons();
}

/* MTMR installs both a tap recognizer and a custom long-press recognizer on a
 * static button.  After the hold fires, AppKit can stop delivering the touch
 * sequence to the tap recognizer.  Keep the held finger attached to the
 * keyboard control by tracking the long-press recognizer's own move/end path
 * as well. */
static void mtmr_long_touches_began(id recognizer, SEL selector, id event) {
    begin_keyboard_touch(recognizer, event);
    original_long_touches_began(recognizer, selector, event);
}

static void mtmr_long_touches_moved(id recognizer, SEL selector, id event) {
    update_keyboard_touch(recognizer, event);
    original_long_touches_moved(recognizer, selector, event);
}

static void mtmr_long_touches_cancelled(id recognizer, SEL selector, id event) {
    end_keyboard_touch(recognizer);
    original_long_touches_cancelled(recognizer, selector, event);
}

static void mtmr_long_touches_ended(id recognizer, SEL selector, id event) {
    end_keyboard_touch(recognizer);
    original_long_touches_ended(recognizer, selector, event);
}

static void mtmr_long_press_timer(id recognizer, SEL selector) {
    if (!recognizer_is_keyboard_button(recognizer)) {
        original_long_press_timer(recognizer, selector);
        return;
    }
    open_keyboard_slider();
}

static void mark_media_panel_opened(void) {
    char path[PATH_MAX];
    helper_path(path, sizeof(path), "media-cache/panel.opened");
    FILE *file = fopen(path, "w");
    if (file != NULL) {
        (void)fprintf(file, "%lld\n", (long long)time(NULL));
        (void)fclose(file);
    }
}

static uint64_t monotonic_nanoseconds(void) {
    struct timespec now = {0};
    if (clock_gettime(CLOCK_MONOTONIC, &now) != 0) return 0;
    return (uint64_t)now.tv_sec * NSEC_PER_SEC + (uint64_t)now.tv_nsec;
}

static void note_media_activity(void) {
    media_last_activity_ns = monotonic_nanoseconds();
}

static void close_media_panel_if_idle(void) {
    if (!media_panel_active || media_close_item == nil ||
        media_last_activity_ns == 0) return;
    uint64_t now = monotonic_nanoseconds();
    if (now < media_last_activity_ns ||
        now - media_last_activity_ns < 10 * NSEC_PER_SEC) return;
    BOOL (*responds)(id, SEL, SEL) = (BOOL (*)(id, SEL, SEL))objc_msgSend;
    SEL action = sel_registerName("handleGestureSingleTap");
    if (!responds(media_close_item, sel_registerName("respondsToSelector:"), action)) {
        return;
    }
    media_panel_active = NO;
    media_last_activity_ns = 0;
    void (*send_action)(id, SEL) = (void (*)(id, SEL))objc_msgSend;
    send_action(media_close_item, action);
}

static void schedule_media_tick(unsigned delay_ms) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)delay_ms * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        close_keyboard_slider_if_touch_ended();
        if (media_panel_active) {
            close_media_panel_if_idle();
        }
        schedule_media_tick(250U);
    });
}

static int media_part_index(char marker) {
    switch (marker) {
        case 'I': return MEDIA_IDENTITY;
        case 'B': return MEDIA_BACK;
        case 'P': return MEDIA_PLAY;
        case 'F': return MEDIA_FORWARD;
        default: return -1;
    }
}

static void capture_keyboard_button(id item) {
    if (item == nil) return;
    id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    BOOL (*responds)(id, SEL, SEL) =
        (BOOL (*)(id, SEL, SEL))objc_msgSend;
    const char *(*send_utf8)(id, SEL) =
        (const char *(*)(id, SEL))objc_msgSend;
    id view = send_id(item, sel_registerName("view"));
    SEL title_selector = sel_registerName("title");
    if (view == nil ||
        !responds(view, sel_registerName("respondsToSelector:"), title_selector)) {
        return;
    }
    id title = send_id(view, title_selector);
    const char *text = title == nil ? NULL :
        send_utf8(title, sel_registerName("UTF8String"));
    if (text == NULL || strcmp(text, "__KBD__") != 0) return;
    if (keyboard_button_item != item) {
        if (keyboard_button_item != nil) CFRelease((CFTypeRef)keyboard_button_item);
        keyboard_button_item = item;
        CFRetain((CFTypeRef)keyboard_button_item);
    }
    void (*send_object)(id, SEL, id) =
        (void (*)(id, SEL, id))objc_msgSend;
    send_object(view, sel_registerName("setTitle:"), string_from_utf8(""));
    char path[PATH_MAX];
    helper_path(path, sizeof(path), "keyboard-button.ready");
    FILE *file = fopen(path, "w");
    if (file != NULL) {
        (void)fputs("ready\n", file);
        (void)fclose(file);
    }
}

static void capture_media_marker(id item) {
    if (item == nil) return;
    id (*send_id)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    BOOL (*responds)(id, SEL, SEL) = (BOOL (*)(id, SEL, SEL))objc_msgSend;
    const char *(*send_utf8)(id, SEL) =
        (const char *(*)(id, SEL))objc_msgSend;
    id button = send_id(item, sel_registerName("view"));
    if (button == nil) return;
    SEL title_selector = sel_registerName("title");
    if (!responds(button, sel_registerName("respondsToSelector:"), title_selector)) return;
    id title = send_id(button, title_selector);
    const char *text = title == nil ? NULL :
        send_utf8(title, sel_registerName("UTF8String"));
    if (text != NULL && text[0] == '\0') {
        SEL image_selector = sel_registerName("image");
        if (responds(button, sel_registerName("respondsToSelector:"), image_selector)) {
            id image = send_id(button, image_selector);
            SEL name_selector = sel_registerName("name");
            if (image != nil &&
                responds(image, sel_registerName("respondsToSelector:"), name_selector)) {
                id name = send_id(image, name_selector);
                const char *image_name = name == nil ? NULL :
                    send_utf8(name, sel_registerName("UTF8String"));
                if (image_name != NULL && strstr(image_name, "StopProgress") != NULL) {
                    if (media_close_item != item) {
                        if (media_close_item != nil) CFRelease((CFTypeRef)media_close_item);
                        media_close_item = item;
                        CFRetain((CFTypeRef)item);
                    }
                    char close_ready_path[PATH_MAX];
                    helper_path(close_ready_path, sizeof(close_ready_path),
                                "media-close.ready");
                    FILE *close_ready = fopen(close_ready_path, "w");
                    if (close_ready != NULL) {
                        (void)fputs("ready\n", close_ready);
                        (void)fclose(close_ready);
                    }
                    return;
                }
            }
        }
    }
    if (text != NULL) {
        if (strcmp(text, "🔉") == 0) {
            if (media_audio_status_button != item) {
                if (media_audio_status_button != nil) {
                    CFRelease((CFTypeRef)media_audio_status_button);
                }
                media_audio_status_button = item;
                CFRetain((CFTypeRef)item);
            }
            render_status_buttons();
            return;
        }
        if (strcmp(text, "__MPRIMARY__") == 0) {
            if (main_primary_button != item) {
                if (main_primary_button != nil) {
                    CFRelease((CFTypeRef)main_primary_button);
                }
                main_primary_button = item;
                CFRetain((CFTypeRef)item);
            }
            id fallback_image = send_id(button, sel_registerName("image"));
            if (fallback_image != nil && main_primary_fallback_image == nil) {
                main_primary_fallback_image = fallback_image;
                CFRetain((CFTypeRef)fallback_image);
                normalize_media_image_size(main_primary_fallback_image);
            }
            render_main_media_buttons();
            mark_main_media_ready_if_complete();
            return;
        }
        int main_position = 0;
        if (sscanf(text, "__MSECONDARY_%d__", &main_position) == 1 &&
            main_position >= 1 && main_position <= MAIN_MEDIA_VISIBLE_COUNT) {
            id previous_main = main_media_buttons[main_position - 1];
            if (previous_main != item) {
                if (previous_main == nil) main_media_marker_count++;
                if (previous_main != nil) CFRelease((CFTypeRef)previous_main);
                main_media_buttons[main_position - 1] = item;
                CFRetain((CFTypeRef)item);
            }
            render_main_media_buttons();
            mark_main_media_ready_if_complete();
            return;
        }
        int status_index = -1;
        if (strcmp(text, "▶ Start") == 0) status_index = 0;
        else if (strcmp(text, "🔓") == 0) status_index = 1;
        else if (strcmp(text, "🎧") == 0) status_index = 2;
        else if (strcmp(text, "__BUDS__") == 0) status_index = 3;
        if (status_index >= 0) {
            id previous_status = status_buttons[status_index];
            if (previous_status != item) {
                if (previous_status != nil) CFRelease((CFTypeRef)previous_status);
                status_buttons[status_index] = item;
                CFRetain((CFTypeRef)item);
            }
            render_status_buttons();
            if (status_index == 3) {
                char ready_path[PATH_MAX];
                helper_path(ready_path, sizeof(ready_path), "buds-button.ready");
                FILE *ready_file = fopen(ready_path, "w");
                if (ready_file != NULL) {
                    (void)fputs("ready\n", ready_file);
                    (void)fclose(ready_file);
                }
            }
            return;
        }
    }
    int slot = 0;
    char part_marker = '\0';
    if (text == NULL ||
        sscanf(text, "__MPS_%d_%c__", &slot, &part_marker) != 2 ||
        slot < 1 || slot > MEDIA_SLOT_COUNT) return;
    int part = media_part_index(part_marker);
    if (part < 0) return;
    id previous = media_buttons[slot - 1][part];
    BOOL completed_initial_capture = NO;
    if (previous != item) {
        if (media_panel_active) media_panel_capture_count++;
        if (previous == nil) {
            media_marker_count++;
            completed_initial_capture =
                media_marker_count == MEDIA_SLOT_COUNT * MEDIA_PART_COUNT;
        }
        if (previous != nil) CFRelease((CFTypeRef)previous);
        media_buttons[slot - 1][part] = item;
        CFRetain((CFTypeRef)item);
    }
    if (media_panel_active &&
        media_panel_capture_count == MEDIA_SLOT_COUNT * MEDIA_PART_COUNT) {
        render_media_buttons();
    }
    if (completed_initial_capture) {
        if (media_panel_active) render_media_buttons();
        char ready_path[PATH_MAX];
        helper_path(ready_path, sizeof(ready_path), "media-panel.ready");
        FILE *ready_file = fopen(ready_path, "w");
        if (ready_file != NULL) {
            (void)fputs("ready\n", ready_file);
            (void)fclose(ready_file);
        }
    }
}

static id mtmr_init_custom_item(id item, SEL selector, id identifier) {
    id result = original_custom_item_init(item, selector, identifier);
    if (result != nil) {
        CFRetain((CFTypeRef)result);
        dispatch_async(dispatch_get_main_queue(), ^{
            capture_brightness_controller(result);
            capture_volume_controller(result);
            capture_keyboard_button(result);
            capture_media_marker(result);
            CFRelease((CFTypeRef)result);
        });
    }
    return result;
}

/* The media group is visually zero-width.  Its instance is retained here and
 * opened only after the play button's MTMR longTap posts a Darwin notification. */
typedef void (*set_group_label_fn)(id, SEL, id);
static set_group_label_fn original_set_group_label = NULL;
static id media_group = NULL;
typedef id (*popover_init_fn)(id, SEL, id);
static popover_init_fn original_popover_init = NULL;

static void retain_media_group(id group) {
    if (media_group == group) return;
    if (media_group != nil) CFRelease((CFTypeRef)media_group);
    media_group = group;
    CFRetain((CFTypeRef)media_group);
}

static id mtmr_init_popover(id item, SEL selector, id identifier) {
    id result = original_popover_init(item, selector, identifier);
    const char *class_name = result == nil ? NULL : object_getClassName(result);
    if (class_name != NULL &&
        (strcmp(class_name, "MTMR.GroupBarItem") == 0 ||
         strcmp(class_name, "_TtC4MTMR12GroupBarItem") == 0)) {
        retain_media_group(result);
    }
    return result;
}

static void mtmr_set_group_label(id group, SEL selector, id label) {
    original_set_group_label(group, selector, label);
    retain_media_group(group);
}

static void show_media_group(CFNotificationCenterRef center, void *observer,
                             CFStringRef name, const void *object,
                             CFDictionaryRef user_info) {
    (void)center; (void)observer; (void)name; (void)object; (void)user_info;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (media_group != nil) {
            media_panel_active = YES;
            media_panel_capture_count = 0;
            note_media_activity();
            mark_media_panel_opened();
            void (*send_show)(id, SEL, id) =
                (void (*)(id, SEL, id))objc_msgSend;
            send_show(media_group, sel_registerName("showPopover:"), nil);
            render_media_buttons();
        }
    });
}

static void mark_keyboard_hook_ready(void) {
    char path[PATH_MAX];
    helper_path(path, sizeof(path), "keyboard-slider.ready");
    FILE *file = fopen(path, "w");
    if (file != NULL) {
        (void)fputs("ready\n", file);
        (void)fclose(file);
    }
}

static void install_mtmr_item_hooks(void) {
    Class brightness_class = objc_getClass("_TtC4MTMR24BrightnessViewController");
    if (brightness_class != Nil && original_brightness_update == NULL) {
        Method update = class_getInstanceMethod(
            brightness_class, sel_registerName("updateBrightnessSlider"));
        Method change = class_getInstanceMethod(
            brightness_class, sel_registerName("sliderValueChanged:"));
        if (update != NULL && change != NULL) {
            original_brightness_update =
                (brightness_update_fn)method_getImplementation(update);
            original_brightness_change =
                (brightness_change_fn)method_getImplementation(change);
            method_setImplementation(update, (IMP)mtmr_update_brightness);
            method_setImplementation(change, (IMP)mtmr_change_brightness);
            mark_keyboard_hook_ready();
        }
    }

    Class cell_class = objc_getClass("_TtC4MTMR16CustomButtonCell");
    if (cell_class != Nil && original_cell_highlight == NULL) {
        SEL highlight_selector = sel_registerName("highlight:withFrame:inView:");
        Method highlight_method = class_getInstanceMethod(cell_class, highlight_selector);
        if (highlight_method != NULL) {
            original_cell_highlight =
                (cell_highlight_fn)method_getImplementation(highlight_method);
            method_setImplementation(highlight_method, (IMP)mtmr_highlight_button_cell);
            char path[PATH_MAX];
            helper_path(path, sizeof(path), "media-highlight.ready");
            FILE *file = fopen(path, "w");
            if (file != NULL) {
                (void)fputs("ready\n", file);
                (void)fclose(file);
            }
        }
    }

    Class volume_class = objc_getClass("_TtC4MTMR20VolumeViewController");
    if (volume_class != Nil && original_volume_change == NULL) {
        Method volume_change = class_getInstanceMethod(
            volume_class, sel_registerName("sliderValueChanged:"));
        if (volume_change != NULL) {
            original_volume_change =
                (brightness_change_fn)method_getImplementation(volume_change);
            method_setImplementation(volume_change, (IMP)mtmr_change_volume);
        }
    }

    Class scroll_class = objc_getClass("NSScrollView");
    if (scroll_class != Nil && original_scroll_wheel == NULL) {
        Method scroll_method = class_getInstanceMethod(
            scroll_class, sel_registerName("scrollWheel:"));
        if (scroll_method != NULL) {
            original_scroll_wheel =
                (scroll_wheel_fn)method_getImplementation(scroll_method);
            method_setImplementation(scroll_method, (IMP)mtmr_scroll_wheel);
        }
    }

    Class click_class = objc_getClass("_TtC4MTMR27MultiClickGestureRecognizer");
    if (click_class != Nil) {
        Method began_method = class_getInstanceMethod(
            click_class, sel_registerName("touchesBeganWithEvent:"));
        Method moved_method = class_getInstanceMethod(
            click_class, sel_registerName("touchesMovedWithEvent:"));
        Method cancelled_method = class_getInstanceMethod(
            click_class, sel_registerName("touchesCancelledWithEvent:"));
        Method ended_method = class_getInstanceMethod(
            click_class, sel_registerName("touchesEndedWithEvent:"));
        if (began_method != NULL && original_touches_began == NULL) {
            original_touches_began =
                (touches_began_fn)method_getImplementation(began_method);
            if (!class_addMethod(click_class,
                                 sel_registerName("touchesBeganWithEvent:"),
                                 (IMP)mtmr_touches_began,
                                 method_getTypeEncoding(began_method))) {
                method_setImplementation(began_method, (IMP)mtmr_touches_began);
            }
        }
        if (moved_method != NULL && original_touches_moved == NULL) {
            original_touches_moved =
                (touches_moved_fn)method_getImplementation(moved_method);
            if (!class_addMethod(click_class,
                                 sel_registerName("touchesMovedWithEvent:"),
                                 (IMP)mtmr_touches_moved,
                                 method_getTypeEncoding(moved_method))) {
                method_setImplementation(moved_method, (IMP)mtmr_touches_moved);
            }
        }
        if (cancelled_method != NULL && original_touches_cancelled == NULL) {
            original_touches_cancelled =
                (touches_cancelled_fn)method_getImplementation(cancelled_method);
            if (!class_addMethod(click_class,
                                 sel_registerName("touchesCancelledWithEvent:"),
                                 (IMP)mtmr_touches_cancelled,
                                 method_getTypeEncoding(cancelled_method))) {
                method_setImplementation(cancelled_method,
                                         (IMP)mtmr_touches_cancelled);
            }
        }
        if (ended_method != NULL && original_touches_ended == NULL) {
            original_touches_ended =
                (touches_ended_fn)method_getImplementation(ended_method);
            if (!class_addMethod(click_class,
                                 sel_registerName("touchesEndedWithEvent:"),
                                 (IMP)mtmr_touches_ended,
                                 method_getTypeEncoding(ended_method))) {
                method_setImplementation(ended_method, (IMP)mtmr_touches_ended);
            }
            char path[PATH_MAX];
            helper_path(path, sizeof(path), "media-touch.ready");
            FILE *file = fopen(path, "w");
            if (file != NULL) {
                (void)fputs("ready\n", file);
                (void)fclose(file);
            }
        }
    }
    Class long_press_class = objc_getClass(
        "_TtC4MTMR26LongPressGestureRecognizer");
    if (long_press_class != Nil) {
        Method began_method = class_getInstanceMethod(
            long_press_class, sel_registerName("touchesBeganWithEvent:"));
        Method moved_method = class_getInstanceMethod(
            long_press_class, sel_registerName("touchesMovedWithEvent:"));
        Method cancelled_method = class_getInstanceMethod(
            long_press_class, sel_registerName("touchesCancelledWithEvent:"));
        Method ended_method = class_getInstanceMethod(
            long_press_class, sel_registerName("touchesEndedWithEvent:"));
        if (began_method != NULL && original_long_touches_began == NULL) {
            original_long_touches_began =
                (touches_began_fn)method_getImplementation(began_method);
            method_setImplementation(began_method, (IMP)mtmr_long_touches_began);
        }
        if (moved_method != NULL && original_long_touches_moved == NULL) {
            original_long_touches_moved =
                (touches_moved_fn)method_getImplementation(moved_method);
            method_setImplementation(moved_method, (IMP)mtmr_long_touches_moved);
        }
        if (cancelled_method != NULL && original_long_touches_cancelled == NULL) {
            original_long_touches_cancelled =
                (touches_cancelled_fn)method_getImplementation(cancelled_method);
            method_setImplementation(cancelled_method,
                                     (IMP)mtmr_long_touches_cancelled);
        }
        if (ended_method != NULL && original_long_touches_ended == NULL) {
            original_long_touches_ended =
                (touches_ended_fn)method_getImplementation(ended_method);
            method_setImplementation(ended_method, (IMP)mtmr_long_touches_ended);
        }
        Method timer_method = class_getInstanceMethod(
            long_press_class, sel_registerName("onTimer"));
        if (timer_method != NULL && original_long_press_timer == NULL) {
            original_long_press_timer =
                (long_press_timer_fn)method_getImplementation(timer_method);
            method_setImplementation(timer_method, (IMP)mtmr_long_press_timer);
        }
    }
    if (original_touches_began != NULL && original_touches_moved != NULL &&
        original_touches_cancelled != NULL && original_touches_ended != NULL &&
        original_long_touches_began != NULL &&
        original_long_touches_moved != NULL &&
        original_long_touches_cancelled != NULL &&
        original_long_touches_ended != NULL &&
        original_long_press_timer != NULL) {
        char path[PATH_MAX];
        helper_path(path, sizeof(path), "keyboard-gesture.ready");
        FILE *file = fopen(path, "w");
        if (file != NULL) {
            (void)fputs("ready\n", file);
            (void)fclose(file);
        }
    }
    if (original_volume_change != NULL && original_scroll_wheel != NULL) {
        char path[PATH_MAX];
        helper_path(path, sizeof(path), "media-activity.ready");
        FILE *file = fopen(path, "w");
        if (file != NULL) {
            (void)fputs("ready\n", file);
            (void)fclose(file);
        }
    }

    Class group_class = objc_getClass("_TtC4MTMR12GroupBarItem");
    if (group_class != Nil && original_set_group_label == NULL) {
        SEL label_selector = sel_registerName("setCollapsedRepresentationLabel:");
        Method inherited = class_getInstanceMethod(group_class, label_selector);
        if (inherited != NULL) {
            original_set_group_label =
                (set_group_label_fn)method_getImplementation(inherited);
            class_addMethod(group_class, label_selector,
                            (IMP)mtmr_set_group_label,
                            method_getTypeEncoding(inherited));
        }
    }
}

static void schedule_mtmr_item_hook_retry(unsigned attempt) {
    unsigned delay_ms = attempt == 0 ? 0U : 100U;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)delay_ms * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        install_mtmr_item_hooks();
        if ((original_brightness_update == NULL || original_cell_highlight == NULL ||
             original_volume_change == NULL || original_scroll_wheel == NULL ||
             original_touches_began == NULL || original_touches_moved == NULL ||
             original_touches_cancelled == NULL || original_touches_ended == NULL ||
             original_long_touches_began == NULL ||
             original_long_touches_moved == NULL ||
             original_long_touches_cancelled == NULL ||
             original_long_touches_ended == NULL ||
             original_long_press_timer == NULL) &&
            attempt < 100U) {
            schedule_mtmr_item_hook_retry(attempt + 1U);
        }
    });
}

static void install_popover_capture(void) {
    Class popover_class = objc_getClass("NSPopoverTouchBarItem");
    SEL init_selector = sel_registerName("initWithIdentifier:");
    Method init_method = popover_class == Nil ? NULL :
        class_getInstanceMethod(popover_class, init_selector);
    if (init_method != NULL) {
        original_popover_init =
            (popover_init_fn)method_getImplementation(init_method);
        method_setImplementation(init_method, (IMP)mtmr_init_popover);
    }
}

static void install_custom_item_capture(void) {
    Class custom_item_class = objc_getClass("NSCustomTouchBarItem");
    SEL init_selector = sel_registerName("initWithIdentifier:");
    Method init_method = custom_item_class == Nil ? NULL :
        class_getInstanceMethod(custom_item_class, init_selector);
    if (init_method != NULL) {
        original_custom_item_init =
            (custom_item_init_fn)method_getImplementation(init_method);
        method_setImplementation(init_method, (IMP)mtmr_init_custom_item);
        char path[PATH_MAX];
        helper_path(path, sizeof(path), "media-renderer.ready");
        FILE *file = fopen(path, "w");
        if (file != NULL) {
            (void)fputs("ready\n", file);
            (void)fclose(file);
        }
    }
}

static void mtmr_delayed_minimize_touch_bar(id receiver, SEL selector, id touch_bar) {
    media_panel_active = NO;
    media_last_activity_ns = 0;
    if (original_minimize_touch_bar == NULL || touch_bar == NULL) {
        return;
    }

    uint64_t request_generation =
        atomic_fetch_add_explicit(&transition_generation, 1, memory_order_relaxed) + 1;
    CFRetain((CFTypeRef)touch_bar);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        if (atomic_load_explicit(&transition_generation, memory_order_relaxed) ==
            request_generation) {
            original_minimize_touch_bar(receiver, selector, touch_bar);
        }
        CFRelease((CFTypeRef)touch_bar);
    });
}

static void mtmr_present_touch_bar(id receiver, SEL selector, id touch_bar,
                                   id identifier) {
    atomic_fetch_add_explicit(&transition_generation, 1, memory_order_relaxed);
    original_present_touch_bar(receiver, selector, touch_bar, identifier);
}

static void mtmr_present_placed_touch_bar(id receiver, SEL selector, id touch_bar,
                                          long long placement, id identifier) {
    atomic_fetch_add_explicit(&transition_generation, 1, memory_order_relaxed);
    original_present_placed_touch_bar(receiver, selector, touch_bar, placement,
                                      identifier);
}

static void status_cache_changed(CFNotificationCenterRef center, void *observer,
                                 CFStringRef name, const void *object,
                                 CFDictionaryRef user_info) {
    (void)center; (void)observer; (void)name; (void)object; (void)user_info;
    dispatch_async(dispatch_get_main_queue(), ^{
        render_status_buttons();
    });
}

static void media_cache_changed(CFNotificationCenterRef center, void *observer,
                                CFStringRef name, const void *object,
                                CFDictionaryRef user_info) {
    (void)center; (void)observer; (void)name; (void)object; (void)user_info;
    dispatch_async(dispatch_get_main_queue(), ^{
        render_main_media_buttons();
        if (media_panel_active) render_media_buttons();
    });
}

__attribute__((constructor))
static void install_touch_bar_transition_fix(void) {
    const char *program_name = getprogname();
    if (program_name == NULL || strcmp(program_name, "MTMR") != 0) {
        return;
    }
    install_audio_output_listener();
    install_xvpn_status_listener();
    install_popover_capture();
    install_custom_item_capture();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), NULL, show_media_group,
        CFSTR("io.local.mtmr.show-media-panel"), NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), NULL, show_keyboard_slider,
        CFSTR("io.local.mtmr.show-keyboard-slider"), NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), NULL,
        test_keyboard_slider_begin,
        CFSTR("io.local.mtmr.test-keyboard-slider-begin"), NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), NULL,
        test_keyboard_slider_end,
        CFSTR("io.local.mtmr.test-keyboard-slider-end"), NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), NULL,
        status_cache_changed,
        CFSTR("io.local.mtmr.status-changed"), NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), NULL,
        media_cache_changed,
        CFSTR("io.local.mtmr.media-cache-changed"), NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), NULL,
        perform_xvpn_ui_toggle,
        CFSTR("io.local.mtmr.xvpn-ui-toggle"), NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
    schedule_mtmr_item_hook_retry(0);
    schedule_media_tick(250U);

    Class touch_bar_class = objc_getClass("NSTouchBar");
    if (touch_bar_class == Nil) {
        return;
    }

    SEL minimize_selector = sel_registerName("minimizeSystemModalTouchBar:");
    Method minimize_method = class_getClassMethod(touch_bar_class, minimize_selector);
    if (minimize_method != NULL) {
        original_minimize_touch_bar =
            (minimize_touch_bar_fn)method_getImplementation(minimize_method);
        method_setImplementation(minimize_method, (IMP)mtmr_delayed_minimize_touch_bar);
    }

    SEL present_selector =
        sel_registerName("presentSystemModalTouchBar:systemTrayItemIdentifier:");
    Method present_method = class_getClassMethod(touch_bar_class, present_selector);
    if (present_method != NULL) {
        original_present_touch_bar =
            (present_touch_bar_fn)method_getImplementation(present_method);
        method_setImplementation(present_method, (IMP)mtmr_present_touch_bar);
    }

    SEL placed_selector = sel_registerName(
        "presentSystemModalTouchBar:placement:systemTrayItemIdentifier:");
    Method placed_method = class_getClassMethod(touch_bar_class, placed_selector);
    if (placed_method != NULL) {
        original_present_placed_touch_bar =
            (present_placed_touch_bar_fn)method_getImplementation(placed_method);
        method_setImplementation(placed_method, (IMP)mtmr_present_placed_touch_bar);
    }
    if (original_minimize_touch_bar != NULL &&
        (original_present_touch_bar != NULL || original_present_placed_touch_bar != NULL)) {
        char path[PATH_MAX];
        helper_path(path, sizeof(path), "transition-hook.ready");
        FILE *file = fopen(path, "w");
        if (file != NULL) {
            (void)fputs("ready\n", file);
            (void)fclose(file);
        }
    }
}

static CGDirectDisplayID builtin_display_id(void) {
    CGDirectDisplayID displays[32];
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(32, displays, &count) != kCGErrorSuccess) {
        return kCGNullDirectDisplay;
    }
    for (uint32_t index = 0; index < count; index++) {
        if (CGDisplayIsBuiltin(displays[index])) {
            return displays[index];
        }
    }
    return kCGNullDirectDisplay;
}

static void *display_services_handle(void) {
    static void *handle = NULL;
    if (handle == NULL) {
        handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW | RTLD_LOCAL);
    }
    return handle;
}

static double mtmr_get_brightness(int ignored_display_id) {
    (void)ignored_display_id;
    void *handle = display_services_handle();
    CGDirectDisplayID display_id = builtin_display_id();
    if (handle == NULL || display_id == kCGNullDirectDisplay) {
        return 1.0;
    }
    display_get_brightness_fn getter = (display_get_brightness_fn)dlsym(handle, "DisplayServicesGetBrightness");
    float value = 1.0f;
    if (getter == NULL || getter(display_id, &value) != 0 || !isfinite(value)) {
        return 1.0;
    }
    return fmax(0.0, fmin(1.0, value));
}

static void mtmr_set_brightness(int ignored_display_id, double level) {
    (void)ignored_display_id;
    void *handle = display_services_handle();
    CGDirectDisplayID display_id = builtin_display_id();
    if (handle == NULL || display_id == kCGNullDirectDisplay) {
        return;
    }
    display_set_brightness_fn setter = (display_set_brightness_fn)dlsym(handle, "DisplayServicesSetBrightness");
    if (setter != NULL) {
        setter(display_id, (float)fmax(0.0, fmin(1.0, level)));
    }
}

#define DYLD_INTERPOSE(replacement, replacee) \
    __attribute__((used)) static struct { \
        const void *replacement; \
        const void *replacee; \
    } interpose_##replacee __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)(uintptr_t)&replacement, \
        (const void *)(uintptr_t)&replacee \
    }

DYLD_INTERPOSE(mtmr_get_brightness, CoreDisplay_Display_GetUserBrightness);
DYLD_INTERPOSE(mtmr_set_brightness, CoreDisplay_Display_SetUserBrightness);
