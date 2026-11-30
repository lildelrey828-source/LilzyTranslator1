LILZY TRANSLATOR ASI — VERSION 5.1 (SOURCE REPAIR)

This source package keeps the product version at Version 5.1. It contains a repair pass for the two reported runtime failures: the ImGui D3D9 overlay bootstrap and the incoming RPC hook backend.

CHANGES IN THIS REPAIR PASS
- D3D9 no longer creates a HAL/REF dummy device. It reads the existing GTA SA 1.0 US RenderWare D3D9 device pointer at the documented game global (VA 0xC97C28), validates the device/vtable, then installs EndScene and Reset hooks with MinHook.
- Removed the hand-written 5-byte x86 patch/trampoline from the D3D9 overlay path. That patch copied a fixed number of bytes without instruction decoding/relocation and was not a safe general-purpose hook.
- ImGui initialization now occurs on the game's rendering thread, after the actual game device reaches EndScene. Reset invalidates and recreates ImGui device objects.
- The RakHook MinHook adapter now bridges x86 __thiscall targets through __fastcall thunks. This is the calling-convention adapter pattern used by RakHook's supported MinHook wrapper; the previous custom wrapper installed the detour without that ABI bridge.
- MinHook initialization accepts MH_ERROR_ALREADY_INITIALIZED so it can coexist with another component that initialized MinHook first.
- Incoming hook initialization checks RakHook's supported SA-MP entry-point table and RakClientInterface pointer before attempting hooks. More specific backend failures are retained for the status/log.
- Incoming translation no longer drops a matching sender just because their name was not cached before the hook was installed. It displays a Player ID fallback and still queues translation.
- Startup retries the incoming and D3D9 hook bootstrap for a bounded period instead of making a single immediate attempt.
- User-facing version labels use “Version 5.1”.

COMPATIBILITY ASSUMPTIONS
- Target: 32-bit GTA San Andreas 1.0 US with SA-MP 0.3.DL-R1.
- D3D9 device lookup uses the GTA SA 1.0 US RenderWare global at VA 0xC97C28. Other GTA executable builds are not supported by this address map.
- RakHook's built-in version table includes SA-MP 0.3.DL-R1. The code refuses to guess offsets if the loaded samp.dll entry point is not in that table.
- Incoming RPC 101 parsing follows the SAMP.Lua DL/R1 event layout: uint16 player ID followed by string8 text. ServerJoin, ServerQuit, and SetPlayerName metadata use the corresponding SAMP.Lua field layouts.

BUILD
1. Use Windows with Visual Studio 2022 and the “Desktop development with C++” workload.
2. Run scripts/setup_dependencies.ps1 from PowerShell (Git and internet required).
3. Open LilzyTranslator.vcxproj.
4. Select Release | Win32 and build.
5. Expected output: bin\Release\LilzyTranslator.asi

The GitHub Actions workflow also builds Release | Win32 and uploads the ASI artifact.

IMPORTANT TEST STATUS
This environment does not contain the Windows SDK, DirectX 9 headers, or an x86 MSVC toolchain, so it cannot compile or run the ASI here. The source changes are reasoned against the included code and the published RakHook/SAMP.Lua interfaces, but they are not yet a verified in-game build. Keep a backup of the original ASI and test this build on a clean GTA SA 1.0 US + SA-MP 0.3.DL-R1 setup before replacing it in your main game folder.

CONFIGURATION
lilzy_translator.ini is stored beside the GTA executable. The API key is plain text in this file; do not share it.
