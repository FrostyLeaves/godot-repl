@echo off
setlocal enabledelayedexpansion

REM Wrapper CLI for godot-repl. Reads .godot/repl_endpoint.json, opens one TCP
REM connection, sends one JSONRPC request, streams notifications, reads the
REM final response by id, prints the result.
REM
REM Recommended path for agents in single-call scenarios -- fewer tokens and
REM fewer quote-escape mistakes than constructing JSONRPC envelopes by hand.
REM
REM Use raw JSONRPC over TCP (see SKILL.md "Advanced") when you need:
REM   - mid-flight repl.cancel (requires a separate concurrent connection)
REM   - JSONRPC 2.0 batch requests
REM   - multi-method persistent sessions

set "PROJECT=%CD%"
set "TARGET=editor"
set "METHOD=repl.eval"
set "CODE="
set "FILE="
set "SESSION="
set "TIMEOUT_MS="
set "SERIALIZE="
set "JSON_OUT="

:parse
if "%~1"=="" goto run
if /i "%~1"=="-e" set "CODE=%~2" & shift & shift & goto parse
if /i "%~1"=="--eval" set "CODE=%~2" & shift & shift & goto parse
if /i "%~1"=="-f" set "FILE=%~2" & shift & shift & goto parse
if /i "%~1"=="--file" set "FILE=%~2" & shift & shift & goto parse
if /i "%~1"=="-V" set "METHOD=repl.validate" & shift & goto parse
if /i "%~1"=="--validate" set "METHOD=repl.validate" & shift & goto parse
if /i "%~1"=="--target" set "TARGET=%~2" & shift & shift & goto parse
if /i "%~1"=="--project" set "PROJECT=%~2" & shift & shift & goto parse
if /i "%~1"=="--session" set "SESSION=%~2" & shift & shift & goto parse
if /i "%~1"=="--timeout-ms" set "TIMEOUT_MS=%~2" & shift & shift & goto parse
if /i "%~1"=="--serialize" set "SERIALIZE=%~2" & shift & shift & goto parse
if /i "%~1"=="--json" set "JSON_OUT=1" & shift & goto parse
if /i "%~1"=="-h" goto help
if /i "%~1"=="--help" goto help
echo Unknown arg: %~1 1>&2 & exit /b 3

