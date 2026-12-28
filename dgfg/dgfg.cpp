// dgfg: sits in front of AMD's amd_fidelityfx_loader_dx12.dll and tunes FSR frame generation.
// AMD's own loader must be beside this file as amd_fidelityfx_loader_dx12_amd.dll.
// Settings: dgfg.ini beside this file (name=value), or the environment as DGFG_NAME. All default to off = AMD's behaviour.
//   hybrid=1   AMD's allowHybridSpin: sleep for most of the gap between frames instead of spinning
//   fence=1    AMD's allowWaitForSingleObjectOnFence: sleep while waiting for the generated frame
//   relax=US   sleep US microseconds at a time inside the graphics-chip waits AMD's switches do not cover (try 100)
//   async=1    run frame generation on the asynchronous compute queue
//   cap=FPS    hold real frames to FPS, evenly (30 gives 60 shown)
//   margin=MS  variance=F  AMD's pacing safety margin (0.1) and variance factor (0.1)
#include <windows.h>
#include <d3d12.h>
#include <dxgi1_6.h>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <api/include/ffx_api.h>
#include <framegeneration/include/ffx_framegeneration.h>
#include <framegeneration/include/ffx_framegeneration_api_types.h>
#include <framegeneration/include/dx12/ffx_api_framegeneration_dx12.h>

