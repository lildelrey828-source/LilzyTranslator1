#include "incoming_hook.hpp"
#include "translator.hpp"
#include "imgui_ui.hpp"
#include <windows.h>
#include <MinHook.h>
#include <RakHook/rakhook.hpp>
#include <atomic>
#include <bit>
#include <utility>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>

namespace {
std::string g_backendStatus = "not initialized";
constexpr unsigned char kRpcChat = 101;
constexpr unsigned char kRpcSetPlayerName = 11;
constexpr unsigned char kRpcServerJoin = 137;
constexpr unsigned char kRpcServerQuit = 138;

struct MinHookBackend {
    static bool initialize() {
        const MH_STATUS status = MH_Initialize();
        g_ownsMinHook = (status == MH_OK);
        g_backendStatus = (status == MH_OK || status == MH_ERROR_ALREADY_INITIALIZED)
            ? "MinHook ready" : "MH_Initialize failed: " + std::to_string(static_cast<int>(status));
        return status == MH_OK || status == MH_ERROR_ALREADY_INITIALIZED;
    }
    static void uninitialize() {
        if (g_ownsMinHook) {
            MH_Uninitialize();
            g_ownsMinHook = false;
        }
    }

    template <typename Fn, auto Detour>
    struct adapter;

    template <auto Detour, typename R, typename... Args>
    struct adapter<R(__cdecl *)(Args...), Detour> {
        using fn_t = R(__cdecl *)(Args...);
        static inline fn_t trampoline = nullptr;
        static R __cdecl thunk(Args... args) {
            return Detour(trampoline, std::forward<Args>(args)...);
        }
    };

    template <auto Detour, typename R, typename... Args>
    struct adapter<R(__stdcall *)(Args...), Detour> {
        using fn_t = R(__stdcall *)(Args...);
        static inline fn_t trampoline = nullptr;
        static R __stdcall thunk(Args... args) {
            return Detour(trampoline, std::forward<Args>(args)...);
        }
    };

    template <auto Detour, typename R, typename This, typename... Args>
    struct adapter<R(__thiscall *)(This, Args...), Detour> {
        using fn_t = R(__thiscall *)(This, Args...);
        static inline fn_t trampoline = nullptr;
        static R __fastcall thunk(This self, void*, Args... args) {
            return Detour(trampoline, self, std::forward<Args>(args)...);
        }
    };

