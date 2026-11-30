#include "d3d9_hook.hpp"
#include "imgui_ui.hpp"
#include "incoming_hook.hpp"
#include <windows.h>
#include <d3d9.h>
#include <imgui.h>
#include <backends/imgui_impl_win32.h>
#include <backends/imgui_impl_dx9.h>
#include <MinHook.h>
#include <atomic>
#include <cstdint>
#include <string>

#pragma comment(lib, "d3d9.lib")
extern IMGUI_IMPL_API LRESULT ImGui_ImplWin32_WndProcHandler(HWND, UINT, WPARAM, LPARAM);

namespace {
using EndSceneFn = HRESULT (WINAPI*)(IDirect3DDevice9*);
using ResetFn = HRESULT (WINAPI*)(IDirect3DDevice9*, D3DPRESENT_PARAMETERS*);
EndSceneFn g_endScene = nullptr;
ResetFn g_reset = nullptr;
WNDPROC g_oldProc = nullptr;
HWND g_hwnd = nullptr;
IDirect3DDevice9* g_device = nullptr;
Config* g_config = nullptr;
std::string* g_targetStatus = nullptr;
std::string g_lastError = "not attempted";
std::atomic<bool> g_imguiReady{false};
std::atomic<bool> g_installing{false};
std::atomic<bool> g_hooksInstalled{false};
bool g_minhookReady = false;

bool IsReadable(const void* p, SIZE_T size) {
    if (!p || !size) return false;
    MEMORY_BASIC_INFORMATION mbi{};
    if (!VirtualQuery(p, &mbi, sizeof(mbi))) return false;
    if (mbi.State != MEM_COMMIT || (mbi.Protect & (PAGE_NOACCESS | PAGE_GUARD))) return false;
    const auto start = reinterpret_cast<std::uintptr_t>(p);
    const auto end = start + size;
    const auto regionEnd = reinterpret_cast<std::uintptr_t>(mbi.BaseAddress) + mbi.RegionSize;
    return end >= start && end <= regionEnd;
}

bool IsExecutable(const void* p) {
    if (!p) return false;
    MEMORY_BASIC_INFORMATION mbi{};
    if (!VirtualQuery(p, &mbi, sizeof(mbi)) || mbi.State != MEM_COMMIT) return false;
    const DWORD protection = mbi.Protect & 0xFF;
    return protection == PAGE_EXECUTE || protection == PAGE_EXECUTE_READ ||
           protection == PAGE_EXECUTE_READWRITE || protection == PAGE_EXECUTE_WRITECOPY;
}

// GTA SA 1.0 US RenderWare's RwD3D9Device global (VA 0xC97C28).
// This reads the device already created by the game; no dummy device is created.
IDirect3DDevice9* GetGameDevice() {
    HMODULE game = GetModuleHandleA("gta_sa.exe");
    if (!game) { g_lastError = "gta_sa.exe module not found"; return nullptr; }
    constexpr std::uintptr_t kPreferredBase = 0x400000;
    constexpr std::uintptr_t kDeviceGlobalVa = 0xC97C28;
    const auto base = reinterpret_cast<std::uintptr_t>(game);
    const auto rva = kDeviceGlobalVa - kPreferredBase;
    auto slot = reinterpret_cast<IDirect3DDevice9**>(base + rva);
    if (!IsReadable(slot, sizeof(*slot))) { g_lastError = "GTA D3D9 device global is not readable (not GTA SA 1.0 US?)"; return nullptr; }
    IDirect3DDevice9* device = *slot;
    if (!IsReadable(device, sizeof(void*))) { g_lastError = "GTA D3D9 device pointer is null or unreadable"; return nullptr; }
    void** vtable = *reinterpret_cast<void***>(device);
    if (!IsReadable(vtable, sizeof(void*) * 43)) { g_lastError = "D3D9 device vtable is unreadable"; return nullptr; }
    if (!IsExecutable(vtable[42]) || !IsExecutable(vtable[16])) { g_lastError = "D3D9 EndScene/Reset entries are not executable"; return nullptr; }
    return device;
}

LRESULT CALLBACK WindowProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (g_imguiReady.load() && LilzyUiIsVisible()) {
        ImGui_ImplWin32_WndProcHandler(hwnd, msg, wp, lp);
        ImGuiIO& io = ImGui::GetIO();
        if (io.WantCaptureMouse || io.WantCaptureKeyboard) return 1;
    }
    return g_oldProc ? CallWindowProc(g_oldProc, hwnd, msg, wp, lp)
                     : DefWindowProc(hwnd, msg, wp, lp);
}

HRESULT WINAPI HookReset(IDirect3DDevice9* dev, D3DPRESENT_PARAMETERS* pp) {
    if (g_imguiReady.load()) ImGui_ImplDX9_InvalidateDeviceObjects();
    const HRESULT hr = g_reset ? g_reset(dev, pp) : D3DERR_INVALIDCALL;
    if (SUCCEEDED(hr) && g_imguiReady.load()) ImGui_ImplDX9_CreateDeviceObjects();
    return hr;
}

