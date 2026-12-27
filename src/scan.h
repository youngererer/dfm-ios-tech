#pragma once
#include <cstdint>
#include <cstring>
#include <cstdio>
#include <vector>
#include <algorithm>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include "offsets.h"
#include "mem.h"

// 结构校验：w 是否像一个 UWorld
static inline bool dtProbeWorld(uintptr_t w) {
    uintptr_t lvl = 0;
    if (!vmRead(w + off::kPersistentLevel, &lvl) || !dtPtr(lvl)) return false;

    uintptr_t data = 0; int32_t num = 0;
    if (!vmRead(lvl + off::kLevelActors, &data) || !dtPtr(data)) return false;
    if (!vmRead(lvl + off::kLevelActors + 8, &num)) return false;
    if (num < 1 || num > 50000) return false;

    uintptr_t a0 = 0;
    if (!vmRead(data, &a0) || !dtPtr(a0)) return false;
    uintptr_t vt = 0;
    if (!vmRead(a0, &vt) || !dtPtr(vt)) return false;

    uintptr_t gi = 0;
    if (!vmRead(w + off::kOwningGameInstance, &gi) || !dtPtr(gi)) return false;
    return true;
}

// 在主程序可写段里扫 GWorld（全局 UWorld* 槽位），按结构校验
static inline void* findGWorld(void) {
    const struct mach_header_64* hdr = nullptr;
    intptr_t slide = 0;
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; ++i) {
        const struct mach_header* h = _dyld_get_image_header(i);
        if (h && h->magic == MH_MAGIC_64 && h->filetype == MH_EXECUTE) {
            hdr = (const struct mach_header_64*)h;
            slide = _dyld_get_image_vmaddr_slide(i);
            break;
        }
    }
    if (!hdr) return nullptr;

    const uint8_t* p = (const uint8_t*)(hdr + 1);
    for (uint32_t i = 0; i < hdr->ncmds; ++i) {
        const struct load_command* lc = (const struct load_command*)p;
        if (lc->cmd == LC_SEGMENT_64 && lc->cmdsize >= sizeof(struct segment_command_64)) {
            const struct segment_command_64* seg = (const struct segment_command_64*)lc;
            if ((seg->initprot & VM_PROT_WRITE) && seg->vmsize >= 8 &&
                seg->vmsize <= (512ull << 20) && seg->segname[0] != '\0') {
                uintptr_t start = (uintptr_t)(seg->vmaddr + slide);
                size_t size = (size_t)seg->vmsize;
                const size_t CH = 4u << 20;
                std::vector<uint8_t> buf(CH);
                for (size_t off = 0; off < size; off += CH) {
                    size_t n = std::min(CH, size - off);
                    if (!vmReadBytes(start + off, buf.data(), n)) continue;
                    for (size_t k = 0; k + 8 <= n; k += 8) {
                        uintptr_t v = 0;
                        memcpy(&v, buf.data() + k, 8);
                        if (!dtPtr(v)) continue;
                        if (dtProbeWorld(v)) return (void*)v;
                    }
                }
            }
        }
        p += lc->cmdsize;
    }
    return nullptr;
}