    template <typename Fn, auto Detour>
    struct hook {
        using adapter_t = adapter<Fn, Detour>;
        using fn_t = typename adapter_t::fn_t;
        explicit hook(Fn target) : target_(std::bit_cast<void*>(target)) {
            const MH_STATUS status = MH_CreateHook(target_, std::bit_cast<void*>(&adapter_t::thunk),
                                                   std::bit_cast<void**>(&adapter_t::trampoline));
            created_ = status == MH_OK;
            if (!created_)
                g_backendStatus = "MH_CreateHook failed: " + std::to_string(static_cast<int>(status));
        }
        ~hook() {
            if (created_) {
                if (enabled_) MH_DisableHook(target_);
                MH_RemoveHook(target_);
            }
        }
        bool install() {
            if (!created_ || enabled_) return false;
            const MH_STATUS status = MH_EnableHook(target_);
            if (status != MH_OK) {
                g_backendStatus = "MH_EnableHook failed: " + std::to_string(static_cast<int>(status));
                return false;
            }
            enabled_ = true;
            return true;
        }
        bool uninstall() {
            if (!created_ || !enabled_) return false;
            if (MH_DisableHook(target_) != MH_OK) return false;
            enabled_ = false;
            return true;
        }
        Fn get_original() { return adapter_t::trampoline; }
    private:
        void* target_ = nullptr;
        bool created_ = false;
        bool enabled_ = false;
    };
private:
    static inline bool g_ownsMinHook = false;
};
using RakHook = rakhook::hooker<MinHookBackend>;

struct IncomingTask { Config config; unsigned short playerId=0; std::string playerName, text; };
Config* g_config=nullptr;
std::string* g_status=nullptr;
std::mutex g_stateMutex, g_queueMutex;
std::unordered_map<unsigned short,std::string> g_playerNames;
std::condition_variable g_queueCv;
std::deque<IncomingTask> g_queue;
std::atomic<bool> g_workerStarted{false}, g_hookInstalled{false}, g_callbackAttached{false};

bool ReadString8(RakNet::BitStream* bs, std::string& out) {
    if (!bs) return false;
    unsigned char length=0;
    if (!bs->Read(length)) return false;
    if (!length) { out.clear(); return true; }
    if (bs->GetNumberOfUnreadBits() < static_cast<unsigned int>(length)*8u) return false;
    char buffer[256]{};
    if (!bs->Read(buffer,length)) return false;
    out.assign(buffer,length);
    return true;
}
void WorkerLoop() {
    for (;;) {
        IncomingTask task;
        {
            std::unique_lock<std::mutex> lock(g_queueMutex);
            g_queueCv.wait(lock, [] { return !g_queue.empty(); });
            task=std::move(g_queue.front()); g_queue.pop_front();
        }
        std::string translated,error;
        if (TranslateText(task.config,task.text,translated,error,true))
            LilzyHudPushTranslation(task.playerId,task.playerName.c_str(),task.text.c_str(),translated.c_str());
    }
}
void StartWorker() {
    bool expected=false;
    if (g_workerStarted.compare_exchange_strong(expected,true)) std::thread(WorkerLoop).detach();
}
void QueueIncoming(unsigned short id,const std::string& name,const std::string& text,const Config& cfg) {
    if (text.empty()) return;
    { std::lock_guard<std::mutex> lock(g_queueMutex); if(g_queue.size()>=24) g_queue.pop_front(); g_queue.push_back({cfg,id,name,text}); }
    g_queueCv.notify_one();
}

bool OnReceiveRpc(unsigned char& rpcId,RakNet::BitStream* bs) {
    if (!bs) return true;
    // Names are cached only for display. Sender matching is always numeric ID.
    if (rpcId==kRpcServerJoin) {
        unsigned short id=0; int color=0; unsigned char npc=0; std::string name;
        if(bs->Read(id)&&bs->Read(color)&&bs->Read(npc)&&ReadString8(bs,name)) { std::lock_guard<std::mutex> lock(g_stateMutex); g_playerNames[id]=name; }
        return true;
    }
    if (rpcId==kRpcSetPlayerName) {
        unsigned short id=0; unsigned char success=0; std::string name;
        if(bs->Read(id)&&ReadString8(bs,name)&&bs->Read(success)&&success) { std::lock_guard<std::mutex> lock(g_stateMutex); g_playerNames[id]=name; }
        return true;
    }
    if (rpcId==kRpcServerQuit) {
        unsigned short id=0; unsigned char reason=0;
        if(bs->Read(id)&&bs->Read(reason)) {
            std::lock_guard<std::mutex> lock(g_stateMutex);
            g_playerNames.erase(id);
            if(g_config&&g_config->playerFilterEnabled&&g_config->targetPlayerId==id) {
                g_config->targetPlayerId=-1; g_config->playerFilterEnabled=false; SaveConfig(*g_config);
            }
        }
        return true;
    }
    // Only RPC 101 CHAT carries a sender ID. Server messages without one are ignored.
    if(rpcId!=kRpcChat||!g_config) return true;
    Config snapshot;
    { std::lock_guard<std::mutex> lock(g_stateMutex); snapshot=*g_config; }
    if(!snapshot.enabled||!snapshot.incoming||!snapshot.playerFilterEnabled||snapshot.targetPlayerId<0) return true;
    unsigned short senderId=0; std::string message;
    // SAMP.Lua incoming CHAT layout: uint16 playerId + string8 text.
    if(!bs->Read(senderId)||!ReadString8(bs,message)) return true;
    if(senderId>1004||senderId!=static_cast<unsigned short>(snapshot.targetPlayerId)) return true;
    std::string displayName;
    {
        std::lock_guard<std::mutex> lock(g_stateMutex);
        const auto it = g_playerNames.find(senderId);
        // The observer can be installed after players have already joined.
        // Missing name metadata must never suppress an otherwise valid chat RPC.
        displayName = (it == g_playerNames.end() || it->second.empty())
            ? "Player ID " + std::to_string(senderId) : it->second;
    }
    QueueIncoming(senderId, displayName, message, snapshot);
    return true;
}
}

bool InstallIncomingRpcHook(Config* config,std::string* status) {
    if (g_hookInstalled.load()) return true;
    if (!config) return false;
    g_config = config;
    g_status = status;
    StartWorker();

    // Verify RakHook's own version table before attempting any detours.
    RakHook::versions.update();
    const std::uintptr_t base = RakHook::versions.base();
    if (!base || !RakHook::versions.valid()) {
        if (g_status) *g_status = "RakHook: samp.dll entry point tidak dikenali oleh tabel DL-R1.";
        return false;
    }

    const auto& offsets = RakHook::versions.get();
    const auto sampInfo = *reinterpret_cast<std::uintptr_t*>(base + offsets.samp_info);
    if (!sampInfo || !*reinterpret_cast<void**>(sampInfo + offsets.rakclient_interface)) {
        if (g_status) *g_status = "RakHook: RakClientInterface belum siap.";
        return false;
    }

    bool expected = false;
    if (g_callbackAttached.compare_exchange_strong(expected, true))
        RakHook::on_receive_rpc += &OnReceiveRpc;
    if (!RakHook::initialize()) {
        if (g_status) *g_status = "RakHook gagal memasang hook RakClient/HandleRPCPacket. Backend: " + g_backendStatus;
        return false;
    }
    g_hookInstalled.store(true);
    if (g_status) *g_status = "Incoming RPC aktif (SA-MP 0.3.DL-R1). Lock Player memakai ID.";
    return true;
}

void IncomingConfigLock() { g_stateMutex.lock(); }
void IncomingConfigUnlock() { g_stateMutex.unlock(); }
