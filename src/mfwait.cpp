// mfwait.cpp
// Build: g++ -O2 mfwait.cpp -o mfwait.exe -lkernel32 -lole32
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