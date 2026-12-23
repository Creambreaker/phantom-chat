$ErrorActionPreference = 'Stop'
$backendDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$venvPython = Join-Path $backendDir ".venv\Scripts\python.exe"

if (-not (Test-Path $venvPython)) {
    throw "未找到虚拟环境：$venvPython"
}

Write-Host "Starting Phantom Chat server on http://0.0.0.0:8000 ..." -ForegroundColor Red
Write-Host "PC Web Chat : http://127.0.0.1:8000" -ForegroundColor Yellow
Write-Host "Phone / LAN : http://<本机局域网IP>:8000" -ForegroundColor Yellow

Set-Location $backendDir
& $venvPython -m uvicorn app.main:app --host 0.0.0.0 --port 8000 --reload
