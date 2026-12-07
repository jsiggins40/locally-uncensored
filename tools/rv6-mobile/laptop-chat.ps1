# The chat page on a Windows laptop that stays on. The laptop keeps the app, your chats and
# the web search (which then goes out through your home internet); the model runs on a
# rented machine that only needs to be on while you chat (chat-runpod.sh or chat-vm.sh with
# "model" at the end). The phone opens the laptop's page over Tailscale.
#
# Needs: Windows 10 or 11, Tailscale installed and signed in on this laptop, about 10 GB of
# free disk, 8 GB of memory (the app itself uses about 1.2 GB). No graphics card needed. Run it in PowerShell (not as administrator):
#   irm https://raw.githubusercontent.com/jsiggins40/locally-uncensored/rv6-mobile-editor/tools/rv6-mobile/laptop-chat.ps1 | iex
# Run it again any time to update the app or change the machine the model is on.
# What it sets up:
#   - Open WebUI (the chat page), kept in your user folder; chats in  %USERPROFILE%\open-webui-data
#   - web search on in every new chat (DuckDuckGo, no account needed)
#   - a start-up task, so the page comes back by itself after a restart and sign-in
#   - the phone's link:  https://<this laptop>.<your tailnet>.ts.net:8443/
#   - no sleep while plugged in (a sleeping laptop can't answer the phone)
$ErrorActionPreference = 'Stop'
$dir  = Join-Path $env:USERPROFILE 'open-webui'
$data = Join-Path $env:USERPROFILE 'open-webui-data'
$log  = Join-Path $dir 'open-webui.log'
New-Item -ItemType Directory -Force -Path $dir, $data | Out-Null

Write-Host '== Tailscale'
$ts = Get-Command tailscale -ErrorAction SilentlyContinue
if (-not $ts) { $p = 'C:\Program Files\Tailscale\tailscale.exe'; if (Test-Path $p) { $ts = $p } } else { $ts = $ts.Source }
if (-not $ts) { throw 'Tailscale is not installed on this laptop. Install it from tailscale.com/download, sign in with the same account as your phone, and run this again.' }
$st = & $ts status --json | ConvertFrom-Json
$me = $st.Self.DNSName.TrimEnd('.')
$suffix = $st.MagicDNSSuffix
if (-not $me -or -not $suffix) { throw 'Tailscale is installed but not signed in. Open the Tailscale app, sign in, and run this again.' }
Write-Host "   this laptop: $me"

Write-Host '== Which machine has the model?'
Write-Host "   Its Tailscale name, as shown in the Tailscale app (the model-only setups call it 'gpu')."
$gpu = Read-Host '   Name (press Enter for gpu)'
if ([string]::IsNullOrWhiteSpace($gpu)) { $gpu = 'gpu' }
$gpu = $gpu.Trim().ToLower() -replace '\..*$', ''
$api = "https://$gpu.$suffix`:8445/v1"
Write-Host "   the model will be asked at $api"

Write-Host '== The installer tool (uv)'
$uv = Join-Path $env:USERPROFILE '.local\bin\uv.exe'
if (-not (Test-Path $uv)) {
  powershell -NoProfile -ExecutionPolicy Bypass -Command 'irm https://astral.sh/uv/install.ps1 | iex' | Out-Null
}
if (-not (Test-Path $uv)) { throw 'The installer tool (uv) did not install. Check the internet connection and run this again.' }

Write-Host '== Open WebUI, the chat page (a few GB the first time: 10-20 minutes)'
& $uv tool install --python 3.11 --upgrade open-webui
$app = Join-Path $env:USERPROFILE '.local\bin\open-webui.exe'
if (-not (Test-Path $app)) { throw 'Open WebUI did not install. Scroll up for the reason, then run this again.' }

Write-Host '== Start-up script'
$start = Join-Path $dir 'start-chat.ps1'
@"
# Written by laptop-chat.ps1; run it again to change these settings.
`$env:DATA_DIR = '$data'
`$env:WEBUI_AUTH = 'False'
`$env:ENABLE_PERSISTENT_CONFIG = 'False'
`$env:ENABLE_OPENAI_API = 'True'
`$env:OPENAI_API_BASE_URL = '$api'
`$env:OPENAI_API_KEY = 'local'
`$env:ENABLE_OLLAMA_API = 'False'
# Web search from this laptop's own connection, on in every new chat
`$env:ENABLE_WEB_SEARCH = 'True'
`$env:WEB_SEARCH_ENGINE = 'duckduckgo'
`$env:WEB_SEARCH_RESULT_COUNT = '3'
`$env:WEB_FETCH_MAX_CONTENT_LENGTH = '5000'
`$env:DEFAULT_MODEL_METADATA = '{"capabilities":{"web_search":true},"defaultFeatureIds":["web_search"]}'
# Light on memory (this laptop has 8 GB): the app doesn't load its own document-search model.
# A file you attach goes to the model whole instead, and search results go straight to it.
`$env:RAG_EMBEDDING_ENGINE = 'openai'
`$env:BYPASS_EMBEDDING_AND_RETRIEVAL = 'True'
`$env:BYPASS_WEB_SEARCH_EMBEDDING_AND_RETRIEVAL = 'True'
# The answer is saved while it is written: leave the page and it is there on reload
`$env:ENABLE_REALTIME_CHAT_SAVE = 'True'
`$env:PYTHONIOENCODING = 'utf-8'
while (`$true) {
  & '$app' serve --host 127.0.0.1 --port 8080 *>> '$log'
  Add-Content -Path '$log' -Value "`$(Get-Date -Format s) Open WebUI stopped; starting again in 5 s"
  Start-Sleep -Seconds 5
}
"@ | Set-Content -Path $start -Encoding UTF8

Write-Host '== Start by itself after every sign-in'
$task = 'Open WebUI chat'
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$start`""
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
Stop-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
Get-Process -Name 'open-webui' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Register-ScheduledTask -TaskName $task -Action $action -Trigger $trigger -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskName $task

Write-Host '== Stay awake while plugged in'
try {
  powercfg /change standby-timeout-ac 0 | Out-Null
  powercfg /change hibernate-timeout-ac 0 | Out-Null
  powercfg /setacvalueindex SCHEME_CURRENT SUB_BUTTONS LIDACTION 0 | Out-Null
  powercfg /setactive SCHEME_CURRENT | Out-Null
  Write-Host '   sleep is off on mains power, and closing the lid no longer sleeps it'
} catch {
  Write-Host '   Could not change the power settings. In Settings > System > Power, set "When plugged in, put my device to sleep" to Never.'
}

Write-Host '== The phone''s link (Tailscale, your devices only)'
& $ts serve --bg --https=8443 http://127.0.0.1:8080 | Out-Null

Write-Host '== Waiting for the chat page (the first start takes a few minutes)'
$up = $false
foreach ($i in 1..120) {
  try { $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 3 http://127.0.0.1:8080/health; if ($r.StatusCode -eq 200) { $up = $true; break } } catch { }
  Start-Sleep -Seconds 3
}
Write-Host ''
Write-Host '=============================================================='
if ($up) { Write-Host ' CHAT PAGE READY on this laptop.' } else { Write-Host " The chat page has not answered yet. It may still be starting; its log: $log" }
Write-Host ' On the phone or any of your devices, with Tailscale on:'
Write-Host "   https://$me`:8443/"
Write-Host " It answers when the machine with the model ($gpu) is running. When that machine is off,"
Write-Host ' the page still opens and your chats are there; it just cannot reply.'
Write-Host ' Keep the laptop plugged in and signed in (locking the screen is fine).'
Write-Host '=============================================================='
