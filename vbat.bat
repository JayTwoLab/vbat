<# :
@echo off
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -Command "& ([scriptblock]::Create([System.IO.File]::ReadAllText('%~f0', [System.Text.Encoding]::UTF8))) @args" -- %*
endlocal
goto :eof
#>

# --- Configure bat.exe path (auto-detect latest version) ---
$batCmd = $null

# 1) Check WinGet Links first
$wingetLink = "$env:LOCALAPPDATA\Microsoft\WinGet\Links\bat.exe"
if (Test-Path -LiteralPath $wingetLink) {
    $batCmd = $wingetLink
}

# 2) Search WinGet Packages for sharkdp.bat* and pick the newest bat.exe
if (-not $batCmd) {
    $wingetPackagesRoot = "$env:LOCALAPPDATA\Microsoft\WinGet\Packages"
    if (Test-Path -LiteralPath $wingetPackagesRoot) {
        $latestBat = Get-ChildItem -Path $wingetPackagesRoot -Filter "sharkdp.bat*" -Directory -ErrorAction SilentlyContinue |
            ForEach-Object {
                Get-ChildItem -Path $_.FullName -Filter "bat.exe" -File -ErrorAction SilentlyContinue
            } |
            Sort-Object LastWriteTime -Descending |
            Select-Object -First 1
        if ($latestBat) {
            $batCmd = $latestBat.FullName
        }
    }
}

# 3) Fallback to PATH / where.exe
if (-not $batCmd) {
    $cmdObj = Get-Command bat.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $cmdObj) {
        $cmdObj = Get-Command bat -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    }
    if ($cmdObj -and $cmdObj.Source) {
        $batCmd = $cmdObj.Source
    } else {
        $whereOut = & where.exe bat 2>$null | Select-Object -First 1
        if ($whereOut -and (Test-Path -LiteralPath $whereOut.Trim())) {
            $batCmd = $whereOut.Trim()
        }
    }
}

if (-not $batCmd) {
    Write-Host "Error: bat.exe를 찾을 수 없습니다. bat가 설치되어 있는지 확인하세요."
    exit 1
}

# --- Auto-detect file encoding function (UTF-8 vs CP949) ---
function Get-FileEncodingHelper([string]$path) {
    $bytes = [System.IO.File]::ReadAllBytes($path)
    if ($bytes.Length -eq 0) {
        return (New-Object System.Text.UTF8Encoding($false))
    }

    # 1. Check UTF-8 BOM (EF BB BF)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        return (New-Object System.Text.UTF8Encoding($false))
    }

    # 2. Check UTF-16 LE BOM (FF FE)
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        return [System.Text.Encoding]::Unicode
    }

    # 3. Validate UTF-8 without BOM (Strict Mode)
    $utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
    try {
        [void]$utf8Strict.GetString($bytes)
        return (New-Object System.Text.UTF8Encoding($false))
    } catch {
        return [System.Text.Encoding]::GetEncoding(949)
    }
}

# --- Parse arguments ---
$filePattern = ''
$encOverride = $null
$extraArgs = New-Object System.Collections.Generic.List[string]

for ($i = 0; $i -lt $args.Length; $i++) {
    $t = "$($args[$i])".Trim()
    if ($t -eq '') { continue }

    if ($t -eq '--help' -or $t -eq '-h') {
        Write-Host 'Usage:'
        Write-Host '  vbat [filename/pattern] [--encoding=value] [-e value] [bat options...]'
        exit
    }

    if ($t -like '--encoding=*') {
        $encOverride = $t.Substring(11)
    } elseif ($t -eq '--encoding' -or $t -eq '-e') {
        if ($i + 1 -lt $args.Length) {
            $encOverride = "$($args[++$i])".Trim()
        } else {
            Write-Host "Error: Missing value for '$t'"
            exit
        }
    } elseif ([string]::IsNullOrEmpty($filePattern) -and -not $t.StartsWith('-')) {
        $filePattern = $t
    } else {
        $extraArgs.Add($t)
    }
}

if (-not $filePattern) {
    Write-Host 'Error: Missing filename or pattern. Type `vbat -h` for help.'
    exit
}

# Set console and pipeline encoding to UTF-8 without BOM
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$OutputEncoding = $utf8NoBom
[Console]::OutputEncoding = $utf8NoBom
[Console]::InputEncoding = $utf8NoBom

# Use -File to avoid returning subdirectories when wildcards are used
$files = Get-ChildItem -Path $filePattern -File -ErrorAction SilentlyContinue

if (-not $files) {
    Write-Host "File(s) not found: $filePattern"
    exit
}

# --- Determine encoding per file and execute bat via UTF-8 byte stream ---
foreach ($f in $files) {
    $filePath = $f.FullName
    $encodingObj = $null

    # 1) Check if encoding is explicitly specified via CLI option or .encoding sidecar file
    $metaEnc = $null
    if ($encOverride) {
        $metaEnc = $encOverride
    } else {
        $metaPath = $filePath + '.encoding'
        if (Test-Path -LiteralPath $metaPath) {
            $metaContent = Get-Content -LiteralPath $metaPath -ErrorAction SilentlyContinue
            foreach ($line in $metaContent) {
                if ($line -match '^\s*encoding\s*=\s*(.+)$') {
                    $metaEnc = $Matches[1].Trim()
                    break
                }
            }
        }
    }

    if ($metaEnc) {
        if ($metaEnc -ieq 'CP949') { $metaEnc = 949 }
        if ($metaEnc -match '^\d+$') { $metaEnc = [int]$metaEnc }

        if ($metaEnc -ieq 'Default') {
            $encodingObj = [System.Text.Encoding]::Default
        } elseif ($metaEnc -ieq 'UTF-8' -or $metaEnc -ieq 'UTF8') {
            $encodingObj = $utf8NoBom
        } else {
            try {
                $encodingObj = [System.Text.Encoding]::GetEncoding($metaEnc)
            } catch {
                Write-Host "Error: Unsupported encoding '$metaEnc' for file $($f.Name)"
                continue
            }
        }
    } else {
        # 2) Auto-detect encoding by analyzing file bytes
        $encodingObj = Get-FileEncodingHelper -path $filePath
    }

    # Decode source file with detected/specified encoding, then re-encode as UTF-8 bytes
    $textContent = [System.IO.File]::ReadAllText($filePath, $encodingObj)
    $utf8Bytes = $utf8NoBom.GetBytes($textContent)

    $batArgs = @('--file-name', $f.Name) + $extraArgs.ToArray()

    # Start bat.exe and write raw UTF-8 bytes directly to its standard input
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $batCmd
    $psi.Arguments = ($batArgs | ForEach-Object {
        if ($_ -match '\s') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
    }) -join ' '
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true

    $proc = [System.Diagnostics.Process]::Start($psi)
    try {
        $proc.StandardInput.BaseStream.Write($utf8Bytes, 0, $utf8Bytes.Length)
        $proc.StandardInput.BaseStream.Flush()
    } finally {
        $proc.StandardInput.Close()
    }
    $proc.WaitForExit()
}