bool InitializeImGui(IDirect3DDevice9* dev) {
    D3DDEVICE_CREATION_PARAMETERS cp{};
    if (FAILED(dev->GetCreationParameters(&cp)) || !cp.hFocusWindow) return false;

    IMGUI_CHECKVERSION();
    ImGui::CreateContext();
    ImGuiIO& io = ImGui::GetIO();
    io.IniFilename = nullptr;
    ImGui::StyleColorsDark();
    ImGuiStyle& style = ImGui::GetStyle();
    style.WindowRounding = 10.0f;
    style.FrameRounding = 7.0f;
    style.ScrollbarRounding = 8.0f;
    style.Colors[ImGuiCol_WindowBg] = ImVec4(.02f, .035f, .03f, .96f);
    style.Colors[ImGuiCol_Border] = ImVec4(.08f, .34f, .23f, .8f);

    if (!ImGui_ImplWin32_Init(cp.hFocusWindow)) {
        ImGui::DestroyContext();
        return false;
    }
    if (!ImGui_ImplDX9_Init(dev)) {
        ImGui_ImplWin32_Shutdown();
        ImGui::DestroyContext();
        return false;
    }

    SetLastError(0);
    auto oldProc = reinterpret_cast<WNDPROC>(SetWindowLongPtr(cp.hFocusWindow, GWLP_WNDPROC,
                                                              reinterpret_cast<LONG_PTR>(WindowProc)));
    if (!oldProc && GetLastError() != 0) {
        ImGui_ImplDX9_Shutdown();
        ImGui_ImplWin32_Shutdown();
        ImGui::DestroyContext();
        return false;
    }
    g_oldProc = oldProc;
    g_hwnd = cp.hFocusWindow;
    g_device = dev;
    g_imguiReady.store(true);
    return true;
}

HRESULT WINAPI HookEndScene(IDirect3DDevice9* dev) {
    if (!g_imguiReady.load()) InitializeImGui(dev);
    if (g_imguiReady.load() && g_config && g_targetStatus) {
        ImGui_ImplDX9_NewFrame();
        ImGui_ImplWin32_NewFrame();
        ImGui::NewFrame();
        ImGui::GetIO().MouseDrawCursor = LilzyUiIsVisible();
        IncomingConfigLock();
        LilzyUiRender(*g_config, *g_targetStatus);
        IncomingConfigUnlock();
        ImGui::Render();
        ImGui_ImplDX9_RenderDrawData(ImGui::GetDrawData());
    }
    return g_endScene ? g_endScene(dev) : D3D_OK;
}
}

bool InstallD3D9Overlay(Config* config, std::string* targetStatus) {
    if (g_hooksInstalled.load()) return true;
    if (!config || !targetStatus) return false;
    if (g_installing.exchange(true)) return false;
    g_config = config;
    g_targetStatus = targetStatus;

    IDirect3DDevice9* device = GetGameDevice();
    if (!device) {
        g_installing.store(false);
        return false;
    }
    void** vtable = *reinterpret_cast<void***>(device);
    void* endSceneTarget = vtable[42];
    void* resetTarget = vtable[16];

    MH_STATUS initStatus = MH_Initialize();
    g_minhookReady = initStatus == MH_OK || initStatus == MH_ERROR_ALREADY_INITIALIZED;
    if (!g_minhookReady) {
        g_lastError = "MH_Initialize failed: " + std::to_string(static_cast<int>(initStatus));
        g_installing.store(false);
        return false;
    }

    MH_STATUS endCreate = MH_CreateHook(endSceneTarget, reinterpret_cast<void*>(&HookEndScene),
                                        reinterpret_cast<void**>(&g_endScene));
    MH_STATUS resetCreate = MH_CreateHook(resetTarget, reinterpret_cast<void*>(&HookReset),
                                          reinterpret_cast<void**>(&g_reset));
    if (endCreate != MH_OK || resetCreate != MH_OK) {
        if (endCreate == MH_OK) MH_RemoveHook(endSceneTarget);
        if (resetCreate == MH_OK) MH_RemoveHook(resetTarget);
        g_endScene = nullptr;
        g_reset = nullptr;
        g_lastError = "MH_CreateHook failed (EndScene=" + std::to_string(static_cast<int>(endCreate)) +
                      ", Reset=" + std::to_string(static_cast<int>(resetCreate)) + ")";
        g_installing.store(false);
        return false;
    }

    MH_STATUS endEnable = MH_EnableHook(endSceneTarget);
    MH_STATUS resetEnable = endEnable == MH_OK ? MH_EnableHook(resetTarget) : MH_ERROR_DISABLED;
    if (endEnable != MH_OK || resetEnable != MH_OK) {
        MH_DisableHook(endSceneTarget);
        MH_DisableHook(resetTarget);
        MH_RemoveHook(endSceneTarget);
        MH_RemoveHook(resetTarget);
        g_endScene = nullptr;
        g_reset = nullptr;
        g_lastError = "MH_EnableHook failed (EndScene=" + std::to_string(static_cast<int>(endEnable)) +
                      ", Reset=" + std::to_string(static_cast<int>(resetEnable)) + ")";
        g_installing.store(false);
        return false;
    }

    g_lastError = "OK: EndScene + Reset hooked on the existing GTA device";
    g_hooksInstalled.store(true);
    g_installing.store(false);
    return true;
}

std::string D3D9OverlayStatus() { return g_lastError; }
