param([string]$Version)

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
    & "$VARCD\aria2c.exe" --input-file="$f" --max-concurrent-downloads=16 `\
        --min-split-size=1M --file-allocation=none `\
        --console-log-level=warn --summary-interval=10 `\
        --retry-wait=2 --max-file-not-found=3 --max-tries=9
    Remove-Item $f -Force -ErrorAction SilentlyContinue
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
Add-Type -AssemblyName System.IO.Compression.FileSystem
if (!(Test-Path "$VARCD\jdk")) {
    Write-Host "Downloading Java..." -ForegroundColor Yellow
    Get-File "https://download.visualstudio.microsoft.com/download/pr/b06e42d9-c16f-439b-b399-bd37144ef051/cea72822a5cf5535da447377d52f9da7/microsoft-jdk-25.0.5.1-windows-x64.zip" "$VARCD\jdk.zip"
    [System.IO.Compression.ZipFile]::ExtractToDirectory("$VARCD\jdk.zip", "$VARCD")
    Get-ChildItem "$VARCD\jdk-*" | Rename-Item -NewName { $_.Name -replace '-.*','' }
}


function Show-VersionPicker {
    $manifest = Invoke-RestMethod "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"
    Add-Type -AssemblyName System.Windows.Forms
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "Select Minecraft Version"
    $form.Size = New-Object System.Drawing.Size(400,500)
    $form.StartPosition = "CenterScreen"
    $lb = New-Object System.Windows.Forms.ListBox
    $lb.Location = New-Object System.Drawing.Point(10,10)
    $lb.Size = New-Object System.Drawing.Size(360,380)
    foreach ($v in $manifest.versions) { [void]$lb.Items.Add($v.id) }
    $btn = New-Object System.Windows.Forms.Button
    $btn.Location = New-Object System.Drawing.Point(10,400)
    $btn.Size = New-Object System.Drawing.Size(360,40)
    $btn.Text = "Download Selected Version"
    $btn.Add_Click({
        if (-not $lb.SelectedItem) { [System.Windows.Forms.MessageBox]::Show("Please select a version","Error"); return }
        Set-Variable -Scope 1 -Name "Version" -Value $lb.SelectedItem
        Set-Variable -Scope 1 -Name "Meta" -Value (Invoke-RestMethod ((Invoke-RestMethod "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json").versions | Where-Object id -eq $lb.SelectedItem | Select-Object -First 1).url)
        $form.Close()
    })
    $form.Controls.AddRange(@($lb,$btn))
    [void]$form.ShowDialog()
}


function Get-Metadata($version) {
    $manifest = Invoke-RestMethod "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"
    $entry = $manifest.versions | Where-Object id -eq $version | Select-Object -First 1
    if (!$entry) { throw "Version '$version' not found in Mojang manifest." }
    Invoke-RestMethod $entry.url
}


# Resolve chosen version: CLI arg -> picker -> fallback
if (-not $Version) {
    try { Show-VersionPicker } catch {
        Write-Warning "Could not load Minecraft version list (network/Mojang down?). Falling back to 1.21.5."
    }
}
if (-not $Version) { $Version = "1.21.5" }

Write-Host "Minecraft $Version selected." -ForegroundColor Green
$varDir = "$VARCD\versions\$Version"
$libDir = "$varDir\libraries"
$assIdx = "$varDir\assets\indexes"
$assObj = "$varDir\assets\objects"
$mcDir  = "$varDir\minecraft"
@($varDir,$libDir,$assIdx,$assObj,$mcDir,$env:TEMP) | ForEach-Object { New-Item -ItemType Directory -Force -Path $_ | Out-Null }

Write-Host "Fetching Minecraft $Version metadata..." -ForegroundColor Green
$vi = Get-Metadata $Version
$vi | ConvertTo-Json -Depth 100 | Out-File "$varDir\$Version.json"

# Client + libraries (all contained under versions\$Version\)
$dl = @(@{ url=$vi.downloads.client.url; path="$varDir\$Version.jar" })
foreach ($lib in $vi.libraries) {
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

# Assets (content objects shared by hash; indexes keyed per version)
New-Item -ItemType Directory -Force -Path $assIdx,$assObj | Out-Null
$idxPath = "$assIdx\$($vi.assetIndex.id).json"
Get-File $vi.assetIndex.url $idxPath
$adl = foreach ($a in (Get-Content $idxPath | ConvertFrom-Json).objects.PSObject.Properties) {
    $h = $a.Value.hash; $p = "$assObj\$($h.Substring(0,2))\$h"
    if (!(Test-Path $p)) { @{ url="https://resources.download.minecraft.net/$($h.Substring(0,2))/$h"; path=$p } }
}
Write-Host "Downloading $($adl.Count) assets..." -ForegroundColor Cyan
Get-Files $adl
Write-Host "Assets done." -ForegroundColor Green

New-ServersDat "tunnel.rmccurdy.com" "55631" "RMcCurdy Server" "$mcDir\servers.dat"

# Build a PowerShell launcher script (avoids CMD arg-length / for-loop quirks)
$launchPs1 = @'
# Minecraft {VER} launcher
$scriptDir = $PSScriptRoot
Push-Location $scriptDir
$verDir = Join-Path $scriptDir 'versions\{VER}'
$cp = @(Join-Path $verDir '{VER}.jar') + (Get-ChildItem (Join-Path $verDir 'libraries') -Recurse -Filter *.jar | ForEach-Object { $_.FullName })
$username = Read-Host "Enter Minecraft Username"
if (-not $username) { $username = "Player" }
& '{JDKBIN}' "-Djava.awt.headless=false" "-Dnet.java.dev.jna.no_mman=true" -Xmx2G -Xms1G -cp ($cp -join ';') net.minecraft.client.main.Main --version {VER} --accessToken 0 --userProperties '{}' --gameDir (Join-Path $scriptDir 'versions\{VER}\minecraft') --assetsDir (Join-Path $verDir 'assets') --assetIndex {ASSETID} --username $username
Write-Host "Game exited. Press any key to close..." -ForegroundColor Yellow
$Host.UI.ReadLine()
'@ -replace '{VER}', $Version `
   -replace '{JDKBIN}', (Join-Path $VARCD 'jdk\bin\javaw.exe') `
   -replace '{ASSETID}', $vi.assetIndex.id
[System.IO.File]::WriteAllText("$VARCD\launch_$Version.ps1", $launchPs1, [System.Text.Encoding]::ASCII)

Write-Host "Complete! Launch: $VARCD\launch_$Version.ps1" -ForegroundColor Green
Start-Process pwsh -ArgumentList '-NoProfile','-File',"`"$VARCD\launch_$Version.ps1`""
