<# :
@echo off
set "SCRIPT=%~f0"
set "ROOT=%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "iex ([IO.File]::ReadAllText($env:SCRIPT))"
pause
exit /b
#>

$ErrorActionPreference = 'Stop'
$root = $env:ROOT
$problems = @()

Write-Host "Working in: $root`n"

# 1. Move (cut) everything in the DLL folder to the root folder
try {
    $src = Join-Path $root 'Mods\SUPERPOWERS-ASSETS (v 1)\DLL'
    if (-not (Test-Path -LiteralPath $src)) { throw "Source folder not found: $src" }
    $src = (Get-Item -LiteralPath $src).FullName
    $files = @(Get-ChildItem -LiteralPath $src -Recurse -File -Force)

    $moved = 0
    foreach ($file in $files) {
        try {
            $dest = Join-Path $root $file.FullName.Substring($src.Length + 1)
            [IO.Directory]::CreateDirectory((Split-Path $dest)) | Out-Null
            Move-Item -LiteralPath $file.FullName -Destination $dest -Force
            $moved++
        } catch {
            $problems += "Step 1: could not move $($file.Name): $($_.Exception.Message)"
        }
    }

    # Remove subfolders that are now empty (the DLL folder itself stays)
    Get-ChildItem -LiteralPath $src -Recurse -Directory -Force |
        Sort-Object { $_.FullName.Length } -Descending |
        Where-Object { -not (Get-ChildItem -LiteralPath $_.FullName -Force) } |
        ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force }

    if ($files.Count -gt 0) {
        Write-Host "[OK]   Step 1: Moved $moved of $($files.Count) file(s) to the root folder." -ForegroundColor Green
    } elseif (Test-Path -LiteralPath (Join-Path $root 'CvGameCore_Expansion2.dll')) {
        Write-Host "[OK]   Step 1: Nothing left to move; the root folder already has the DLL." -ForegroundColor Yellow
    } else {
        throw "The DLL folder is empty: $src"
    }
} catch {
    $problems += "Step 1: $($_.Exception.Message)"
}

# 2. Delete the override InGame.lua
try {
    $old = Join-Path $root 'Mods\SUPERPOWERS (v 1)\UI\Override\InGame.lua'
    if (Test-Path -LiteralPath $old) {
        Remove-Item -LiteralPath $old -Force
        Write-Host "[OK]   Step 2: Override InGame.lua deleted." -ForegroundColor Green
    } elseif (Test-Path -LiteralPath (Split-Path $old)) {
        Write-Host "[OK]   Step 2: InGame.lua was already gone." -ForegroundColor Yellow
    } else {
        throw "Folder not found: $(Split-Path $old)"
    }
} catch {
    $problems += "Step 2: $($_.Exception.Message)"
}

# 3. Repair the root UI\InGame.lua
try {
    $lua = Join-Path $root 'UI\InGame.lua'
    if (-not (Test-Path -LiteralPath $lua)) { throw "File not found: $lua" }

    # Latin-1 maps every byte to itself, so the file's encoding is left untouched
    $enc = [Text.Encoding]::GetEncoding(28591)
    $text = [IO.File]::ReadAllText($lua, $enc)
    $nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }

    $pattern = '\bend[ \t]*(?=ContextPtr:LoadNewContext)'
    $count = [regex]::Matches($text, $pattern).Count

    if ($count -gt 0) {
        $fixed = [regex]::Replace($text, $pattern, "end$nl$nl")
        [IO.File]::WriteAllText($lua, $fixed, $enc)

        $check = [IO.File]::ReadAllText($lua, $enc)
        if ([regex]::IsMatch($check, $pattern)) { throw "The broken text is still there after saving." }
        Write-Host "[OK]   Step 3: Fixed $count place(s)." -ForegroundColor Green
    } elseif ($text.Contains('ContextPtr:LoadNewContext')) {
        Write-Host "[OK]   Step 3: No broken text found, file left unchanged." -ForegroundColor Yellow
    } else {
        throw "No ContextPtr:LoadNewContext line found. The file may be cut off; check it by hand."
    }
} catch {
    $problems += "Step 3: $($_.Exception.Message)"
}

# 4. Report
Write-Host ""
if ($problems.Count -eq 0) {
    Write-Host "SUCCESS: all steps completed." -ForegroundColor Green
} else {
    $problems | ForEach-Object { Write-Host "[FAIL] $_" -ForegroundColor Red }
    Write-Host "`nFAILED: $($problems.Count) step(s) had errors." -ForegroundColor Red
}
