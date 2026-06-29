# Add-SandboxieInjection.ps1
# Adds (or removes) the InjectDll64 line for a Sandboxie box, so vp9local.dll is
# injected into that box's processes. Handles Sandboxie.ini's UTF-16 encoding.
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File Add-SandboxieInjection.ps1 -BoxName stellar_box -Add
#   powershell -ExecutionPolicy Bypass -File Add-SandboxieInjection.ps1 -BoxName stellar_box -Remove
#
# -DllPath  defaults to  C:\VP9Codecs\vp9local.dll
# -SbieDir  overrides the auto-detected Sandboxie folder (e.g. G:\sb\Sandboxie-Plus);
#           if neither -SbieDir nor -IniPath is given, you are prompted interactively.

param(
  [Parameter(Mandatory=$true)][string]$BoxName,
  [switch]$Add,
  [switch]$Remove,
  [string]$DllPath = "C:\VP9Codecs\vp9local.dll",
  [string]$SbieDir,
  [string]$IniPath
)

$ErrorActionPreference = 'Stop'

if(-not $Add -and -not $Remove){ Write-Error "Specify -Add or -Remove"; exit 1 }

function Get-DefaultSbieDir {
  $def = $null
  try {
    $svc = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\SbieSvc' -Name ImagePath -ErrorAction Stop).ImagePath
    $exe = $svc.Trim('"').Split(' ')[0]   # drop any service args, strip quotes
    if(Test-Path $exe){ $def = Split-Path $exe -Parent }
  } catch {}
  if(-not $def -or -not (Test-Path "$def\Sandboxie.ini")){
    foreach($c in @("$env:ProgramFiles\Sandboxie-Plus","$env:ProgramFiles\Sandboxie")){
      if(Test-Path "$c\Sandboxie.ini"){ $def = $c; break }
    }
  }
  if(-not $def){ $def = "$env:ProgramFiles\Sandboxie-Plus" }
  return $def
}

# resolve the Sandboxie folder -> Sandboxie.ini (interactive if needed)
if(-not $IniPath){
  if(-not $SbieDir){
    $def = Get-DefaultSbieDir
    Write-Host ""
    Write-Host "Detected Sandboxie folder: $def"
    $ans = Read-Host "Enter Sandboxie folder (ENTER=use detected)"
    if($ans){ $SbieDir = $ans } else { $SbieDir = $def }
  }
  $IniPath = "$SbieDir\Sandboxie.ini"
}
if(-not (Test-Path $IniPath)){ Write-Error "Sandboxie.ini not found at: $IniPath"; exit 1 }

# read UTF-16
$lines = [System.IO.File]::ReadAllLines($IniPath, [System.Text.Encoding]::Unicode)

# find the box section
$start = -1
for($i=0;$i -lt $lines.Count;$i++){ if($lines[$i].Trim() -eq "[$BoxName]"){ $start=$i; break } }
if($start -lt 0){ Write-Error "Box [$BoxName] not found in $IniPath"; exit 1 }
$end = $lines.Count
for($i=$start+1;$i -lt $lines.Count;$i++){ if($lines[$i] -match '^\[.+\]\s*$'){ $end=$i; break } }

# remove existing vp9local InjectDll64 lines in this section
$new = New-Object System.Collections.ArrayList
for($i=0;$i -lt $start+1;$i++){ [void]$new.Add($lines[$i]) }   # up to & incl. [box]
for($i=$start+1;$i -lt $end;$i++){
  if($lines[$i] -match 'InjectDll64=.*vp9local'){ continue }   # drop old
  [void]$new.Add($lines[$i])
}
if($Add){
  [void]$new.Add("InjectDll64=$DllPath")
  Write-Host "Added: InjectDll64=$DllPath  (in [$BoxName])"
}
for($i=$end;$i -lt $lines.Count;$i++){ [void]$new.Add($lines[$i]) }

# write back UTF-16 LE w/ BOM
[System.IO.File]::WriteAllLines($IniPath, $new.ToArray(), [System.Text.Encoding]::Unicode)
Write-Host "Wrote $IniPath"
Write-Host "NOTE: restart Sandboxie (or the box) so it reloads the config."
