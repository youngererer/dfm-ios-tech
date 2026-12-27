#pragma once
#include <cstdint>
#include <cstring>
#include <mach/mach.h>
#include <mach/mach_vm.h>

// 安全读：非法地址返回 false，不崩
inline bool vmReadBytes(uintptr_t addr, void* dst, size_t n) {
    if (!addr || !dst || !n) return false;
    mach_vm_size_t out = 0;
    kern_return_t kr = mach_vm_read_overwrite(mach_task_self(),
                                              (mach_vm_address_t)addr,
                                              (mach_vm_size_t)n,
                                              (mach_vm_address_t)dst,
                                              &out);
    return kr == KERN_SUCCESS && out == n;
}

template <class T>
inline bool vmRead(uintptr_t addr, T* out) {
    return vmReadBytes(addr, out, sizeof(T));
}

template <class T>
inline bool vmWrite(uintptr_t addr, const T& v) {
    kern_return_t kr = mach_vm_write(mach_task_self(),
                                     (mach_vm_address_t)addr,
                                     (vm_offset_t)&v,
                                     (mach_msg_type_number_t)sizeof(T));
    return kr == KERN_SUCCESS;
}

// 看起来像用户态指针（arm64 iOS）
inline bool dtPtr(uintptr_t p) {
    return p >= 0x100000000ULL && p < 0x800000000000ULL && (p & 7) == 0;
}
