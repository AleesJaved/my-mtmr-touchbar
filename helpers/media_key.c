#include <IOKit/IOKitLib.h>
#include <IOKit/hidsystem/IOHIDLib.h>
#include <IOKit/hidsystem/ev_keymap.h>
#include <mach/mach.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <strings.h>

static io_connect_t event_driver(void) {
    io_iterator_t iterator = IO_OBJECT_NULL;
    io_service_t service = IO_OBJECT_NULL;
    io_connect_t connection = IO_OBJECT_NULL;

    if (IOServiceGetMatchingServices(kIOMainPortDefault,
                                     IOServiceMatching(kIOHIDSystemClass),
                                     &iterator) != KERN_SUCCESS) {
        return IO_OBJECT_NULL;
    }
    service = IOIteratorNext(iterator);
    IOObjectRelease(iterator);
    if (service == IO_OBJECT_NULL) return IO_OBJECT_NULL;
    kern_return_t result = IOServiceOpen(service, mach_task_self(),
                                         kIOHIDParamConnectType, &connection);
    IOObjectRelease(service);
    return result == KERN_SUCCESS ? connection : IO_OBJECT_NULL;
}

static kern_return_t post_aux_key(io_connect_t connection, uint8_t key,
                                  uint8_t state) {
    NXEventData event;
    IOGPoint location = {0, 0};
    bzero(&event, sizeof(event));
    event.compound.subType = NX_SUBTYPE_AUX_CONTROL_BUTTONS;
    event.compound.misc.L[0] = ((uint32_t)key << 16) | ((uint32_t)state << 8);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    kern_return_t result = IOHIDPostEvent(connection, NX_SYSDEFINED, location,
                                          &event, kNXEventDataVersion, 0, FALSE);
#pragma clang diagnostic pop
    return result;
}

int main(int argc, char **argv) {
    if (argc != 2) return 64;
    char *end = NULL;
    long requested = strtol(argv[1], &end, 10);
    if (end == argv[1] || *end != '\0' || requested < 0 || requested > UINT8_MAX) {
        return 64;
    }

    io_connect_t connection = event_driver();
    if (connection == IO_OBJECT_NULL) return 1;
    kern_return_t down = post_aux_key(connection, (uint8_t)requested, NX_KEYDOWN);
    kern_return_t up = post_aux_key(connection, (uint8_t)requested, NX_KEYUP);
    IOServiceClose(connection);
    return down == KERN_SUCCESS && up == KERN_SUCCESS ? 0 : 1;
}
