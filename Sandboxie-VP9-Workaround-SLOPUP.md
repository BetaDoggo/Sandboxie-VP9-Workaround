# Making a Store-only (AppX) Media Foundation Codec Work Inside a Sandboxie Box

> **Use case solved:** A game running inside a Sandboxie-Plus sandbox needs the **VP9** video
> decoder. The VP9 decoder ships only as a Microsoft Store / AppX package
> (`msvp9dec_store.dll`), which the sandbox cannot enumerate. This document explains *why*
> that breaks and *exactly* how to bridge the real decoder into the sandboxed process so VP9
> playback works, and how to replicate the whole setup.

The working example targets **VP9**, but the technique generalizes to any Store/AppX
MF transform (HEVC, AV1, etc.) that a sandboxed Win32 app needs.

---

## Table of Contents
1. [The Problem](#1-the-problem)
2. [Why the Obvious Fixes Fail](#2-why-the-obvious-fixes-fail)
3. [The Solution — Architecture](#3-the-solution--architecture)
4. [The Full Runtime Chain](#4-the-full-runtime-chain)
5. [Components & Source Code](#5-components--source-code)
6. [GUID / CLSID Reference](#6-guid--clsid-reference)
7. [Step-by-Step Replication](#7-step-by-step-replication)
8. [Verification](#8-verification)
9. [Critical Gotchas (hard-won)](#9-critical-gotchas-hard-won)
10. [Troubleshooting](#10-troubleshooting)
11. [Adapting to Another Codec](#11-adapting-to-another-codec)

---

## 1. The Problem

The game decodes its cutscene videos with **Media Foundation** (MF). On a clean Windows
install, the VP9 decoder is provided by the *"VP9 Video Extensions"* Store package — a
WinRT/AppX component (`msvp9dec_store.dll`), **not** a classic COM DLL registered in the
normal `HKCR\CLSID` hive.

Two things conspire to break this inside Sandboxie:

- **(a) AppX enumeration gap.** Store MFTs are discovered through the AppX/package
  infrastructure, which a sandboxed Win32 process does not participate in. So the VP9
  decoder simply never shows up.
- **(b) Registry virtualization defeats classic-COM registration.** Even if you wrap the
  decoder in a classic-COM MFT and register it in the registry, Sandboxie virtualizes the
  registry. The wrapper's entries *are* present and *are* enumerable inside the box, but
  `MFTEnumEx` (mfplat) **silently skips user-registered MFTs** under Sandboxie's
  registry virtualization layer. Result: the decoder is invisible to the game regardless.

So neither "install the Store codec" nor "register a classic COM wrapper" works alone.

---

## 2. Why the Obvious Fixes Fail

| Attempt | Result |
|---|---|
| Install VP9 Video Extensions from the Store | The package is invisible to the sandboxed process (AppX isolation). |
| Copy `msvp9dec_store.dll` next to the game + `LoadLibrary` | It's a WinRT component; `LoadLibrary` + `GetProcAddress` gives nothing usable (no `DllGetClassObject`). |
| Register a classic-COM shim MFT in the registry (`regsvr32`) | Registry entry appears in-box, but `MFTEnumEx` skips it (registry-virtualization quirk). |
| `OpenKeyPath` / `ReadFilePath` to expose the registry/file to the box | Registry data is already visible; the problem is mfplat's enumeration filter, not visibility. |
| `MFInvalidateMFTEnumCache()` | No effect — the cache isn't the issue. |

The breakthrough was finding an mfplat API that registers the MFT **in process memory**
rather than relying on the (virtualized) registry.

---

## 3. The Solution — Architecture

Three DLLs cooperate:

```
                Sandboxie box process (e.g. the game)
   ┌─────────────────────────────────────────────────────────────┐
   │  1. vp9local.dll  ──(injected via InjectDll64 into every proc)│
   │     DllMain → worker thread:                                  │
   │       load mfplat → MFTRegisterLocalByCLSID(SHIM_CLSID, VP9…) │
   │       registers the shim as a *local* (per-process) MFT        │
   │                                                                │
   │  2. Game calls MFTEnumEx(VP9) → finds the shim  ✅             │
   │     (local MFTs live in mfplat's in-memory list, which         │
   │      Sandboxie cannot virtualize — this is the key trick)      │
   │                                                                │
   │  3. Game calls CoCreateInstance(SHIM_CLSID)                    │
   │     COM reads HKCR\CLSID\{SHIM}\InprocServer32 =               │
   │         C:\VP9Codecs\vp9shim.dll  (host registry, read-through)│
   │                                                                │
   │  4. vp9shim.dll!DllGetClassObject → factory → CreateInstance   │
   │       loads C:\VP9Codecs\msvp9dec_store.dll                    │
   │       via DllGetActivationFactory("WebmMfVp8DecLib.MSMfVp9Dec")│
   │       → ActivateInstance → QueryInterface(IMFTransform)        │
   │       returns the REAL decoder                                 │
   │                                                                │
   │  5. Game decodes VP9 frames with the real IMFTransform   ✅    │
   └─────────────────────────────────────────────────────────────┘
```

The essential insight: **`MFTRegisterLocalByCLSID`** puts the MFT into mfplat's *local*
(per-process) table. `MFTEnumEx` consults that in-memory table — and because it is in
process memory, Sandboxie's registry virtualization cannot interfere with it. This is the
single fact that makes the whole scheme work.

---

## 4. The Full Runtime Chain

1. **Injection.** Sandboxie's `InjectDll64` directive forces `vp9local.dll` into every
   64-bit process started in the box (the game *and* its child processes).
2. **Local registration.** In `DllMain`, `vp9local.dll` spawns a worker thread that waits
   for `mfplat.dll` to be loaded (polling up to 6 s, then force-loading it), calls
   `MFStartup`, then calls **`MFTRegisterLocalByCLSID`** with the shim CLSID and the
   VP9→NV12/IYUV type info. The shim now appears in this process's local MFT list.
3. **Enumeration.** When the game asks Media Foundation for a VP9 decoder, `MFTEnumEx`
   returns the shim (it survived enumeration because it's local, not registry-only).
4. **Instantiation.** The game activates the decoder via `CoCreateInstance(SHIM_CLSID)`.
   COM resolves the CLSID through the **host** registry (`HKCR\CLSID\{SHIM}\InprocServer32`
   → `C:\VP9Codecs\vp9shim.dll`), which the box reads through.
5. **Bridge to the real decoder.** `vp9shim.dll`'s class factory loads
   `msvp9dec_store.dll` from its own directory, obtains the WinRT activation factory
   (`DllGetActivationFactory` + `ActivateInstance` for `WebmMfVp8DecLib.MSMfVp9Dec`), and
   returns the real decoder's `IMFTransform`. Decoding proceeds normally.

---

## 5. Components & Source Code

### 5a. `vp9local.dll` — the injected registrar

Compiled to a 64-bit DLL; injected by Sandboxie. On `DLL_PROCESS_ATTACH` it starts a worker
that registers the shim as a local MFT. Keep it **deliberately simple** — no config files,
no process-name filtering; it activates in every process it lands in (harmless in processes
that never touch mfplat).

```cpp
// vp9local.cpp
// Build: g++ -shared -O2 -m64 vp9local.cpp -o vp9local.dll -lkernel32 -lole32 -luser32
#include <windows.h>
#include <objbase.h>
#include <string.h>

typedef struct { GUID guidMajorType; GUID guidSubtype; } MFT_REGISTER_TYPE_INFO;
typedef HRESULT (WINAPI *RegByCLSID_t)(const GUID*, const GUID*, const wchar_t*, UINT32, UINT32, const MFT_REGISTER_TYPE_INFO*, UINT32, const MFT_REGISTER_TYPE_INFO*);
typedef HRESULT (WINAPI *MFStartup_t)(ULONG, DWORD);

static const GUID CLSID_SHIM = {0x4E9F2A7B,0x8C3D,0x4B1E,{0x9A,0x6F,0x3D,0x5C,0x2E,0x1F,0x0A,0x8B}};
static const GUID CAT_VDEC    = {0xd6c02d4b,0x6833,0x45b4,{0x97,0x1a,0x05,0xa4,0xb0,0x4b,0xab,0x91}};
static const GUID MF_Video    = {0x73646976,0x0000,0x0010,{0x80,0x00,0x00,0xAA,0x00,0x38,0x9B,0x71}};
static const GUID VP90        = {0x30395056,0x0000,0x0010,{0x80,0x00,0x00,0xAA,0x00,0x38,0x9B,0x71}};
static const GUID NV12        = {0x3231564E,0x0000,0x0010,{0x80,0x00,0x00,0xAA,0x00,0x38,0x9B,0x71}};
static const GUID IYUV        = {0x56555949,0x0000,0x0010,{0x80,0x00,0x00,0xAA,0x00,0x38,0x9B,0x71}};

static HMODULE g_hMod = NULL;

static void Log(const wchar_t* s){
    wchar_t path[MAX_PATH];
    if(!g_hMod || !GetModuleFileNameW(g_hMod, path, MAX_PATH)) return;
    wchar_t* p = wcsrchr(path, L'\\'); if(!p) return;
    wcscpy_s(p + 1, MAX_PATH - (p + 1 - path), L"vp9local_log.txt");
    HANDLE h = CreateFileW(path, FILE_APPEND_DATA, FILE_SHARE_READ|FILE_SHARE_WRITE, NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if(h!=INVALID_HANDLE_VALUE){ DWORD w; WriteFile(h,s,(DWORD)(wcslen(s)*2),&w,NULL); WriteFile(h,L"\r\n",4,&w,NULL); CloseHandle(h); }
}

static DWORD WINAPI Worker(LPVOID){
    Log(L"worker start");
    HMODULE m=NULL;
    for(int i=0;i<600 && !m;i++){ m=GetModuleHandleW(L"mfplat.dll"); if(!m) Sleep(10); }
    if(!m){ Log(L"force-load mfplat"); m=LoadLibraryW(L"mfplat.dll"); }
    if(!m){ Log(L"FAIL no mfplat"); return 0; }
    Log(L"mfplat loaded");
    CoInitializeEx(NULL, COINIT_MULTITHREADED);
    auto SU=(MFStartup_t)GetProcAddress(m,"MFStartup");
    auto Reg=(RegByCLSID_t)GetProcAddress(m,"MFTRegisterLocalByCLSID");
    if(SU) SU(0x10070,0);
    if(Reg){
        MFT_REGISTER_TYPE_INFO inT[1]  = { { MF_Video, VP90 } };
        MFT_REGISTER_TYPE_INFO outT[2] = { { MF_Video, NV12 }, { MF_Video, IYUV } };
        HRESULT hr = Reg(&CLSID_SHIM,&CAT_VDEC,L"VP9 Shim Decoder (local)",1,1,inT,2,outT);
        wchar_t buf[80]; wsprintfW(buf,L"MFTRegisterLocalByCLSID hr=0x%08lx",(unsigned long)hr); Log(buf);
    } else Log(L"FAIL no MFTRegisterLocalByCLSID");
    return 0;
}

BOOL APIENTRY DllMain(HMODULE hMod, DWORD reason, LPVOID){
    if(reason==DLL_PROCESS_ATTACH){
        g_hMod = hMod;
        DisableThreadLibraryCalls(hMod);
        wchar_t b[64]; wsprintfW(b,L"DLL_PROCESS_ATTACH pid=%lu",GetCurrentProcessId()); Log(b);
        HANDLE h=CreateThread(NULL,0,Worker,NULL,0,NULL); if(h) CloseHandle(h);
    }
    return TRUE;
}
```

### 5b. `vp9shim.dll` — the classic-COM bridge

A classic-COM MFT. Its class factory does *not* decode anything itself; on
`CreateInstance` it loads `msvp9dec_store.dll` from its own folder, reaches the WinRT
activation factory via `DllGetActivationFactory`/`ActivateInstance`, and hands back the
real decoder's interface. It also exports `DllRegisterServer` so it can be registered with
`regsvr32`.

```cpp
// vp9shim.cpp
// Build: g++ -shared -O2 -m64 vp9shim.cpp -o vp9shim.dll -lkernel32 -lole32 -ladvapi32 -luser32
#include <windows.h>
#include <objbase.h>
#include <string.h>

typedef struct HSTRING__* HSTRING;
typedef HRESULT (WINAPI *WinCreateStr_t)(LPCWSTR, UINT32, HSTRING*);
typedef HRESULT (WINAPI *WinDeleteStr_t)(HSTRING);
typedef HRESULT (WINAPI *DllGetActivationFactory_t)(HSTRING, void**);

struct IAFVtbl {  // WinRT IActivationFactory: IUnknown(3) + IInspectable(3) + ActivateInstance
    HRESULT (__stdcall *QI)(void*, const IID*, void**);
    ULONG   (__stdcall *AddRef)(void*);
    ULONG   (__stdcall *Release)(void*);
    void*   insp3; void* insp4; void* insp5;
    HRESULT (__stdcall *ActivateInstance)(void*, void**);
};

static const GUID L_IID_IUnknown      = {0x00000000,0x0000,0x0000,{0xC0,0x00,0x00,0x00,0x00,0x00,0x00,0x46}};
static const GUID L_IID_IClassFactory = {0x00000001,0x0000,0x0000,{0xC0,0x00,0x00,0x00,0x00,0x00,0x00,0x46}};
static const GUID CLSID_VP9SHIM       = {0x4e9f2a7b,0x8c3d,0x4b1e,{0x9a,0x6f,0x3d,0x5c,0x2e,0x1f,0x0a,0x8b}};
static const GUID CAT_VideoDecoder    = {0xd6c02d4b,0x6833,0x45b4,{0x97,0x1a,0x05,0xa4,0xb0,0x4b,0xab,0x91}};

static HMODULE g_hMod = NULL;
static inline BOOL EqP(const GUID* a, const GUID* b){ return memcmp(a,b,sizeof(GUID))==0; }
static inline BOOL EqR(REFGUID a, REFGUID b){ return memcmp(&a,&b,sizeof(GUID))==0; }

// ---------- class factory ----------
static HRESULT __stdcall CF_QI(void* self, const IID* iid, void** ppv){
    if(!ppv) return E_POINTER; *ppv=NULL;
    if(EqP(iid,&L_IID_IUnknown) || EqP(iid,&L_IID_IClassFactory)){ *ppv=self; return S_OK; }
    return E_NOINTERFACE;
}
static ULONG __stdcall CF_AddRef(void* self){ return 1; }
static ULONG __stdcall CF_Release(void* self){ return 1; }
static HRESULT __stdcall CF_LockServer(void* self, BOOL f){ return S_OK; }

static HRESULT __stdcall CF_CreateInstance(void* self, void* pUnkOuter, const IID* iid, void** ppv){
    if(!ppv) return E_POINTER; *ppv=NULL;
    if(pUnkOuter) return CLASS_E_NOAGGREGATION;

    wchar_t path[MAX_PATH]; if(!GetModuleFileNameW(g_hMod, path, MAX_PATH)) return E_FAIL;
    wchar_t* s = wcsrchr(path,L'\\'); if(!s) return E_FAIL; *(s+1)=0;
    wcscat_s(path, MAX_PATH, L"msvp9dec_store.dll");

    HMODULE dll = LoadLibraryExW(path, NULL, LOAD_WITH_ALTERED_SEARCH_PATH);
    if(!dll) return HRESULT_FROM_WIN32(GetLastError());
    auto DGA = (DllGetActivationFactory_t)GetProcAddress(dll,"DllGetActivationFactory");
    if(!DGA) return E_FAIL;

    HMODULE com = GetModuleHandleW(L"combase.dll");
    auto CreateStr = (WinCreateStr_t)GetProcAddress(com,"WindowsCreateString");
    auto DelStr    = (WinDeleteStr_t)GetProcAddress(com,"WindowsDeleteString");
    if(!CreateStr || !DelStr) return E_FAIL;

    const wchar_t* cls = L"WebmMfVp8DecLib.MSMfVp9Dec";
    HSTRING hs=0; HRESULT hr = CreateStr(cls,(UINT32)wcslen(cls),&hs);
    if(FAILED(hr) || !hs) return hr;

    void* factory=NULL; hr = DGA(hs,&factory);
    DelStr(hs);
    if(FAILED(hr) || !factory) return hr;

    IAFVtbl* fv = *(IAFVtbl**)factory;
    void* inst=NULL; hr = fv->ActivateInstance(factory,&inst);
    fv->Release(factory);
    if(FAILED(hr) || !inst) return hr;

    IAFVtbl* iv = *(IAFVtbl**)inst;
    hr = iv->QI(inst, iid, ppv);     // caller gets the real decoder's interface
    iv->Release(inst);
    return hr;
}

struct IClassFactoryVtbl {
    HRESULT (__stdcall *QI)(void*, const IID*, void**);
    ULONG   (__stdcall *AddRef)(void*);
    ULONG   (__stdcall *Release)(void*);
    HRESULT (__stdcall *CreateInstance)(void*, void*, const IID*, void**);
    HRESULT (__stdcall *LockServer)(void*, BOOL);
};
static IClassFactoryVtbl g_cfVtbl = { CF_QI, CF_AddRef, CF_Release, CF_CreateInstance, CF_LockServer };
struct CFObject { IClassFactoryVtbl* vt; };
static CFObject g_cfObj = { &g_cfVtbl };
static void* g_cf = &g_cfObj;

// ---------- exports ----------
extern "C" __declspec(dllexport) HRESULT STDAPICALLTYPE DllGetClassObject(REFCLSID rclsid, REFIID riid, LPVOID* ppv){
    if(!ppv) return E_POINTER; *ppv=NULL;
    if(EqR(rclsid,CLSID_VP9SHIM)) return g_cfVtbl.QI(g_cf, &riid, (void**)ppv);
    return CLASS_E_CLASSNOTAVAILABLE;
}
extern "C" __declspec(dllexport) HRESULT STDAPICALLTYPE DllCanUnloadNow(){ return S_FALSE; }

static BOOL RegSetStr(HKEY parent, const wchar_t* sub, const wchar_t* val){
    HKEY k; if(RegCreateKeyExW(parent,sub,0,NULL,0,KEY_ALL_ACCESS,NULL,&k,NULL)!=ERROR_SUCCESS) return FALSE;
    if(val) RegSetValueExW(k,NULL,0,REG_SZ,(const BYTE*)val,(DWORD)((wcslen(val)+1)*sizeof(wchar_t)));
    RegCloseKey(k); return TRUE;
}

extern "C" __declspec(dllexport) HRESULT STDAPICALLTYPE DllRegisterServer(){
    wchar_t dllp[MAX_PATH]; if(!GetModuleFileNameW(g_hMod,dllp,MAX_PATH)) return E_FAIL;
    static const unsigned char inT[64] = {
      0x76,0x69,0x64,0x73,0x00,0x00,0x10,0x00,0x80,0x00,0x00,0xAA,0x00,0x38,0x9B,0x71,
      0x56,0x50,0x39,0x30,0x00,0x00,0x10,0x00,0x80,0x00,0x00,0xAA,0x00,0x38,0x9B,0x71,
      0x76,0x69,0x64,0x73,0x00,0x00,0x10,0x00,0x80,0x00,0x00,0xAA,0x00,0x38,0x9B,0x71,
      0x56,0x50,0x38,0x30,0x00,0x00,0x10,0x00,0x80,0x00,0x00,0xAA,0x00,0x38,0x9B,0x71 };
    static const unsigned char outT[64] = {
      0x76,0x69,0x64,0x73,0x00,0x00,0x10,0x00,0x80,0x00,0x00,0xAA,0x00,0x38,0x9B,0x71,
      0x4E,0x56,0x31,0x32,0x00,0x00,0x10,0x00,0x80,0x00,0x00,0xAA,0x00,0x38,0x9B,0x71,
      0x76,0x69,0x64,0x73,0x00,0x00,0x10,0x00,0x80,0x00,0x00,0xAA,0x00,0x38,0x9B,0x71,
      0x49,0x59,0x55,0x56,0x00,0x00,0x10,0x00,0x80,0x00,0x00,0xAA,0x00,0x38,0x9B,0x71 };

    wchar_t clsidStr[48]; StringFromGUID2(CLSID_VP9SHIM, clsidStr, 48);
    wchar_t catStr[48];   StringFromGUID2(CAT_VideoDecoder, catStr, 48);
    wchar_t key[256];

    wsprintfW(key, L"CLSID\\%s", clsidStr);
    if(!RegSetStr(HKEY_CLASSES_ROOT, key, L"VP9 Shim Decoder")) return E_FAIL;
    wsprintfW(key, L"CLSID\\%s\\InprocServer32", clsidStr);
    { HKEY k; if(RegCreateKeyExW(HKEY_CLASSES_ROOT,key,0,NULL,0,KEY_ALL_ACCESS,NULL,&k,NULL)!=ERROR_SUCCESS) return E_FAIL;
      RegSetValueExW(k,NULL,0,REG_SZ,(const BYTE*)dllp,(DWORD)((wcslen(dllp)+1)*2));
      const wchar_t* tm=L"Both"; RegSetValueExW(k,L"ThreadingModel",0,REG_SZ,(const BYTE*)tm,(DWORD)((wcslen(tm)+1)*2));
      RegCloseKey(k); }

    wsprintfW(key, L"MediaFoundation\\Transforms\\%s", clsidStr);
    { HKEY k; if(RegCreateKeyExW(HKEY_CLASSES_ROOT,key,0,NULL,0,KEY_ALL_ACCESS,NULL,&k,NULL)!=ERROR_SUCCESS) return E_FAIL;
      const wchar_t* nm=L"VP9 Shim Decoder"; RegSetValueExW(k,NULL,0,REG_SZ,(const BYTE*)nm,(DWORD)((wcslen(nm)+1)*2));
      RegSetValueExW(k,L"InputTypes",0,REG_BINARY,inT,sizeof(inT));
      RegSetValueExW(k,L"OutputTypes",0,REG_BINARY,outT,sizeof(outT));
      RegCloseKey(k); }

    wsprintfW(key, L"MediaFoundation\\Transforms\\Categories\\%s\\%s", catStr, clsidStr);
    if(!RegSetStr(HKEY_CLASSES_ROOT, key, NULL)) return E_FAIL;
    return S_OK;
}

extern "C" __declspec(dllexport) HRESULT STDAPICALLTYPE DllUnregisterServer(){
    wchar_t clsidStr[48]; StringFromGUID2(CLSID_VP9SHIM, clsidStr, 48);
    wchar_t catStr[48];   StringFromGUID2(CAT_VideoDecoder, catStr, 48);
    wchar_t key[256];
    wsprintfW(key, L"MediaFoundation\\Transforms\\Categories\\%s\\%s", catStr, clsidStr); RegDeleteKeyW(HKEY_CLASSES_ROOT,key);
    wsprintfW(key, L"MediaFoundation\\Transforms\\%s", clsidStr); RegDeleteKeyW(HKEY_CLASSES_ROOT,key);
    wsprintfW(key, L"CLSID\\%s\\InprocServer32", clsidStr); RegDeleteKeyW(HKEY_CLASSES_ROOT,key);
    wsprintfW(key, L"CLSID\\%s", clsidStr); RegDeleteKeyW(HKEY_CLASSES_ROOT,key);
    return S_OK;
}

BOOL APIENTRY DllMain(HMODULE hMod, DWORD reason, void* reserved){
    if(reason==DLL_PROCESS_ATTACH){ g_hMod=hMod; DisableThreadLibraryCalls(hMod); }
    return TRUE;
}
```

### 5c. `msvp9dec_store.dll` — the real decoder (not redistributable)

This is Microsoft's VP9 decoder binary, obtained from the *VP9 Video Extensions* Store
package (an AppX). It is **licensed Microsoft code** — do **not** redistribute it; each
user must source it themselves from their own Windows install / Store package. It exposes
the WinRT activatable class `WebmMfVp8DecLib.MSMfVp9Dec`.

> The shim activates it via `DllGetActivationFactory` + `ActivateInstance`. Notably this
> works **without package identity** — the Store decoder functions fine as a plain DLL on
> the host and inside the box.

### 5d. `mfwait.exe` — verification probe (optional but recommended)

A tiny console app that loads mfplat and prints how many VP9 (and H264) decoders
`MFTEnumEx` reports. Used to confirm the injected `vp9local.dll` registered successfully.

```cpp
// mfwait.cpp
// Build: g++ -O2 -m64 mfwait.cpp -o mfwait.exe -lkernel32 -lole32
#include <windows.h>
#include <objbase.h>
#include <stdio.h>

typedef struct { GUID guidMajorType; GUID guidSubtype; } MFT_REGISTER_TYPE_INFO;
typedef HRESULT (WINAPI *MFTEnumEx_t)(GUID, UINT32, const MFT_REGISTER_TYPE_INFO*, const MFT_REGISTER_TYPE_INFO*, void***, UINT32*);

static const GUID CAT_VDEC = {0xd6c02d4b,0x6833,0x45b4,{0x97,0x1a,0x05,0xa4,0xb0,0x4b,0xab,0x91}};
static const GUID MF_Video = {0x73646976,0x0000,0x0010,{0x80,0x00,0x00,0xAA,0x00,0x38,0x9B,0x71}};
static const GUID VP90     = {0x30395056,0x0000,0x0010,{0x80,0x00,0x00,0xAA,0x00,0x38,0x9B,0x71}};
static const GUID H264     = {0x34363248,0x0000,0x0010,{0x80,0x00,0x00,0xAA,0x00,0x38,0x9B,0x71}};

static UINT32 Count(MFTEnumEx_t Enum, const MFT_REGISTER_TYPE_INFO* in){
    void** a=NULL; UINT32 n=0;
    Enum(CAT_VDEC, 0x3F, in, NULL, &a, &n);
    if(a) CoTaskMemFree(a);
    return n;
}

int main(){
    setvbuf(stdout,NULL,_IONBF,0);
    CoInitializeEx(NULL, COINIT_MULTITHREADED);
    HMODULE m=LoadLibraryA("mfplat.dll");
    if(!m){ printf("FAIL no mfplat\n"); return 0; }
    typedef HRESULT(WINAPI*SU_t)(ULONG,DWORD); auto SU=(SU_t)GetProcAddress(m,"MFStartup"); if(SU)SU(0x10070,0);
    auto Enum=(MFTEnumEx_t)GetProcAddress(m,"MFTEnumEx");
    if(!Enum){ printf("FAIL no MFTEnumEx\n"); return 0; }
    MFT_REGISTER_TYPE_INFO vp9={MF_Video,VP90}, h264={MF_Video,H264};
    printf("mfplat loaded; sleeping 500ms for injected DLL to register local MFT...\n");
    Sleep(500);
    printf("ALL video decoders: %u\n", Count(Enum,NULL));
    printf("H264: %u\n", Count(Enum,&h264));
    printf("VP9 : %u\n", Count(Enum,&vp9));
    return 0;
}
```

---

## 6. GUID / CLSID Reference

| Symbol | Value | Meaning |
|---|---|---|
| `CLSID_VP9SHIM` | `{4E9F2A7B-8C3D-4B1E-9A6F-3D5C2E1F0A8B}` | The shim's COM identity (arbitrary, self-chosen). |
| `CAT_VideoDecoder` | `{D6C02D4B-6833-45B4-971A-05A4B04BAB91}` | `MFT_CATEGORY_VIDEO_DECODER`. |
| `MFMediaType_Video` | `{73646976-0000-0010-8000-00AA00389B71}` | Major type "video" (`vids`). |
| `VP90` (VP9) | `{30395056-0000-0010-8000-00AA00389B71}` | VP9 subtype. |
| `NV12` | `{3231564E-0000-0010-8000-00AA00389B71}` | Output subtype. |
| `IYUV` | `{56555949-0000-0010-8000-00AA00389B71}` | Output subtype. |
| `IID_IClassFactory` | `{00000001-0000-0000-C000-000000000046}` | Standard. |
| `IID_IMFTransform` | `{BF94C121-5B05-4E6F-8000-BA598961414D}` | Real decoder's main interface. |

`MFSTARTUP_VERSION` passed to `MFStartup` is `0x10070` (MF API version `MF_VERSION (2)`).

**Registry layout** (host HKLM / HKCR — written by `regsvr32 vp9shim.dll`):
```
HKCR\CLSID\{4E9F2A7B-...}            (Default) = "VP9 Shim Decoder"
HKCR\CLSID\{4E9F2A7B-...}\InprocServer32
        (Default) = C:\VP9Codecs\vp9shim.dll
        ThreadingModel = Both
```
(The `MediaFoundation\Transforms\...` entries are also written, but are **not** required
for the local-MFT approach — they only matter for global registration, which doesn't work
in-box. They are harmless to include.)

---

## 7. Step-by-Step Replication

### Prerequisites
- **MinGW-w64 g++** (e.g. `C:\mingw64\bin\g++.exe`) for building the two DLLs.
- **Sandboxie-Plus** installed and a working sandbox (here named `stellar_box`).
- `msvp9dec_store.dll` extracted from the Microsoft *VP9 Video Extensions* package.

### Step 1 — Build the DLLs
```bat
g++ -shared -O2 -m64 vp9local.cpp -o vp9local.dll -lkernel32 -lole32 -luser32
g++ -shared -O2 -m64 vp9shim.cpp  -o vp9shim.dll  -lkernel32 -lole32 -ladvapi32 -luser32
```

### Step 2 — Stage the files in a custom C:\ root folder
Create **`C:\VP9Codecs\`** and copy into it:
```
C:\VP9Codecs\vp9local.dll
C:\VP9Codecs\vp9shim.dll
C:\VP9Codecs\msvp9dec_store.dll
```
> **Why a custom `C:\` root and not `C:\Program Files\`?** See [Gotcha #2](#2-cvp9codecs-custom-root--not-cprogram-files).
> Short version: `CoCreateInstance` fails inside the box when `InprocServer32` lives under
> `C:\Program Files` (returns `0x8007007E` / `ERROR_MOD_NOT_FOUND`), but works fine from a
> plain `C:\` path.

### Step 3 — Register the shim in the host registry (admin)
Either self-register (registers CLSID + InprocServer32 + MF transforms):
```bat
regsvr32 /s C:\VP9Codecs\vp9shim.dll
```
…or, if you only want the minimum needed for the local-MFT approach, register just the
CoCreate entry manually:
```bat
reg add "HKLM\SOFTWARE\Classes\CLSID\{4E9F2A7B-8C3D-4B1E-9A6F-3D5C2E1F0A8B}" /ve /d "VP9 Shim Decoder" /f
reg add "HKLM\SOFTWARE\Classes\CLSID\{4E9F2A7B-8C3D-4B1E-9A6F-3D5C2E1F0A8B}\InprocServer32" /ve /d "C:\VP9Codecs\vp9shim.dll" /f
reg add "HKLM\SOFTWARE\Classes\CLSID\{4E9F2A7B-8C3D-4B1E-9A6F-3D5C2E1F0A8B}\InprocServer32" /v ThreadingModel /d "Both" /f
```
Verify:
```bat
reg query "HKLM\SOFTWARE\Classes\CLSID\{4E9F2A7B-8C3D-4B1E-9A6F-3D5C2E1F0A8B}\InprocServer32" /ve
```

### Step 4 — Add `InjectDll64` to the sandbox config
Edit `Sandboxie.ini` and, inside the `[YourBox]` section, add:
```ini
InjectDll64=C:\VP9Codecs\vp9local.dll
```

### Step 5 — Restart the Sandboxie service (admin)
**This step is mandatory** — see [Gotcha #1](#1-restart-sbiesvc-after-changing-injectdll64).
```bat
net stop SbieSvc
net start SbieSvc
```
(Equivalent: `Restart-Service SbieSvc` in an elevated PowerShell.)

### Step 6 — Launch the app and test
Start the game (or `mfwait.exe`) inside the box and confirm VP9 is now available.

---

## 8. Verification

### A. Confirm registration (`mfwait.exe` in-box)
```bat
Start.exe /box:YourBox /wait cmd /c "mfwait.exe > G:\out.txt 2>&1"
```
Expected output (`VP9 : 1`):
```
mfplat loaded; sleeping 500ms for injected DLL to register local MFT...
ALL video decoders: 11
H264: 1
VP9 : 1
```
On the host the count is one higher still (the Store decoder is globally visible there);
in-box the *only* VP9 entry is your local shim, so `1` is the success signal.

### B. Confirm the worker actually ran
`vp9local.dll` logs to `vp9local_log.txt` next to itself (i.e. in your codec
folder, e.g. `C:\VP9Codecs\vp9local_log.txt`). Inside the box this is virtualized to:
```
<box-root>\drive\C\VP9Codecs\vp9local_log.txt
```
Expect entries like:
```
DLL_PROCESS_ATTACH pid=12345
worker start
mfplat loaded
MFTRegisterLocalByCLSID hr=0x00000000
```

### C. Confirm instantiation (`CoCreateInstance` works from `C:\VP9Codecs`)
A probe that just does `CoCreateInstance(CLSID_VP9SHIM, IID_IUnknown)` in-box should return
`hr=0x00000000`. (If it returns `0x8007007E`, the shim is under `C:\Program Files` — move
it to `C:\VP9Codecs` and fix the registry.)

---

## 9. Critical Gotchas (hard-won)

### #1 — Restart SbieSvc after changing `InjectDll64`
Sandboxie's service (`SbieSvc`) **caches** `Sandboxie.ini` and does **not** reliably reload
it when you edit the file by hand or merely restart the SandMan GUI. The `InjectDll64`
change silently does not take effect — injected DLLs never load, and there is no error.
**Always** `net stop SbieSvc && net start SbieSvc` after touching `InjectDll64`. This is
the #1 reason a "correct" config appears to do nothing.

### #2 — `C:\VP9Codecs` (custom root) ≠ `C:\Program Files`
Inside the box, `CoCreateInstance` returns `ERROR_MOD_NOT_FOUND` (`0x8007007E`) when the
CLSID's `InprocServer32` points to a DLL under `C:\Program Files` — COM's loader can't
load it through Sandboxie's virtualization of that special folder. A plain `C:\` path
(e.g. `C:\VP9Codecs`) loads fine. So: **always stage the three DLLs in `C:\VP9Codecs` (or
another non-special `C:\` folder), never in `Program Files`.**

### #3 — Use `MFTRegisterLocalByCLSID`, *not* `MFTRegisterLocal`
These two mfplat exports have **different first-argument types**:
- `MFTRegisterLocal(IClassFactory* pFactory, …)` — takes a factory pointer.
- `MFTRegisterLocalByCLSID(REFCLSID rclsid, …)` — takes a CLSID; mfplat itself does the
  `CoCreateInstance` to materialize the object when needed.

Passing a `CLSID*` where an `IClassFactory*` is expected makes mfplat dereference it as a
COM vtable → instant access violation. **For this scheme you want
`MFTRegisterLocalByCLSID`** (you're handing mfplat the shim's CLSID and letting it CoCreate
from the registry entry). MinGW's `mfapi.h` documents both signatures — read it if unsure.

### #4 — Local MFTs survive `MFTEnumEx`; registry-only user MFTs do not (in-box)
This is the whole reason the scheme exists. A classically-registered MFT (via
`regsvr32`/`MFTRegister`) shows up in the registry *inside* the box, but `MFTEnumEx`
skips it under Sandboxie's registry virtualization. A **local** MFT (registered via
`MFTRegisterLocalByCLSID`) lives in mfplat's in-memory per-process list, which the box
cannot virtualize — so `MFTEnumEx` returns it. Verify with the 0→1 `mfwait` test.

### #5 — Store decoder activation needs no package identity
You do **not** need an AppX container or package identity to use
`msvp9dec_store.dll`. Loading it with `LoadLibraryExW(…, LOAD_WITH_ALTERED_SEARCH_PATH)`
and reaching `DllGetActivationFactory("WebmMfVp8DecLib.MSMfVp9Dec")` →
`ActivateInstance` works both on the host and inside the box. Just make sure
`msvp9dec_store.dll` sits **next to `vp9shim.dll`** (the shim loads it from its own
directory).

### #6 — Build notes (MinGW)
- Link `-lkernel32 -lole32 -luser32` (for `CoInitializeEx`, `wsprintfW`, `CreateFile`, etc.).
- Build 64-bit (`-m64`) — modern games and mfplat are 64-bit, so `InjectDll64` (not
  `InjectDll`) is the right directive.
- MinGW `wprintf(L"%s", wchar*)` prints only the first character; use `%ls` or `wsprintfW`.
- A `LoadLibraryEx` `err=127` (`ERROR_PROC_NOT_FOUND`) on the built DLL has been observed
  as benign noise — the DLL still loads and works.

### #7 — `InjectDll64` injects into *every* box process
The simple `vp9local.dll` activates in all of them. That is intentional and harmless: the
worker just waits for mfplat and registers once. There is **no** `targets.txt` / process
filtering in the proven build — keep it that way. (Earlier, more complex builds added
keyword filtering and introduced hard-to-debug regressions; the minimal version is the
reliable one.)

---

## 10. Troubleshooting

| Symptom | Likely cause / fix |
|---|---|
| `mfwait` shows `VP9 : 0`, and no `vp9local_log.txt` appears next to the DLL in-box | Injection isn't firing. You almost certainly didn't restart `SbieSvc` after editing `InjectDll64` (Gotcha #1). Run `net stop SbieSvc && net start SbieSvc`. |
| Log shows `MFTRegisterLocalByCLSID hr=0x...` but `mfwait` still `VP9 : 0` | The CLSID or type GUIDs in `vp9local.dll` don't match the shim. Re-check the GUIDs against §6. |
| Log shows `hr=0`, `mfwait` shows `VP9 : 1`, but the game still can't decode | CoCreate is failing at instantiation. Run the `CoCreateInstance` probe — if it returns `0x8007007E`, the shim is under `C:\Program Files` (Gotcha #2): move DLLs to `C:\VP9Codecs` and fix the registry. |
| `CoCreateInstance` returns `0x8007007E` even from `C:\VP9Codecs` | Registry `InprocServer32` doesn't point at the DLL, or `msvp9dec_store.dll` is missing next to `vp9shim.dll`. Re-register and verify the file layout. |
| `MFTRegisterLocalByCLSID` crashes the host process | You're calling `MFTRegisterLocal` by mistake, or passing a `CLSID*` where `IClassFactory*` is expected (Gotcha #3). Use `MFTRegisterLocalByCLSID`. |
| Decoders count doesn't change at all | mfplat never loaded — confirm the target process actually uses Media Foundation; otherwise `vp9local`'s force-load of mfplat should still register it. |

---

## 11. Adapting to Another Codec

The pattern is codec-agnostic. To bridge a different Store/AppX MF transform:

1. **Pick a new arbitrary CLSID** for your shim (any unique GUID).
2. **Identify the real decoder's WinRT activatable class name** (e.g. for HEVC it's a
   different `ActivatableClass`; inspect the AppX manifest or the decoder DLL's
   `DllGetActivationFactory` strings). Put that string into `vp9shim.cpp`'s
   `CF_CreateInstance` (the `cls` variable).
3. **Source the real decoder DLL** and place it next to `vp9shim.dll`.
4. **Change the subtype GUIDs** in *both* `vp9shim.cpp` (`DllRegisterServer`'s
   `inT`/`outT` byte arrays) and `vp9local.cpp` (`inT`/`outT`) to the new codec's input
   subtype and desired output subtypes (NV12/IYUV are safe defaults).
5. Rebuild, re-stage in `C:\VP9Codecs` (or a parallel folder), re-register, and reuse the
   same `InjectDll64` + SbieSvc-restart flow.

The `MFTRegisterLocalByCLSID` trick is the portable core; only the GUIDs and the
activatable class name change between codecs.

---

*Document basis: a confirmed-working VP9 fix for a very good game ;) running in a Sandboxie-Plus box. The technique was verified end-to-end: injection
firing, `MFTRegisterLocalByCLSID hr=0`, `mfwait` VP9 0→1, `CoCreateInstance hr=0`, and
in-game cutscene playback.*