namespace {
HMODULE self{}, real{};
PfnFfxCreateContext pCreate{}; PfnFfxDestroyContext pDestroy{}; PfnFfxConfigure pConfigure{}; PfnFfxQuery pQuery{}; PfnFfxDispatch pDispatch{};
std::wstring dir;
std::string ini;
bool hybrid, fence, async_; int relaxUs; double cap, margin = 0.1, variance = 0.1;
using NtDelay = LONG(WINAPI*)(BOOLEAN, const LARGE_INTEGER*);
NtDelay ntDelay{};
double qpcMs{};   // milliseconds per tick
INIT_ONCE once = INIT_ONCE_STATIC_INIT;

void say(const char* format, ...) {
    char text[600]; va_list a; va_start(a, format); vsnprintf(text, sizeof text, format, a); va_end(a);
    if (FILE* f = _wfopen((dir + L"dgfg.log").c_str(), L"a")) { fprintf(f, "%s\n", text); fclose(f); }
}
std::string setting(const char* name) {
    char value[64]; const std::string env = std::string("DGFG_") + name;
    std::string upper = env; for (auto& c : upper) c = (char)toupper((unsigned char)c);
    const DWORD n = GetEnvironmentVariableA(upper.c_str(), value, sizeof value);
    if (n && n < sizeof value) return value;
    const std::string key = std::string("\n") + name + "=";
    const auto at = ini.find(key); if (at == std::string::npos) return {};
    const auto from = at + key.size(); return ini.substr(from, ini.find_first_of("\r\n", from) - from);
}
double number(const char* name, double fallback) { const auto v = setting(name); return v.empty() ? fallback : atof(v.c_str()); }

void nap(int us) { LARGE_INTEGER t; t.QuadPart = -10LL * us; ntDelay(FALSE, &t); }

// AMD's fence waits (waitForFenceValue) read the clock and the fence over and over. Rest inside those only:
// the frame pacing loop (waitForPerformanceCount) must not oversleep, or every frame lands late and AMD's
// pacing, which follows the measured frame time, slows down step by step (measured: 27 real fps fell to 12).
// The fence loop is recognised by the code after its clock read: test rdi,rdi / je (is there a wait callback?).
std::atomic<long long> naps{}, napTicks{}; 
thread_local long long lastRead; thread_local int run;
decltype(&QueryPerformanceCounter) realQpc = &QueryPerformanceCounter;
BOOL WINAPI restingQpc(LARGE_INTEGER* out) {
    LARGE_INTEGER now; realQpc(&now);
    static const BYTE fenceLoop[]{0x48, 0x85, 0xFF, 0x74};
    if (memcmp(__builtin_return_address(0), fenceLoop, sizeof fenceLoop)) { *out = now; return TRUE; }
    if ((now.QuadPart - lastRead) * qpcMs < 0.02) ++run; else run = 0;
    if (run > 20) {
        const auto before = now.QuadPart; nap(relaxUs); realQpc(&now);
        naps.fetch_add(1, std::memory_order_relaxed); napTicks.fetch_add(now.QuadPart - before, std::memory_order_relaxed);
    }
    lastRead = now.QuadPart; *out = now; return TRUE;
}
bool patchClock() {
    const auto base = reinterpret_cast<BYTE*>(GetModuleHandleW(L"amd_fidelityfx_framegeneration_dx12.dll"));
    if (!base) return false;
    const auto nt = reinterpret_cast<IMAGE_NT_HEADERS*>(base + reinterpret_cast<IMAGE_DOS_HEADER*>(base)->e_lfanew);
    const auto& imports = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    for (auto d = reinterpret_cast<IMAGE_IMPORT_DESCRIPTOR*>(base + imports.VirtualAddress); d->Name; ++d) {
        auto names = reinterpret_cast<IMAGE_THUNK_DATA*>(base + d->OriginalFirstThunk), slots = reinterpret_cast<IMAGE_THUNK_DATA*>(base + d->FirstThunk);
        for (; d->OriginalFirstThunk && names->u1.AddressOfData; ++names, ++slots) {
            if (IMAGE_SNAP_BY_ORDINAL(names->u1.Ordinal)) continue;
            if (strcmp((char*)reinterpret_cast<IMAGE_IMPORT_BY_NAME*>(base + names->u1.AddressOfData)->Name, "QueryPerformanceCounter")) continue;
            DWORD old; if (!VirtualProtect(&slots->u1.Function, 8, PAGE_READWRITE, &old)) return false;
            slots->u1.Function = reinterpret_cast<ULONGLONG>(&restingQpc);
            VirtualProtect(&slots->u1.Function, 8, old, &old); return true;
        }
    }
    return false;
}

void pace() {   // called once per real frame, on the presenting thread
    static long long target{}, since{}; static long counted{};
    LARGE_INTEGER now; realQpc(&now);
    if (cap > 0) {
        const auto period = (long long)(1000.0 / cap / qpcMs);
        target = (now.QuadPart - target > period) ? now.QuadPart : target + period;
        while (now.QuadPart < target) { const double left = (target - now.QuadPart) * qpcMs; nap(left > 0.3 ? (int)((left - 0.2) * 1000) : 50); realQpc(&now); }
    }
    ++counted;
    if (!since) { since = now.QuadPart; counted = 0; }
    const double ms = (now.QuadPart - since) * qpcMs;
    if (ms > 10000) {
        say("real fps %.1f, rests per real frame %.1f, ms rested per real frame %.2f", counted * 1000 / ms,
            counted ? (double)naps.exchange(0) / counted : 0, counted ? napTicks.exchange(0) * qpcMs / counted : 0);
        since = now.QuadPart; counted = 0;
    }
}

BOOL CALLBACK init(PINIT_ONCE, PVOID, PVOID*) {
    wchar_t path[MAX_PATH]; GetModuleFileNameW(self, path, MAX_PATH);
    dir = path; dir.resize(dir.find_last_of(L"\\/") + 1);
    if (FILE* f = _wfopen((dir + L"dgfg.ini").c_str(), L"rb")) { char b[2048]; const auto n = fread(b, 1, sizeof b, f); fclose(f); ini.assign(b, n); }
    ini = "\n" + ini;
    LARGE_INTEGER hz; QueryPerformanceFrequency(&hz); qpcMs = 1000.0 / hz.QuadPart;
    ntDelay = reinterpret_cast<NtDelay>(reinterpret_cast<void*>(GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "NtDelayExecution")));
    hybrid = number("hybrid", 0) != 0; fence = number("fence", 0) != 0; async_ = number("async", 0) != 0;
    relaxUs = (int)number("relax", 0); cap = number("cap", 0); margin = number("margin", 0.1); variance = number("variance", 0.1);
    real = LoadLibraryExW((dir + L"amd_fidelityfx_loader_dx12_amd.dll").c_str(), nullptr, LOAD_WITH_ALTERED_SEARCH_PATH);
    if (real) {
        const auto get = [](const char* n) { return reinterpret_cast<void*>(GetProcAddress(real, n)); };
        pCreate = (PfnFfxCreateContext)get("ffxCreateContext"); pDestroy = (PfnFfxDestroyContext)get("ffxDestroyContext");
        pConfigure = (PfnFfxConfigure)get("ffxConfigure"); pQuery = (PfnFfxQuery)get("ffxQuery"); pDispatch = (PfnFfxDispatch)get("ffxDispatch");
    }
    say("---- dgfg: AMD loader %s; hybrid %d fence %d relax %d us async %d cap %.1f margin %.2f variance %.2f",
        pDispatch ? "loaded" : "NOT FOUND", hybrid, fence, relaxUs, async_, cap, margin, variance);
    return TRUE;
}
bool ready() { InitOnceExecuteOnce(&once, init, nullptr, nullptr); return pCreate && pDestroy && pConfigure && pQuery && pDispatch; }
}

