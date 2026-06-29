# Sandboxie-VP9-Workaround

The primary goal of this project is to make apps dependent on the Media Foundation VP9 codec from the windows store work within sandboxie. This is a hyper specific usecase but I wasted several hours to make it work, so I think it's worth sharing. In theory this could be adapted to other store codecs like AV1 and h265 but for my use I only needed VP9. More info is included in the `Sandboxie-VP9-Workaround-SLOPUP.md` file. Also, if any microsoft lawyers are reading, **this project does not redistribute the codec files**, it simply pulls them from the user's existing VP9 installation.

## CAUTION
This project was created with heavy llm assistance. The concept is my own, and I've done lots of manual testing and cleanup, but I cannot 100% guarantee the safety or reliability of this method (this goes for all bat and powershell scripts I write tbf). If you have doubts I highly recommend that you get your own ~~slave~~ model to look through this project.

## Install

1. Install "VP9 Video Extensions" from the Microsoft Store.
2. Start Sandboxie (This ensures the sandboxie service is registered and running which is how the autodetect finds the install location)
3. Run `scripts\install.bat` as Administrator. (needs admin because we make registry tweaks)
4. Choose which box to apply the workaround to (assuming autodetection worked)
5. Run `scripts\check.bat` to verify the installation
6. (optional) run the included `bin/mfwait.exe` in the sandbox to verify that the VP9 codec is visible

If the install script can't find the installed vp9 dll it will instruct you to place it in the correct folder manually. Where you get this dll from is not my legal responsibility.


## Build From Source

pre-built `vp9shim.dll`, `vp9local.dll`, and `mfwait.exe`
are included in `bin\`. To rebuild you need a MinGW-w64 g++ for x64
([MSYS2](https://www.msys2.org/) is the easiest way to get one):

```bat
g++ -shared -O2 -m64 src\vp9local.cpp -o bin\vp9local.dll -lkernel32 -lole32 -luser32
g++ -shared -O2 -m64 src\vp9shim.cpp  -o bin\vp9shim.dll  -lkernel32 -lole32 -ladvapi32 -luser32
g++ -O2 -m64 src\mfwait.cpp -o bin\mfwait.exe -lkernel32 -lole32
```

These commands already place the files in the correct folder, so you can simply run the install command and it should work as normal.

---

## How it works (allegedly)

There are 2 problems that had to be solved:

**Problem 1: the codec is AppX-only.** The real VP9 decoder
(`msvp9dec_store.dll`, class `WebmMfVp8DecLib.MSMfVp9Dec`) is a WinRT
`uap4:MediaCodec` extension with no classic COM CLSID, and AppX components
normally need package identity to activate.

**`vp9shim.dll`** is a small classic-COM MFT with its own CLSID. When
instantiated it loads the store decoder via `DllGetActivationFactory` +
`ActivateInstance` which works *without* package identity and returns the
real decoder's `IMFTransform`. VP9 is now reachable through the classic COM
registry.

**Problem 2: Sandboxie hides registry-registered MFTs.** Even with the shim
registered, `MFTEnumEx` **inside a Sandboxie box will not return it**. Sandboxie
virtualises `HKLM\SOFTWARE\Classes`, and mfplat's enumeration ignores
user-registered custom MFTs in the sandbox (the data is present and readable,
but mfplat skips it). This is a Sandboxie to Media Foundation interaction, not a
configuration problem, and it affects every sandboxed process.

The workaround is `MFTRegisterLocalByCLSID`, which records the MFT in the
**process's own in-memory list** that `MFTEnumEx` checks. That list is pure
process state, so Sandboxie cannot virtualise it.

**`vp9local.dll`** is injected into the sandboxed process (via Sandboxie's
`InjectDll64`) and calls `MFTRegisterLocalByCLSID` once mfplat is loaded, making
the shim appear in `MFTEnumEx` results, entirely in-process.

```
 program (sandboxed)
   │  MFTEnumEx(VP9) ──► finds the shim   (from the in-process LOCAL list)
   │  CoCreateInstance(shim CLSID)
   ▼
 vp9shim.dll  ──DllGetActivationFactory/ActivateInstance──►  msvp9dec_store.dll  (real VP9 decode)
```

The slopup `Sandboxie-VP9-Workaround-SLOPUP.md` goes much deeper into all of the BS that was attempted to get this working.

## Troubleshooting

`vp9local.dll` writes a diagnostic log next to itself usually at: `C:\VP9Codecs\vp9local_log.txt` Inside a box that path is
virtualized to `<box-root>\drive\C\VP9Codecs\vp9local_log.txt`.
A healthy run contains:

```
DLL_PROCESS_ATTACH pid=12345
worker start
mfplat loaded
MFTRegisterLocalByCLSID hr=0x00000000
```
## Potential issues:

**No log line for your program, or `mfwait` shows `VP9 : 0`.** The DLL isn't being
injected. Almost always this means `SbieSvc` wasn't restarted after the
`InjectDll64` line was added — it caches `Sandboxie.ini` and won't pick up the
change on its own. Run `net stop SbieSvc` then `net start SbieSvc`, and confirm
the line is in the right `[Box]` section with `scripts\check.bat`.

**Installer couldn't get `msvp9dec_store.dll`.** Ensure "VP9 Video Extensions"
is installed from the Store, then re-run `install.bat`. Or extract the file
yourself with 7-Zip from the VP9VideoExtensions `.appx`.

**Wrong output format.** The shim exposes `NV12`/`IYUV`. If your app needs
another subtype, add it in `vp9local.cpp` (`outT`) and `vp9shim.cpp`
(`DllRegisterServer`).

---

## Limitations & caveats

- Only affects **Media Foundation** playback. Apps using DirectShow, internal
  FFmpeg/VLC decoders, or bundled codecs are unaffected (and don't need this).
- `vp9shim.dll` is registered system-wide (HKLM) because the sandboxed process
  resolves the CLSID through the host registry (read-through). It is inert when
  nothing loads it.
- The three DLLs **must** live in a plain `C:\` folder like `C:\VP9Codecs`.
  `C:\Program Files` breaks in-box `CoCreateInstance`.
- `vp9local.dll` injects into *every* process in the box. That's intentional and
  harmless — the worker just waits for mfplat and registers once; processes that
  never touch Media Foundation are unaffected.

---

## Uninstall

Run `scripts\uninstall.bat` as Administrator. It removes the `InjectDll64` line
from the box, unregisters the shim (`regsvr32 /u`), deletes the staged DLLs, and
restarts `SbieSvc`.

## License

MIT
