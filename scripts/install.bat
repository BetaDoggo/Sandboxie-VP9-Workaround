@echo off
setlocal enableextensions enabledelayedexpansion
:: Sandboxie-VP9-Fix :: installer
:: Stages the DLLs, registers the shim, and configures Sandboxie injection.
:: Usage:  install.bat [codec_folder] [sandboxie_folder] [box_name]
::   (any omitted argument is prompted for interactively)

:: --- require admin (regsvr32 + SbieSvc restart need elevation) ---
net session >nul 2>&1
if errorlevel 1 (
  echo This installer must be run as Administrator.
  echo Right-click install.bat ^> Run as administrator.
  pause
  exit /b 1
)

echo.
echo ============================================
echo   Sandboxie-VP9-Fix :: installer
echo ============================================

:: --- codec folder (MUST be a C:\ root, not Program Files -- gotcha #2) ---
set "TARGET="
if not "%~1"=="" set "TARGET=%~1"
:targetloop
if not defined TARGET set "TARGET=C:\VP9Codecs"
echo.
echo Codec folder ^(must be a C:\ root, not Program Files^):
echo   !TARGET!
set "_IN="
set /p "_IN= ENTER=accept, or type path (Q=quit): "
if /i "!_IN!"=="Q" exit /b 1
if not "!_IN!"=="" set "TARGET=!_IN!"
echo "!TARGET!" | findstr /i "Program Files" >nul
if not errorlevel 1 (
  echo   !! Folders under "Program Files" break in-box CoCreate ^(gotcha #2^).
  echo      Use a plain C:\ folder like C:\VP9Codecs.
  set "TARGET="
  goto :targetloop
)
if not exist "!TARGET!" mkdir "!TARGET!"

:: --- sandboxie folder ---
if not "%~2"=="" set "SBIE_DIR=%~2"
call :ask_sbie_dir || ( echo Aborted. & pause & exit /b 1 )

:: --- box name (selected from the ini) ---
set "BOX="
if not "%~3"=="" set "BOX=%~3"
if not defined BOX (
  call :selectbox
  if errorlevel 1 ( echo Aborted. & pause & exit /b 1 )
)
if not defined BOX ( echo No box selected. & pause & exit /b 1 )

echo.
echo Codec folder : !TARGET!
echo Sandboxie    : !INI!
echo Box          : !BOX!
echo.

:: --- stage DLLs ---
echo Staging DLLs...
copy /y "%~dp0..\bin\vp9shim.dll"  "!TARGET!\vp9shim.dll"  >nul || goto :err
copy /y "%~dp0..\bin\vp9local.dll" "!TARGET!\vp9local.dll" >nul || goto :err

:: --- obtain Microsoft VP9 store decoder (NOT redistributed; licensing) ---
if exist "!TARGET!\msvp9dec_store.dll" goto :havestoredll
echo Locating Microsoft VP9 store decoder...
set "FOUND="
set "SRCDLL="
:: WindowsApps is TrustedInstaller-protected, so `for /d` cannot enumerate it.
:: Use Get-AppxPackage (AppX API) to resolve the package path, then copy.
for /f "usebackq delims=" %%P in (`powershell -NoProfile -Command "$p=(Get-AppxPackage *VP9* | Select-Object -First 1).InstallLocation; if($p){ Join-Path $p 'x64\msvp9dec_store.dll' }"`) do set "SRCDLL=%%P"
if exist "!SRCDLL!" copy /y "!SRCDLL!" "!TARGET!\msvp9dec_store.dll" >nul 2>nul && set "FOUND=1"
if not defined FOUND (
  echo.
  echo *** Could not copy msvp9dec_store.dll automatically. ***
  echo Install the free "VP9 Video Extensions" from the Microsoft Store and re-run,
  echo or place msvp9dec_store.dll in !TARGET! yourself.
  pause & exit /b 1
)
:havestoredll
echo msvp9dec_store.dll OK

:: --- register the shim as a classic COM MFT ---
regsvr32 /s "!TARGET!\vp9shim.dll" || goto :err
echo Shim registered.

:: --- configure injection in Sandboxie.ini ---
echo Configuring InjectDll64 in [!BOX!]...
powershell -ExecutionPolicy Bypass -File "%~dp0Add-SandboxieInjection.ps1" -BoxName "!BOX!" -SbieDir "!SBIE_DIR!" -DllPath "!TARGET!\vp9local.dll" -Add || goto :err

:: --- restart SbieSvc so InjectDll64 is honored (gotcha #1) ---
echo Restarting SbieSvc so the change takes effect...
net stop SbieSvc >nul 2>&1
net start SbieSvc >nul 2>&1

echo.
echo ============================================================
echo  Install complete.
echo    Codec folder : !TARGET!
echo    Sandboxie    : !INI!
echo    Box          : !BOX!
echo  Run check.bat to verify everything is in place.
echo ============================================================
pause
exit /b 0

:err
echo.
echo *** Install failed. ***
pause
exit /b 1


:: ================= subroutine =================
:ask_sbie_dir
set "_DEF="
set "_RAW="
for /f "tokens=2,*" %%a in ('reg query "HKLM\SYSTEM\CurrentControlSet\Services\SbieSvc" /v ImagePath 2^>nul ^| findstr /i "ImagePath"') do set "_RAW=%%b"
if defined _RAW for %%F in (!_RAW!) do ( set "_DEF=%%~dpF" & goto :sbie_found )
:sbie_found
if defined _DEF if "!_DEF:~-1!"=="\" set "_DEF=!_DEF:~0,-1!"
if not defined _DEF if exist "%ProgramFiles%\Sandboxie-Plus\Sandboxie.ini" set "_DEF=%ProgramFiles%\Sandboxie-Plus"
if not defined _DEF if exist "%ProgramFiles%\Sandboxie\Sandboxie.ini" set "_DEF=%ProgramFiles%\Sandboxie"
if not defined _DEF set "_DEF=%ProgramFiles%\Sandboxie-Plus"
:_dirloop
if exist "!SBIE_DIR!\Sandboxie.ini" ( set "INI=!SBIE_DIR!\Sandboxie.ini" & exit /b 0 )
echo.
if defined SBIE_DIR echo  Sandboxie.ini not found in: "!SBIE_DIR!"
echo  Detected Sandboxie folder: !_DEF!
set "_IN="
set /p "_IN= Enter Sandboxie folder (ENTER=use detected, Q=quit): "
if /i "!_IN!"=="Q" exit /b 1
if "!_IN!"=="" (set "SBIE_DIR=!_DEF!") else (set "SBIE_DIR=!_IN!")
goto :_dirloop


:: ================= box-selection subroutine =================
:selectbox
:: Enumerate box sections from %INI%, mark those already injected, present a
:: numbered menu, set BOX on success. exit /b 1 on abort / no boxes.
set "BOXCOUNT=0"
set "CUR="
set "CURISBOX=0"
set "CURINJ=0"
for /f "usebackq delims=" %%L in (`type "%INI%" 2^>nul`) do (
  set "line=%%L"
  set "hd=!line:~0,1!!line:~-1!"
  if "!hd!"=="[]" (
    if "!CURISBOX!"=="1" call :addbox "!CUR!" "!CURINJ!"
    set "CUR=!line:~1,-1!"
    set "CURISBOX=0"
    set "CURINJ=0"
    call :isbox "!CUR!"
  ) else (
    if "!CURISBOX!"=="1" call :checkinj "!line!"
  )
)
if "!CURISBOX!"=="1" call :addbox "!CUR!" "!CURINJ!"
if "!BOXCOUNT!"=="0" (
  echo  No Sandboxie boxes found in %INI%.
  exit /b 1
)
:pickbox
echo.
echo  Available Sandboxie boxes ^(* = already injected^):
for /l %%i in (1,1,!BOXCOUNT!) do echo    %%i. !BOX[%%i]!!BOXMK[%%i]!
echo.
set "SEL="
set /p "SEL= Select a box (1-!BOXCOUNT!, Q=quit): "
if /i "!SEL!"=="Q" exit /b 1
set "BOX=!BOX[%SEL%]!"
if not defined BOX ( echo  Invalid selection. & goto :pickbox )
exit /b 0

:addbox
:: %1=name %2=injected(0/1) ; stores BOX[n] + BOXMK[n]
set /a BOXCOUNT+=1
set "BOX[%BOXCOUNT%]=%~1"
if "%~2"=="1" (set "BOXMK[%BOXCOUNT%]= *") else (set "BOXMK[%BOXCOUNT%]=")
exit /b 0

:isbox
:: %1=section name ; sets CURISBOX (1=box, 0=reserved)
set "n=%~1"
set "CURISBOX=1"
if /i "%n%"=="GlobalSettings" set "CURISBOX=0"
if /i "%n%"=="TemplateSettings" set "CURISBOX=0"
if /i "%n%"=="DefaultTemplates" set "CURISBOX=0"
if /i "%n:~0,12%"=="UserSettings" set "CURISBOX=0"
if /i "%n:~0,9%"=="Template_" set "CURISBOX=0"
exit /b 0

:checkinj
:: %1=line ; sets CURINJ=1 if it is an InjectDll64=...vp9local line
set "l=%~1"
set "a=%l:InjectDll64=%"
if "%a%"=="%l%" exit /b 0
set "b=%l:vp9local=%"
if not "%b%"=="%l%" set "CURINJ=1"
exit /b 0
