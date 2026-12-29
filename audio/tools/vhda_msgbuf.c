#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <IOKit/IOKitLib.h>
#include <mach/mach.h>

int main(void) {
    io_iterator_t iter = 0;
    kern_return_t kr = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("VoodooHDADevice"), &iter);
    if (kr != KERN_SUCCESS) {
        fprintf(stderr, "IOServiceGetMatchingServices failed: 0x%x\n", kr);
        return 1;
    }
    io_service_t svc = IOIteratorNext(iter);
    IOObjectRelease(iter);
    if (!svc) {
        fprintf(stderr, "VoodooHDADevice not found\n");
        return 2;
    }
    io_connect_t conn = 0;
    kr = IOServiceOpen(svc, mach_task_self(), 0, &conn);
    IOObjectRelease(svc);
    if (kr != KERN_SUCCESS) {
        fprintf(stderr, "IOServiceOpen failed: 0x%x\n", kr);
        return 3;
    }
    mach_vm_address_t addr = 0;
    mach_vm_size_t size = 0;
    kr = IOConnectMapMemory64(conn, 0x2000, mach_task_self(), &addr, &size, kIOMapAnywhere | kIOMapReadOnly);
    if (kr != KERN_SUCCESS) {
        fprintf(stderr, "IOConnectMapMemory64(0x2000) failed: 0x%x\n", kr);
        IOServiceClose(conn);
        return 4;
    }
    fprintf(stderr, "Mapped %llu bytes\n", (unsigned long long)size);
    fwrite((const void *)addr, 1, (size_t)size, stdout);
    IOConnectUnmapMemory64(conn, 0x2000, mach_task_self(), addr);
    IOServiceClose(conn);
    return 0;
}
