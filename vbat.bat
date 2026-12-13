<# :
@echo off
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -Command "& ([scriptblock]::Create([System.IO.File]::ReadAllText('%~f0', [System.Text.Encoding]::UTF8))) @args" -- %*
endlocal
goto :eof
#>

# --- Configure bat.exe path ---
$batCmd = "$env:LOCALAPPDATA\Microsoft\WinGet\Links\bat.exe"
if (-not (Test-Path -LiteralPath $batCmd)) { 
    $batCmd = 'bat' 
}

# --- Auto-detect file encoding function (UTF-8 vs CP949) ---
function Get-FileEncodingHelper([string]$path) {
    $bytes = [System.IO.File]::ReadAllBytes($path)
    if ($bytes.Length -eq 0) { return (New-Object System.Text.UTF8Encoding($false)) }

    # 1. Check UTF-8 BOM (EF BB BF)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        return (New-Object System.Text.UTF8Encoding($true))
    }

    # 2. Check UTF-16 LE BOM (FF FE)
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        return [System.Text.Encoding]::Unicode
    }

    # 3. Validate UTF-8 without BOM (Strict Mode)
    # Determine byte-by-byte whether multibyte sequences are valid UTF-8
    $utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
    try {
        [void]$utf8Strict.GetString($bytes)
        # Treat as UTF-8 if pure ASCII or valid UTF-8
        return (New-Object System.Text.UTF8Encoding($false))
    } catch {
        # Fallback to CP949 if invalid UTF-8 byte sequence is encountered
        return [System.Text.Encoding]::GetEncoding(949)
    }
}

# --- Parse arguments ---
$filePattern = ''
$encOverride = $null

for ($i = 0; $i -lt $args.Length; $i++) {
    $t = "$($args[$i])".Trim()
    if ($t -eq '') { continue }
    
    if ($t -eq '--help' -or $t -eq '-h') {
        Write-Host 'Usage:'
        Write-Host '  vbat [filename/pattern] [--encoding=value] [-e value]'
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
    } else {
        $filePattern = $t
    }
}

if (-not $filePattern) {
    Write-Host 'Error: Missing filename or pattern. Type `vbat -h` for help.'
    exit
}

# Set console and pipeline encoding to UTF-8 without BOM (essential for PowerShell 5.1)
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

# --- Determine encoding per file and execute bat ---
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
        # 2) Auto-detect encoding by analyzing file bytes if no explicit setting is found
        $encodingObj = Get-FileEncodingHelper -path $filePath
    }

    # Read file and pipe to bat
    [System.IO.File]::ReadAllText($filePath, $encodingObj) | & $batCmd --file-name $f.Name
}
