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
