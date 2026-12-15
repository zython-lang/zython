# Build Zython from source on Windows (PowerShell 5.1 or later). Nothing
# needs to be installed first: the Zig toolchain Zython is written in (and
# compiles through) is downloaded the first time, checked against its
# SHA-256, into %USERPROFILE%\.zython\zig — the same copy zy uses.
#
#     .\build.ps1            build zy into zig-out\bin\zy.exe
#     .\build.ps1 install    build and install into %USERPROFILE%\.zython and
#                            put its bin folder on your user PATH
#     .\build.ps1 test       run the compiler's unit tests
#     .\build.ps1 <step>     any other step of build.zig
#
# Variables: ZYTHON_HOME (instead of %USERPROFILE%\.zython), ZY_ZIG (use this
# Zig binary).

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$ZigVersion = '0.16.0'
$Root = $PSScriptRoot
$Prefix = if ($env:ZYTHON_HOME) { $env:ZYTHON_HOME } else { Join-Path $env:USERPROFILE '.zython' }

function Fail($msg) { Write-Host "build.ps1: $msg" -ForegroundColor Red; exit 1 }

function Find-Zig {
    if ($env:ZY_ZIG) { return $env:ZY_ZIG }
    $local = Join-Path $Prefix 'zig\zig.exe'
    if (Test-Path $local) { return $local }
    $onPath = Get-Command zig -ErrorAction SilentlyContinue
    if ($onPath -and ((& $onPath.Source version) -eq $ZigVersion)) { return $onPath.Source }
    return $null
}

function Install-Zig {
    $arch = switch ($env:PROCESSOR_ARCHITECTURE) {
        'AMD64' { 'x86_64' }
        'ARM64' { 'aarch64' }
        default { Fail "unsupported architecture: $env:PROCESSOR_ARCHITECTURE" }
    }
    $key = "$arch-windows"
    Write-Host "Setting up Zig $ZigVersion ($key) in $Prefix\zig (one time)..."
    $index = Invoke-RestMethod -UseBasicParsing 'https://ziglang.org/download/index.json'
    $entry = $index.$ZigVersion.$key
    if (-not $entry) { Fail "Zig $ZigVersion has no download for $key" }
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("zython-zig-" + [Guid]::NewGuid())
    New-Item -ItemType Directory -Path $tmp | Out-Null
    try {
        $zip = Join-Path $tmp 'zig.zip'
        Invoke-WebRequest -UseBasicParsing $entry.tarball -OutFile $zip
        $got = (Get-FileHash -Algorithm SHA256 $zip).Hash.ToLower()
        if ($got -ne $entry.shasum.ToLower()) { Fail "SHA-256 mismatch for $($entry.tarball)" }
        Expand-Archive -Path $zip -DestinationPath (Join-Path $tmp 'x') -Force
        $inner = Get-ChildItem (Join-Path $tmp 'x') | Select-Object -First 1
        New-Item -ItemType Directory -Force -Path $Prefix | Out-Null
        $dest = Join-Path $Prefix 'zig'
        if (Test-Path $dest) { Remove-Item -Recurse -Force $dest }
        Move-Item $inner.FullName $dest
    } finally {
        Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    }
}

$zig = Find-Zig
if (-not $zig) {
    Install-Zig
    $zig = Join-Path $Prefix 'zig\zig.exe'
}

# The test suites call zig and zy by name: both go first on the PATH.
$env:Path = (Split-Path -Parent $zig) + ';' + (Join-Path $Root 'zig-out\bin') + ';' + $env:Path

Push-Location $Root
try {
    $step = if ($args.Count -gt 0) { $args[0] } else { '' }
    switch ($step) {
        '' {
            & $zig build -Doptimize=ReleaseFast
            if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
            Write-Host 'built: zig-out\bin\zy.exe'
        }
        'install' {
            & $zig build -Doptimize=ReleaseFast --prefix $Prefix
            if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
            $std = Join-Path $Prefix 'stdlib'
            if (Test-Path $std) { Remove-Item -Recurse -Force $std }
            Copy-Item -Recurse (Join-Path $Root 'stdlib') $std
            Get-ChildItem $std -Recurse -Directory | Where-Object { $_.Name -in 'tests', 'zy-out', '.zig-cache' } |
                Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
            $bin = Join-Path $Prefix 'bin'
            $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
            if (-not $userPath) { $userPath = '' }
            if (($userPath -split ';') -notcontains $bin) {
                [Environment]::SetEnvironmentVariable('Path', ($bin + ';' + $userPath).TrimEnd(';'), 'User')
                Write-Host "Added $bin to your user PATH (open a new terminal)."
            }
            Write-Host "installed: $bin\zy.exe"
        }
        default {
            $rest = @($args | Select-Object -Skip 1)
            & $zig build $step -Doptimize=ReleaseFast @rest
            exit $LASTEXITCODE
        }
    }
} finally {
    Pop-Location
}