:help
echo Usage: repl.bat [options]
echo   -e, --eval CODE         Evaluate CODE
echo   -f, --file PATH         Evaluate file contents (preserves newlines)
echo   -V, --validate          Use repl.validate instead of repl.eval
echo   --target NAME           editor or runtime (default: editor)
echo   --project PATH          Path to the Godot project (default: %%CD%%)
echo   --session NAME          Session id (default: server's "default")
echo   --timeout-ms N          Per-call timeout in ms (default: 60000)
echo   --serialize JSON        Serialize opts, e.g. {"depth":5,"max_items":500}
echo   --json                  Output the full JSON response (notifications
echo                           are also relayed on stdout in this mode)
echo   -h, --help              Show help
echo.
echo During eval, repl.output / repl.log notifications stream to stderr.
echo The wrapper waits for the response line whose id matches the request.
echo.
echo Exit codes:
echo   0 ok ^| 1 runtime_error ^| 2 compile_error ^| 3 endpoint not found ^| 4 timeout
exit /b 0

:run
REM Fail loudly if -f path does not exist. Falling through with $code=null
REM in PowerShell produced {"code":null} requests that crashed the server's
REM _on_eval static-type assertion and returned result:null with no kind --
REM very confusing. Check here, in cmd's own CWD, so error messaging is clear.
if defined FILE if not exist "!FILE!" goto :file_not_found
goto :file_check_ok
:file_not_found
echo ERROR: -f file not found: !FILE! 1>&2
echo   (path is resolved relative to: %CD%) 1>&2
exit /b 3
:file_check_ok

set "ENDPOINT=%PROJECT%\.godot\repl_endpoint.json"
if not exist "%ENDPOINT%" (
    echo ERROR: endpoint not found: %ENDPOINT% 1>&2
    exit /b 3
)

set "REPL_CODE=!CODE!"
set "REPL_FILE=!FILE!"
set "REPL_METHOD=%METHOD%"
set "REPL_TARGET=%TARGET%"
set "REPL_ENDPOINT_FILE=%ENDPOINT%"
set "REPL_SESSION=!SESSION!"
set "REPL_TIMEOUT_MS=!TIMEOUT_MS!"
set "REPL_SERIALIZE=!SERIALIZE!"
set "REPL_JSON=!JSON_OUT!"

powershell -NoProfile -ExecutionPolicy Bypass -Command "& { $ep = Get-Content $env:REPL_ENDPOINT_FILE -Raw | ConvertFrom-Json; $t = $ep.($env:REPL_TARGET); if (-not $t) { [Console]::Error.WriteLine('no ' + $env:REPL_TARGET + ' endpoint'); exit 3 }; if ($env:REPL_FILE -and (Test-Path $env:REPL_FILE)) { $code = Get-Content $env:REPL_FILE -Raw } else { $code = $env:REPL_CODE }; if ($null -eq $code) { $code = '' }; $expectedId = 1; $params = [ordered]@{ code = [string]$code }; if ($env:REPL_SESSION) { $params.session = [string]$env:REPL_SESSION }; if ($env:REPL_TIMEOUT_MS) { $params.timeout_ms = [int]$env:REPL_TIMEOUT_MS }; if ($env:REPL_SERIALIZE) { $params.serialize = ($env:REPL_SERIALIZE | ConvertFrom-Json) }; $envelope = [ordered]@{ jsonrpc = '2.0'; method = $env:REPL_METHOD; params = $params; id = $expectedId }; $req = $envelope | ConvertTo-Json -Compress -Depth 100; $readSec = if ($env:REPL_TIMEOUT_MS) { [Math]::Max(5, [int]([int]$env:REPL_TIMEOUT_MS / 1000) + 5) } else { 65 }; try { $client = New-Object System.Net.Sockets.TcpClient; $client.ReceiveTimeout = $readSec * 1000; $client.SendTimeout = 10000; $client.Connect($t.host, [int]$t.port); $stream = $client.GetStream(); $writer = New-Object System.IO.StreamWriter($stream); $reader = New-Object System.IO.StreamReader($stream); $writer.WriteLine($req); $writer.Flush(); $resp = $null; while ($true) { $line = $reader.ReadLine(); if ($null -eq $line) { break }; if ([string]::IsNullOrWhiteSpace($line)) { continue }; try { $msg = $line | ConvertFrom-Json } catch { continue }; if ($msg.id -eq $expectedId) { $resp = $msg; $respLine = $line; break }; if ($msg.method -in @('repl.output','repl.log')) { if ($msg.params -and $msg.params.line) { [Console]::Error.Write([string]$msg.params.line) } }; if ($env:REPL_JSON -eq '1') { Write-Output $line } }; $client.Close(); if (-not $resp) { [Console]::Error.WriteLine('ERROR: no response (read timed out)'); exit 4 }; $kind = $resp.result.kind; if ($env:REPL_JSON -eq '1') { Write-Output $respLine; switch ($kind) { 'runtime_error' { exit 1 } 'compile_error' { exit 2 } 'timeout' { exit 4 } 'cancelled' { exit 1 } default { exit 0 } } } else { switch ($kind) { 'value' { Write-Output $resp.result.value_repr } 'compile_ok' { Write-Output 'COMPILE OK' } 'compile_error' { [Console]::Error.WriteLine($resp.result.message); exit 2 } 'runtime_error' { [Console]::Error.WriteLine($resp.result.message); exit 1 } 'timeout' { [Console]::Error.WriteLine('TIMEOUT'); exit 4 } default { Write-Output $respLine } } } } catch { [Console]::Error.WriteLine('ERROR: ' + $_.Exception.Message); exit 4 } }"
exit /b !errorlevel!