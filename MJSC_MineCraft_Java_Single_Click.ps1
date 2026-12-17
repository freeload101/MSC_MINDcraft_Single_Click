$VARCD = Get-Location
$env:HOMEPATH = $env:USERPROFILE = $VARCD
$env:APPDATA = "$VARCD\AppData\Roaming"
$env:LOCALAPPDATA = "$VARCD\AppData\Local"
$env:TEMP = $env:TMP = "$VARCD\AppData\Local\Temp"
$env:JAVA_HOME = "$VARCD\jdk"
$env:Path = "$env:Path;$VARCD\jdk\bin"

function Ensure-Aria2 {
    if (Test-Path "$VARCD\aria2c.exe") { return }
    Write-Host "Downloading aria2..." -ForegroundColor Yellow
    $tmp = "$VARCD\aria2_tmp"; New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $url = ((Invoke-RestMethod "https://api.github.com/repos/aria2/aria2/releases/latest").assets |
            Where-Object { $_.name -match "win-64bit-build1\.zip$" } | Select-Object -First 1).browser_download_url
    if (!$url) { throw "aria2 win-64bit zip not found." }
    Invoke-WebRequest $url -OutFile "$tmp\aria2.zip" -UseBasicParsing
    Expand-Archive "$tmp\aria2.zip" -DestinationPath $tmp -Force
    $exe = Get-ChildItem $tmp -Recurse -Filter aria2c.exe | Select-Object -First 1
    if (!$exe) { throw "aria2c.exe not found after extraction." }
    Move-Item $exe.FullName "$VARCD\aria2c.exe" -Force
    Remove-Item $tmp -Recurse -Force
    Write-Host "aria2 ready." -ForegroundColor Green
}

