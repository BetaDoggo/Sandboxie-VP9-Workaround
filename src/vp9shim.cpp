// VP9 Shim MFT — classic COM Media Foundation Transform (VP9 input) that bridges
// the packaged AppX VP9 decoder (msvp9dec_store.dll / WebmMfVp8DecLib.MSMfVp9Dec)
// into the classic COM registry so it is visible to sandboxed Win32 processes.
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

// local GUIDs (avoid colliding with MinGW's extern declarations)
static const GUID L_IID_IUnknown      = {0x00000000,0x0000,0x0000,{0xC0,0x00,0x00,0x00,0x00,0x00,0x00,0x46}};
static const GUID L_IID_IClassFactory = {0x00000001,0x0000,0x0000,{0xC0,0x00,0x00,0x00,0x00,0x00,0x00,0x46}};
// {4e9f2a7b-8c3d-4b1e-9a6f-3d5c2e1f0a8b}
static const GUID CLSID_VP9SHIM       = {0x4e9f2a7b,0x8c3d,0x4b1e,{0x9a,0x6f,0x3d,0x5c,0x2e,0x1f,0x0a,0x8b}};
// MFT_CATEGORY_VIDEO_DECODER {d6c02d4b-6833-45b4-971a-05a4b04bab91}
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
