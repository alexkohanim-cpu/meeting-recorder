#Requires -Version 5.1
# Install Meeting Recorder on Windows (Windows PowerShell 5.1 or PowerShell 7).
# Right-click > Run with PowerShell, or:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File install.ps1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
Set-Location -LiteralPath $here

function Test-PythonCommand {
    # Exit code of a Python probe. Native stderr is redirected only here, with errors not fatal,
    # because 5.1 turns redirected native stderr into errors.
    param([string[]]$Command)
    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $exe = $Command[0]
        $rest = @()
        if ($Command.Count -gt 1) { $rest = $Command[1..($Command.Count - 1)] }
        & $exe @rest -c 'import sys; sys.exit(0 if sys.version_info >= (3, 12) else 1)' 2>$null | Out-Null
        return $LASTEXITCODE
    } catch {
        return 9009
    } finally {
        $ErrorActionPreference = $saved
    }
}

function Invoke-Step {
    # Run a native program; stop with a clear message unless it exits 0.
    param([string]$What, [string]$Exe, [string[]]$Arguments)
    & $Exe @Arguments
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        Write-Host ("Failed: " + $What + " (exit " + $code + ")")
        exit 1
    }
}

$py = $null
foreach ($candidate in @(@('py', '-3.13'), @('py', '-3.12'), @('py', '-3.14'), @('python'))) {
    if ((Test-PythonCommand -Command $candidate) -eq 0) { $py = $candidate; break }
}
if ($null -eq $py) {
    Write-Host "Python 3.12 or newer is needed: https://www.python.org/downloads/windows/"
    Write-Host "Tick 'Add python.exe to PATH' while installing, then run this again."
    exit 1
}
Write-Host ("Using " + ($py -join ' '))

$venvPy = Join-Path $here '.venv\Scripts\python.exe'
if (-not (Test-Path -LiteralPath $venvPy)) {
    $pyArgs = @()
    if ($py.Count -gt 1) { $pyArgs = @($py[1]) }
    Invoke-Step -What 'creating the Python environment' -Exe $py[0] -Arguments ($pyArgs + @('-m', 'venv', '.venv'))
}
Invoke-Step -What 'updating pip' -Exe $venvPy -Arguments @('-m', 'pip', 'install', '--quiet', '--upgrade', 'pip')
Invoke-Step -What 'installing the Python packages' -Exe $venvPy -Arguments @('-m', 'pip', 'install', '--quiet', '-r', 'requirements.txt')
Invoke-Step -What 'fetching the speech models' -Exe $venvPy -Arguments @('setup_models.py')

$pyw = Join-Path $here '.venv\Scripts\pythonw.exe'
try {
    $shell = New-Object -ComObject WScript.Shell
    foreach ($dir in @([Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('Desktop'))) {
        $lnk = $shell.CreateShortcut((Join-Path $dir 'Meeting Recorder.lnk'))
        $lnk.TargetPath = $pyw
        $lnk.Arguments = '"' + (Join-Path $here 'launch.py') + '"'
        $lnk.WorkingDirectory = $here
        $lnk.Description = 'Record a meeting and get a transcript, offline'
        $lnk.Save()
    }
    Write-Host "Added Meeting Recorder to the Start menu and the desktop."
} catch {
    Write-Host ("Could not make the shortcuts (" + $_.Exception.Message + "). Start it with:")
    Write-Host ('  "' + $pyw + '" "' + (Join-Path $here 'launch.py') + '"')
}

Write-Host ""
& $venvPy doctor.py
exit 0
