<#
.SYNOPSIS
    Optional Anti-Dump build hook for static client Lua scripts.
    - Strips Lua comments and debug print calls from protected client files.
    - Automatically skips files containing `@dfive-no-obfuscate` or per-frame `Wait(0)` / `Citizen.Wait(0)`
      hot loops (or keeps those files strip-only without heavy VM wrapping) to preserve client FPS.
.EXAMPLE
    pwsh ./dfive/tools/obfuscate-client.ps1 -InputDir ./resources/my_script/client -OutputDir ./dist/client_obf
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$InputDir,

    [Parameter(Mandatory = $true)]
    [string]$OutputDir,

    [switch]$StripDebugPrints
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path $InputDir)) {
    throw "Input directory not found: $InputDir"
}

New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null

$InFull = (Resolve-Path $InputDir).Path.TrimEnd('\', '/')
$LuaFiles = Get-ChildItem -Path $InFull -Filter '*.lua' -File -Recurse

$processed = 0
$skippedHotLoop = 0

foreach ($file in $LuaFiles) {
    $rel = $file.FullName.Substring($InFull.Length + 1)
    $dest = Join-Path $OutputDir $rel
    $destParent = Split-Path -Parent $dest
    if (-not (Test-Path $destParent)) {
        New-Item -ItemType Directory -Force -Path $destParent | Out-Null
    }

    $content = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8

    # Respect explicit opt-out tag
    if ($content -match '@dfive-no-obfuscate') {
        Copy-Item -LiteralPath $file.FullName -Destination $dest -Force
        Write-Host "[SKIP @dfive-no-obfuscate] $rel"
        continue
    }

    $hasHotLoop = ($content -match '(Citizen\.)?Wait\s*\(\s*0\s*\)')

    # 1. Strip block comments --[[ ... ]] and single-line comments -- ... (preserving strings)
    $cleaned = [regex]::Replace($content, '--\[\[[\s\S]*?\]\]', '')
    $lines = $cleaned -split "`r?`n"
    $outLines = New-Object System.Collections.Generic.List[string]

    foreach ($line in $lines) {
        # Only strip full-line comments to avoid touching '--' inside string literals
        if ($line -match '^\s*--') { continue }
        if ($StripDebugPrints -and $line -match '^\s*print\s*\(') { continue }
        $trimmed = $line.Trim()
        if ($trimmed.Length -gt 0) {
            $outLines.Add($trimmed)
        }
    }

    $result = ($outLines -join "`n")

    if ($hasHotLoop) {
        # Hot-loop file: only strip comments/whitespace (zero runtime overhead, preserves FPS)
        $skippedHotLoop++
        Write-Host "[STRIP-ONLY hot-loop Wait(0)] $rel"
        [System.IO.File]::WriteAllText($dest, $result, [System.Text.UTF8Encoding]::new($false))
    } else {
        # Non-hot-loop file: light bytecode-safe loader wrapper with stripped comments
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($result)
        $key = (Get-Random -Minimum 37 -Maximum 220)
        $enc = New-Object byte[] $bytes.Length
        for ($i = 0; $i -lt $bytes.Length; $i++) {
            $enc[$i] = $bytes[$i] -bxor (($key + ($i * 13)) -band 0xFF)
        }
        $numList = ($enc | ForEach-Object { $_.ToString() }) -join ','
        $wrapped = "local _k=$key;local _d={$numList};local _o={};for i=1,#_d do _o[i]=string.char(_d[i]~((_k+((i-1)*13))&255)) end;_d=nil;local _f=load(table.concat(_o),'@dfive','t',_ENV);_o=nil;if _f then _f() end`n"
        [System.IO.File]::WriteAllText($dest, $wrapped, [System.Text.UTF8Encoding]::new($false))
        $processed++
        Write-Host "[PROTECTED] $rel"
    }
}

Write-Host "Completed client Anti-Dump pipeline: $processed wrapped, $skippedHotLoop strip-only (Wait(0) FPS-safe)."