extern "C" {
__declspec(dllexport) ffxReturnCode_t ffxCreateContext(ffxContext* context, ffxCreateContextDescHeader* desc, const ffxAllocationCallbacks* memory) {
    if (!ready()) return FFX_API_RETURN_NO_PROVIDER;
    const bool chain = desc && desc->type == FFX_API_CREATE_CONTEXT_DESC_TYPE_FRAMEGENERATIONSWAPCHAIN_FOR_HWND_DX12;
    const bool generation = desc && desc->type == FFX_API_CREATE_CONTEXT_DESC_TYPE_FRAMEGENERATION;
    if (generation && async_) reinterpret_cast<ffxCreateContextDescFrameGeneration*>(desc)->flags |= FFX_FRAMEGENERATION_ENABLE_ASYNC_WORKLOAD_SUPPORT;
    const auto code = pCreate(context, desc, memory);
    if (chain && code == FFX_API_RETURN_OK) {
        if (hybrid || fence || margin != 0.1 || variance != 0.1) {
            FfxApiSwapchainFramePacingTuning tuning{(float)margin, (float)variance, hybrid, 2, fence};
            ffxConfigureDescFrameGenerationSwapChainKeyValueDX12 set{};
            set.header.type = FFX_API_CONFIGURE_DESC_TYPE_FRAMEGENERATIONSWAPCHAIN_KEYVALUE_DX12;
            set.key = FFX_API_CONFIGURE_FG_SWAPCHAIN_KEY_FRAMEPACINGTUNING; set.ptr = &tuning;
            say("AMD pacing settings: result %u (0 = accepted)", (unsigned)pConfigure(context, &set.header));
        }
        if (relaxUs > 0) say("rest inside wait loops: %s", patchClock() ? "on" : "FAILED");
    }
    if (generation) say("frame generation context: result %u, async %d", (unsigned)code, async_);
    return code;
}
__declspec(dllexport) ffxReturnCode_t ffxDestroyContext(ffxContext* context, const ffxAllocationCallbacks* memory) { return ready() ? pDestroy(context, memory) : FFX_API_RETURN_NO_PROVIDER; }
__declspec(dllexport) ffxReturnCode_t ffxConfigure(ffxContext* context, const ffxConfigureDescHeader* desc) {
    if (!ready()) return FFX_API_RETURN_NO_PROVIDER;
    if (desc && desc->type == FFX_API_CONFIGURE_DESC_TYPE_FRAMEGENERATION) {
        const auto config = const_cast<ffxConfigureDescFrameGeneration*>(reinterpret_cast<const ffxConfigureDescFrameGeneration*>(desc));
        if (config->frameGenerationEnabled) { if (async_) config->allowAsyncWorkloads = true; pace(); }
    }
    return pConfigure(context, desc);
}
__declspec(dllexport) ffxReturnCode_t ffxQuery(ffxContext* context, ffxQueryDescHeader* desc) { return ready() ? pQuery(context, desc) : FFX_API_RETURN_NO_PROVIDER; }
__declspec(dllexport) ffxReturnCode_t ffxDispatch(ffxContext* context, const ffxDispatchDescHeader* desc) { return ready() ? pDispatch(context, desc) : FFX_API_RETURN_NO_PROVIDER; }
BOOL WINAPI DllMain(HINSTANCE module, DWORD reason, LPVOID) { if (reason == DLL_PROCESS_ATTACH) self = module; return TRUE; }
}
