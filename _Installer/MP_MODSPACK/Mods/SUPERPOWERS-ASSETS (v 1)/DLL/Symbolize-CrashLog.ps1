param(
    [string]$Log = "CrashLog.txt",
    [string]$Dll = (Join-Path $PSScriptRoot "CvGameCore_Expansion2.dll"),
    [string]$Symbolizer = "llvm-symbolizer",
    [switch]$CallSites   # subtract 1 from every offset after the first (return addresses)
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $Log)) { throw "Log not found: $Log" }
if (-not (Test-Path -LiteralPath $Dll)) { throw "DLL not found: $Dll (pass -Dll <path>)" }
if (-not (Get-Command $Symbolizer -ErrorAction SilentlyContinue)) {
    throw "llvm-symbolizer not found. Add LLVM\bin to PATH or pass -Symbolizer <path>."
}

$Dll = (Resolve-Path -LiteralPath $Dll).Path
$text = Get-Content -LiteralPath $Log -Raw
$found = [regex]::Matches("$text", '\[CvGameCore_Expansion2\.dll\+0x([0-9A-Fa-f]+)\]', 'IgnoreCase')

if ($found.Count -eq 0) { Write-Warning "No CvGameCore_Expansion2.dll offsets in $Log"; return }

$i = 0
foreach ($m in $found) {
    $offset = [Convert]::ToUInt64($m.Groups[1].Value, 16)
    $query = $offset
    if ($CallSites -and $i -gt 0 -and $offset -gt 0) { $query = $offset - 1 }

    $lines = & $Symbolizer "--obj=$Dll" --relative-address --demangle --pretty-print ('0x{0:X}' -f $query)
    if ($LASTEXITCODE -ne 0) { throw "llvm-symbolizer failed with exit code $LASTEXITCODE" }

    "#{0,-3} +0x{1:X}" -f $i, $offset
    $lines | Where-Object { $_ } | ForEach-Object { "      $_" }
    $i++
}