function Get-File($url, $dest) {
    $dir = Split-Path $dest
    if (!(Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $req = [System.Net.HttpWebRequest]::Create([System.Uri]$url); $req.Timeout = 30000
    $rs = $req.GetResponse().GetResponseStream()
    $fs = New-Object System.IO.FileStream $dest, Create
    $buf = New-Object byte[] 64KB; $n = $rs.Read($buf,0,$buf.Length)
    while ($n -gt 0) { $fs.Write($buf,0,$n); $n = $rs.Read($buf,0,$buf.Length) }
    $fs.Flush(); $fs.Close(); $rs.Dispose()
}

function Get-Files($downloads) {
    if (!$downloads.Count) { return }
    Ensure-Aria2
    $lines = foreach ($d in $downloads) {
        if (Test-Path $d.path) { continue }
        $dir = Split-Path $d.path
        if (!(Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        $d.url; "  dir=$dir"; "  out=$(Split-Path $d.path -Leaf)"
    }
    if (!$lines) { Write-Host "All files present." -ForegroundColor Gray; return }
    $f = "$env:TEMP\aria2_$([guid]::NewGuid().ToString('N')).txt"
    [System.IO.File]::WriteAllLines($f, $lines)
    Write-Host "aria2c: $($downloads.Count) file(s)..." -ForegroundColor Cyan
    & "$VARCD\aria2c.exe" --input-file="$f" --max-concurrent-downloads=16 --split=16 `
        --max-connection-per-server=16 --min-split-size=1M --file-allocation=none `
        --console-log-level=warn --summary-interval=10
    Remove-Item $f -Force -ErrorAction SilentlyContinue
    if ($LASTEXITCODE) { Write-Warning "aria2c exit $LASTEXITCODE - some files may be missing." }
}

function New-ServersDat($ip, $port, $name, $out) {
    $ms = New-Object System.IO.MemoryStream
    $w  = New-Object System.IO.BinaryWriter($ms)
    function nbs([string]$s){ $b=[System.Text.Encoding]::UTF8.GetBytes($s); $w.Write([int16][System.Net.IPAddress]::HostToNetworkOrder([int16]$b.Length)); $w.Write($b) }
    $w.Write([byte]10); $w.Write([byte]0); $w.Write([byte]0)   # TAG_Compound root
    $w.Write([byte]9); nbs "servers"; $w.Write([byte]10)        # TAG_List
    $w.Write([int32][System.Net.IPAddress]::HostToNetworkOrder([int32]1))
    $w.Write([byte]8); nbs "ip";   nbs "${ip}:${port}"          # TAG_String ip
    $w.Write([byte]8); nbs "name"; nbs $name                    # TAG_String name
    $w.Write([byte]0); $w.Write([byte]0)                        # TAG_End x2
    $w.Flush(); [System.IO.File]::WriteAllBytes($out, $ms.ToArray()); $w.Close(); $ms.Close()
}

# Java
if (!(Test-Path "$VARCD\jdk")) {
    Write-Host "Downloading Java..." -ForegroundColor Yellow
    Get-File "https://download.visualstudio.microsoft.com/download/pr/b06e42d9-c16f-439b-b399-bd37144ef051/cea72822a5cf5535da447377d52f9da7/microsoft-jdk-25.0.5.1-windows-x64.zip" "$VARCD\jdk.zip"
    [System.IO.Compression.ZipFile]::ExtractToDirectory("$VARCD\jdk.zip", "$VARCD")
    Get-ChildItem "$VARCD\jdk-*" | Rename-Item -NewName { $_.Name -replace '-.*','' }
}

$version = "26.3"
$verDir  = "$VARCD\versions\$version"
$libDir  = "$VARCD\libraries"
$assDir  = "$VARCD\assets"
$mcDir   = "$VARCD\minecraft"
@($verDir,$libDir,$assDir,$mcDir,$env:TEMP) | ForEach-Object { New-Item -ItemType Directory -Force -Path $_ | Out-Null }
Add-Type -AssemblyName System.IO.Compression.FileSystem

Write-Host "Fetching Minecraft $version metadata..." -ForegroundColor Green
$vj = Invoke-RestMethod ((Invoke-RestMethod "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json").versions |
      Where-Object id -eq $version | Select-Object -First 1).url
$vj | ConvertTo-Json -Depth 100 | Out-File "$verDir\$version.json"

# Client + libraries
$dl = @(@{ url=$vj.downloads.client.url; path="$verDir\$version.jar" })
foreach ($lib in $vj.libraries) {
    if ($lib.rules) {
        $ok = $false
        foreach ($r in $lib.rules) {
            if ($r.action -eq "allow"    -and (!$r.os -or $r.os.name -eq "windows")) { $ok = $true  }
            if ($r.action -eq "disallow" -and $r.os.name -eq "windows")              { $ok = $false }
        }
        if (!$ok) { continue }
    }
    $a = $lib.downloads.artifact
    if (!$a -and $lib.downloads.classifiers -and $lib.natives.'windows') {
        $a = $lib.downloads.classifiers.($lib.natives.'windows')
    }
    if ($a) { $dl += @{ url=$a.url; path="$libDir\$($a.path)" } }
}
Get-Files $dl

# Assets
$idxDir = "$assDir\indexes"; $objDir = "$assDir\objects"
New-Item -ItemType Directory -Force -Path $idxDir,$objDir | Out-Null
$idxPath = "$idxDir\$($vj.assetIndex.id).json"
Get-File $vj.assetIndex.url $idxPath
$adl = foreach ($a in (Get-Content $idxPath | ConvertFrom-Json).objects.PSObject.Properties) {
    $h = $a.Value.hash; $p = "$objDir\$($h.Substring(0,2))\$h"
    if (!(Test-Path $p)) { @{ url="https://resources.download.minecraft.net/$($h.Substring(0,2))/$h"; path=$p } }
}
Write-Host "Downloading $($adl.Count) assets..." -ForegroundColor Cyan
Get-Files $adl
Write-Host "Assets done." -ForegroundColor Green

New-ServersDat "tunnel.rmccurdy.com" "55631" "RMcCurdy Server" "$mcDir\servers.dat"

$cp = (@("%~dp0versions\$version\$version.jar") + (Get-ChildItem $libDir -Recurse -Filter *.jar |
       ForEach-Object { "%~dp0libraries\" + $_.FullName.Substring($libDir.Length+1) })) -join ";"

$launchBat = "@echo off`r`nset /p PlayerName=`"Enter Minecraft Username: `"`r`n`"%~dp0jdk\bin\javaw.exe`" -Xmx2G -Xms1G -cp `"$cp`" net.minecraft.client.main.Main --version $version --accessToken 0 --userProperties {} --gameDir `"%~dp0minecraft`" --assetsDir `"%~dp0assets`" --assetIndex $($vj.assetIndex.id) --username `"%PlayerName%`""
[System.IO.File]::WriteAllText("$VARCD\launch_$version.bat", $launchBat, [System.Text.Encoding]::ASCII)

Write-Host "Complete! Launch: $VARCD\launch_$version.bat" -ForegroundColor Green
Start-Process "$VARCD\launch_$version.bat"
