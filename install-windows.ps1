<#
.SYNOPSIS
  Ergo stack installer for Windows 10 and 11. No Docker, no admin rights needed.

  Windows status: passed automated testing on a clean Windows machine (GitHub Actions, fake keys).
  Not yet tested with a real Amazon Bedrock call. Report problems in Issues.
  The Mac version was run end to end for real. Read what this script does first, it is short.

.DESCRIPTION
  Sets up, under one folder (default %USERPROFILE%\ergo-stack):
    Open WebUI (chat window, 127.0.0.1:8080) -> LiteLLM (translator, 127.0.0.1:4000) -> Amazon Bedrock
  Both start at logon through Scheduled Tasks and restart if they stop.

  It does NOT create an AWS account, users, keys, or budgets. Do those first (see README.md).
  It sends nothing to AWS unless you ask for the one small test message.

.PARAMETER DryRun       Print what would happen, change nothing.
.PARAMETER Yes          Do not ask questions. Needs AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY, WEBUI_ADMIN_EMAIL in the environment.
                        Never sends the paid test message unless you also pass -Test.
.PARAMETER Test         Send the one tiny test message (fraction of a cent) without asking.
.PARAMETER NoTest       Skip the paid test message.
.PARAMETER VerifyOnly   Only run health checks and (if you agree) the test message.
.PARAMETER Uninstall    Stop and remove the Scheduled Tasks. Keeps your data and keys.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\install-windows.ps1 -DryRun

.NOTES
  Optional environment overrides: ERGO_HOME, AWS_REGION (us-east-1), ERGO_MODEL_ID (global.amazon.ergo-1.0),
  OPEN_WEBUI_VERSION (0.13.5), LITELLM_VERSION (1.112.2), OWUI_PORT (8080), LITELLM_PORT (4000).
#>
[CmdletBinding()]
param(
  [switch]$DryRun,
  [switch]$Yes,
  [switch]$Test,
  [switch]$NoTest,
  [switch]$VerifyOnly,
  [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'

function Get-Setting([string]$Name, [string]$Default) {
  $v = [Environment]::GetEnvironmentVariable($Name)
  if ([string]::IsNullOrWhiteSpace($v)) { return $Default } else { return $v }
}

$ErgoHome   = Get-Setting 'ERGO_HOME' (Join-Path $env:USERPROFILE 'ergo-stack')
$AwsRegion  = Get-Setting 'AWS_REGION' 'us-east-1'
$ModelId    = Get-Setting 'ERGO_MODEL_ID' 'global.amazon.ergo-1.0'
$OwuiVer    = Get-Setting 'OPEN_WEBUI_VERSION' '0.13.5'
$LitellmVer = Get-Setting 'LITELLM_VERSION' '1.112.2'
$OwuiPort   = Get-Setting 'OWUI_PORT' '8080'
$LitePort   = Get-Setting 'LITELLM_PORT' '4000'
$TaskLite   = 'Ergo-LiteLLM'
$TaskOwui   = 'Ergo-OpenWebUI'
$ScriptDir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$Utf8NoBom  = New-Object System.Text.UTF8Encoding($false)

function Say([string]$m)  { Write-Host ""; Write-Host "==> $m" -ForegroundColor Cyan }
function Note([string]$m) { Write-Host "    $m" }
function Stop-Install([string]$m) { Write-Host ""; Write-Host "STOPPED: $m" -ForegroundColor Red; exit 1 }
function Do-It([string]$what, [scriptblock]$action) {
  if ($DryRun) { Note "[dry-run] $what" } else { & $action }
}
function Write-Locked([string]$Path, [string]$Content) {
  if ($DryRun) { Note "[dry-run] would write $Path"; return }
  [System.IO.File]::WriteAllText($Path, $Content, $Utf8NoBom)
  # Remove inherited permissions, then allow only the current user.
  & icacls.exe $Path /inheritance:r /grant:r "$($env:USERNAME):(R,W)" | Out-Null
}
function Get-EnvValue([string]$File, [string]$Key) {
  if (-not (Test-Path $File)) { return $null }
  foreach ($line in Get-Content $File) { if ($line -match "^$Key=(.*)$") { return $Matches[1] } }
  return $null
}
function New-Secret([int]$Bytes) {
  $b = New-Object byte[] $Bytes
  [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
  return ([BitConverter]::ToString($b) -replace '-', '').ToLower()
}
function Wait-For([string]$Url, [int]$Seconds) {
  $deadline = (Get-Date).AddSeconds($Seconds)
  while ((Get-Date) -lt $deadline) {
    try { Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 3 | Out-Null; return $true } catch {
      if ($_.Exception.Response) { return $true }   # any HTTP answer means the server is up
      Start-Sleep -Seconds 2
    }
  }
  return $false
}
function Ask-Yes([string]$q) {
  if ($Yes) { return $false }   # never auto-yes: used for the paid test
  return ((Read-Host "$q [y/N]") -match '^(y|yes)$')
}
function Read-Secret([string]$prompt) {
  $s = Read-Host -Prompt $prompt -AsSecureString
  $p = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
  try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($p) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($p) }
}
function Stop-ErgoProcesses {
  # Stop anything running out of our folder (the task's powershell plus litellm and open-webui).
  Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
    Where-Object { ($_.ExecutablePath -and $_.ExecutablePath -like "$ErgoHome\venv-*") -or ($_.CommandLine -and $_.CommandLine -like "*$ErgoHome\bin\start-*") } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}

# ---------------------------------------------------------------- uninstall
if ($Uninstall) {
  Say "Stopping and removing the Scheduled Tasks (your data and keys in $ErgoHome stay put)"
  foreach ($t in @($TaskOwui, $TaskLite)) {
    Do-It "Unregister-ScheduledTask $t" { Unregister-ScheduledTask -TaskName $t -Confirm:$false -ErrorAction SilentlyContinue }
  }
  Do-It "remove Startup folder fallback files" {
    $startup = [Environment]::GetFolderPath('Startup')
    Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $startup 'Ergo-LiteLLM.cmd'), (Join-Path $startup 'Ergo-OpenWebUI.cmd')
  }
  Do-It "stop running processes" { Stop-ErgoProcesses }
  Note "To delete everything including chats and keys: Remove-Item -Recurse -Force '$ErgoHome' (cannot be undone)."
  exit 0
}

# ---------------------------------------------------------------- 1. preflight
Say "1/8 Checking this PC"
Note "Windows status: passed automated testing on a clean Windows machine (GitHub Actions, fake keys). Not yet tested with a real Amazon Bedrock call. Report problems in Issues. If something fails, stop and report it, do not improvise."
if ($env:OS -ne 'Windows_NT') { Stop-Install "This script is for Windows." }
Note "Install folder: $ErgoHome. Region: $AwsRegion. Model: $ModelId"
if (-not (Test-Path (Join-Path $ScriptDir 'ergo-helper.py'))) { Stop-Install "ergo-helper.py must sit next to this script." }
if ($ErgoHome.Length -gt 60) { Note "Warning: a long install path can cause trouble on Windows. Consider a shorter ERGO_HOME." }

$skipToTest = $false
if ($VerifyOnly) {
  Say "Verify only"
  if (-not (Wait-For "http://127.0.0.1:$LitePort/health/liveliness" 10)) { Stop-Install "LiteLLM is not answering on port $LitePort. Check $ErgoHome\logs\litellm.log" }
  if (-not (Wait-For "http://127.0.0.1:$OwuiPort/" 10)) { Stop-Install "Open WebUI is not answering on port $OwuiPort. Check $ErgoHome\logs\openwebui.log" }
  Note "Both services are up."
  $skipToTest = $true
}

if (-not $skipToTest) {
  # -------------------------------------------------------------- 2. uv
  Say "2/8 Installing uv (a tool that gives each app its own sealed Python)"
  $uvBin = Join-Path $env:USERPROFILE '.local\bin'
  if (($env:Path -split ';') -notcontains $uvBin) { $env:Path = "$uvBin;$env:Path" }
  if (Get-Command uv -ErrorAction SilentlyContinue) { Note "uv already installed: $(uv --version)" } else {
    Do-It "irm https://astral.sh/uv/install.ps1 | iex" {
      Note "Downloading uv from astral.sh into $uvBin (user level, no admin)."
      Invoke-RestMethod https://astral.sh/uv/install.ps1 | Invoke-Expression
      if (-not (Get-Command uv -ErrorAction SilentlyContinue)) { Stop-Install "uv did not install. Open a new PowerShell window and run this script again." }
    }
  }

  # -------------------------------------------------------------- 3. folders
  Say "3/8 Creating folders"
  foreach ($d in @($ErgoHome, "$ErgoHome\data", "$ErgoHome\logs", "$ErgoHome\bin")) {
    Do-It "mkdir $d" { New-Item -ItemType Directory -Force -Path $d | Out-Null }
  }

  # -------------------------------------------------------------- 4. venvs
  Say "4/8 Installing Open WebUI $OwuiVer and LiteLLM $LitellmVer (several minutes the first time)"
  Note "This step shows no progress and can sit quiet for 5 to 10 minutes. Do not close the window."
  $pyOwui = "$ErgoHome\venv-owui\Scripts\python.exe"
  $pyLite = "$ErgoHome\venv-litellm\Scripts\python.exe"
  if (-not (Test-Path $pyOwui)) { Do-It "uv venv --python 3.11 venv-owui" { & uv venv --python 3.11 "$ErgoHome\venv-owui"; if ($LASTEXITCODE) { Stop-Install "Could not create the Open WebUI environment." } } }
  Do-It "uv pip install open-webui==$OwuiVer" { & uv pip install --quiet --python $pyOwui "open-webui==$OwuiVer"; if ($LASTEXITCODE) { Stop-Install "Open WebUI install failed." } }
  if (-not (Test-Path $pyLite)) { Do-It "uv venv --python 3.11 venv-litellm" { & uv venv --python 3.11 "$ErgoHome\venv-litellm"; if ($LASTEXITCODE) { Stop-Install "Could not create the LiteLLM environment." } } }
  Do-It "uv pip install litellm[proxy]==$LitellmVer boto3" { & uv pip install --quiet --python $pyLite "litellm[proxy]==$LitellmVer" boto3; if ($LASTEXITCODE) { Stop-Install "LiteLLM install failed." } }

  # -------------------------------------------------------------- 5. config + secrets
  Say "5/8 Writing config and locked key files (only you can read them)"
  Do-It "copy ergo-helper.py" { Copy-Item -Force (Join-Path $ScriptDir 'ergo-helper.py') "$ErgoHome\bin\ergo-helper.py" }

  $litellmConfig = @"
model_list:
  - model_name: ergo
    litellm_params:
      model: bedrock/converse/$ModelId
      aws_region_name: $AwsRegion
      aws_access_key_id: os.environ/AWS_ACCESS_KEY_ID
      aws_secret_access_key: os.environ/AWS_SECRET_ACCESS_KEY
general_settings:
  master_key: os.environ/LITELLM_MASTER_KEY
litellm_settings:
  drop_params: true
  telemetry: false
"@
  Write-Locked "$ErgoHome\litellm-config.yaml" ($litellmConfig + "`n")

  if (Test-Path "$ErgoHome\aws.env") { Note "aws.env already exists, keeping it." } else {
    $keyId = $env:AWS_ACCESS_KEY_ID; $keySecret = $env:AWS_SECRET_ACCESS_KEY
    if ($DryRun) { if (-not $keyId) { $keyId = 'DRYRUN' }; if (-not $keySecret) { $keySecret = 'DRYRUN' } }
    if (-not $keyId -or -not $keySecret) {
      if ($Yes) { Stop-Install "-Yes needs AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY in the environment." }
      Note "Paste the access key from your Bedrock-only IAM user. The secret is hidden as you type."
      $keyId = Read-Host "    Access key ID"
      $keySecret = Read-Secret "    Secret access key"
    }
    if (-not $keyId -or -not $keySecret) { Stop-Install "Both AWS values are required." }
    Write-Locked "$ErgoHome\aws.env" ("AWS_ACCESS_KEY_ID=$keyId`nAWS_SECRET_ACCESS_KEY=$keySecret`nAWS_REGION=$AwsRegion`nAWS_DEFAULT_REGION=$AwsRegion`n")
    $keyId = $null; $keySecret = $null
  }

  if (Test-Path "$ErgoHome\litellm.env") { Note "litellm.env already exists, keeping it." } else {
    Write-Locked "$ErgoHome\litellm.env" ("LITELLM_MASTER_KEY=sk-$(New-Secret 24)`n")
  }

  if (Test-Path "$ErgoHome\openwebui.env") { Note "openwebui.env already exists, keeping it." } else {
    $adminEmail = $env:WEBUI_ADMIN_EMAIL
    if (-not $adminEmail) {
      if ($DryRun) { $adminEmail = 'admin@example.com' }
      elseif ($Yes) { Stop-Install "-Yes needs WEBUI_ADMIN_EMAIL in the environment." }
      else { $adminEmail = Read-Host "    Email to use for your local Open WebUI admin login" }
    }
    if (-not $adminEmail) { Stop-Install "An admin email is required (any address works, it never leaves this PC)." }
    $adminPw = (New-Secret 12)
    Write-Locked "$ErgoHome\openwebui.env" ("WEBUI_SECRET_KEY=$(New-Secret 32)`nWEBUI_ADMIN_NAME=Admin`nWEBUI_ADMIN_EMAIL=$adminEmail`nWEBUI_ADMIN_PASSWORD=$adminPw`n")
    Note "Your Open WebUI login password is saved in $ErgoHome\openwebui.env. Copy it into your password manager, then close the file."
  }

  # -------------------------------------------------------------- 6. start scripts
  Say "6/8 Writing the two start scripts"
  $loader = @'
function Import-ErgoEnv([string]$File) {
  foreach ($line in Get-Content $File) {
    if ($line -match '^\s*#' -or $line -notmatch '=') { continue }
    $i = $line.IndexOf('=')
    [Environment]::SetEnvironmentVariable($line.Substring(0, $i).Trim(), $line.Substring($i + 1).Trim(), 'Process')
  }
}
'@
  $startLite = @"
# Started by Task Scheduler at logon. Loads keys from locked files, runs LiteLLM on localhost only.
$loader
Import-ErgoEnv '$ErgoHome\aws.env'
Import-ErgoEnv '$ErgoHome\litellm.env'
`$env:LITELLM_LOCAL_MODEL_COST_MAP = 'True'
`$env:PYTHONUTF8 = '1'
& '$ErgoHome\venv-litellm\Scripts\litellm.exe' --config '$ErgoHome\litellm-config.yaml' --host 127.0.0.1 --port $LitePort *>> '$ErgoHome\logs\litellm.log'
exit `$LASTEXITCODE
"@
  $startOwui = @"
# Started by Task Scheduler at logon. Open WebUI on localhost only, talking to LiteLLM.
$loader
Import-ErgoEnv '$ErgoHome\litellm.env'
Import-ErgoEnv '$ErgoHome\openwebui.env'
`$env:DATA_DIR = '$ErgoHome\data'
`$env:HF_HOME = '$ErgoHome\data\hf'
`$env:OPENAI_API_BASE_URL = 'http://127.0.0.1:$LitePort/v1'
`$env:OPENAI_API_KEY = `$env:LITELLM_MASTER_KEY
`$env:DEFAULT_MODELS = 'ergo'
`$env:WEBUI_AUTH = 'True'
`$env:ENABLE_SIGNUP = 'false'
`$env:ENABLE_OLLAMA_API = 'false'
# PDF fix for Open WebUI 0.13.x: give the model the whole file text, not just a filename tag.
`$env:RAG_FULL_CONTEXT = 'true'
`$env:SCARF_NO_ANALYTICS = 'true'; `$env:DO_NOT_TRACK = 'true'; `$env:ANONYMIZED_TELEMETRY = 'false'
`$env:PYTHONUTF8 = '1'
`$env:PYTHONPATH = '$ErgoHome\bin\pyfix'
Set-Location '$ErgoHome\data'
& '$ErgoHome\venv-owui\Scripts\open-webui.exe' serve --host 127.0.0.1 --port $OwuiPort *>> '$ErgoHome\logs\openwebui.log'
exit `$LASTEXITCODE
"@
  # Open WebUI 0.13.x calls tempfile.mkdtemp(dir='/tmp') at import time, and /tmp does not exist on Windows (found by CI on windows-latest).
  # This tiny sitecustomize.py, loaded only for Open WebUI through PYTHONPATH, points that call at the normal Windows temp folder.
  Do-It "create $ErgoHome\bin\pyfix" { New-Item -ItemType Directory -Force -Path "$ErgoHome\bin\pyfix" | Out-Null }
  $pyfix = @'
import tempfile
_orig_mkdtemp = tempfile.mkdtemp
def _mkdtemp(suffix=None, prefix=None, dir=None):
    if dir == '/tmp':
        dir = None
    return _orig_mkdtemp(suffix, prefix, dir)
tempfile.mkdtemp = _mkdtemp
'@
  Write-Locked "$ErgoHome\bin\pyfix\sitecustomize.py" ($pyfix + "`n")
  Write-Locked "$ErgoHome\bin\start-litellm.ps1" $startLite
  Write-Locked "$ErgoHome\bin\start-openwebui.ps1" $startOwui

  # -------------------------------------------------------------- 7. scheduled tasks
  Say "7/8 Setting both apps to start at logon and restart if they stop"
  function Register-ErgoTask([string]$Name, [string]$ScriptPath) {
    if ($DryRun) { Note "[dry-run] would register Scheduled Task $Name at logon and start it"; return }
    $taskArgs = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$ScriptPath`""
    try {
      $action    = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $taskArgs
      $trigger   = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
      $settings  = New-ScheduledTaskSettingsSet -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) `
                     -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
      $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
      Unregister-ScheduledTask -TaskName $Name -Confirm:$false -ErrorAction SilentlyContinue
      Register-ScheduledTask -TaskName $Name -Action $action -Trigger $trigger -Settings $settings -Principal $principal | Out-Null
      Start-ScheduledTask -TaskName $Name
      Note "Registered Scheduled Task $Name."
    } catch {
      # Some PCs (work laptops, locked policies) refuse logon tasks for standard users. Fall back to the Startup folder.
      Note "Scheduled Task was refused ($($_.Exception.Message)). Using the Startup folder instead (no automatic restart)."
      $startup = [Environment]::GetFolderPath('Startup')
      $cmdPath = Join-Path $startup "$Name.cmd"
      [System.IO.File]::WriteAllText($cmdPath, "@echo off`r`nstart `"`" /min powershell.exe $taskArgs`r`n", $Utf8NoBom)
      Start-Process -WindowStyle Hidden -FilePath 'powershell.exe' -ArgumentList $taskArgs
    }
  }
  Do-It "stop any running Ergo processes" { Stop-ErgoProcesses }
  Register-ErgoTask $TaskLite "$ErgoHome\bin\start-litellm.ps1"
  Register-ErgoTask $TaskOwui "$ErgoHome\bin\start-openwebui.ps1"

  # -------------------------------------------------------------- 8. verify
  Say "8/8 Checking that both apps came up (the first start of Open WebUI can take a minute or two)"
  if ($DryRun) { Note "[dry-run] would wait for ports $LitePort and $OwuiPort" } else {
    if (-not (Wait-For "http://127.0.0.1:$LitePort/health/liveliness" 120)) { Stop-Install "LiteLLM did not start. Read $ErgoHome\logs\litellm.log" }
    Note "LiteLLM is up on port $LitePort."
    if (-not (Wait-For "http://127.0.0.1:$OwuiPort/" 300)) { Stop-Install "Open WebUI did not start. Read $ErgoHome\logs\openwebui.log" }
    Note "Open WebUI is up on port $OwuiPort."
    # Make the Ergo model entry carry the File Context capability (PDF fix). Needs the admin to exist.
    foreach ($line in Get-Content "$ErgoHome\openwebui.env") {
      if ($line -match '^(WEBUI_ADMIN_EMAIL|WEBUI_ADMIN_PASSWORD)=(.*)$') { [Environment]::SetEnvironmentVariable($Matches[1], $Matches[2], 'Process') }
    }
    $env:OWUI_URL = "http://127.0.0.1:$OwuiPort"
    & $pyOwui "$ErgoHome\bin\ergo-helper.py" configure-model
    if ($LASTEXITCODE) { Write-Host "    WARNING: Ergo is installed, but PDF reading (File Context) is not switched on yet. Turn it on by hand: in Open WebUI open Admin, Models, Ergo, and tick File Context." -ForegroundColor Yellow }
  }
}

# ---------------------------------------------------------------- paid test (only if you agree)
$doTest = $false
if ($NoTest) { $doTest = $false }
elseif ($DryRun) { Note "[dry-run] would offer one tiny test message (costs a fraction of a cent)" }
elseif ($Test) { $doTest = $true }
elseif (Ask-Yes "Send ONE tiny test message to Ergo now? This is the only step that reaches AWS and costs a fraction of a cent.") { $doTest = $true }
if ($doTest) {
  $key = Get-EnvValue "$ErgoHome\litellm.env" 'LITELLM_MASTER_KEY'
  [Environment]::SetEnvironmentVariable('LITELLM_MASTER_KEY', $key, 'Process')
  $env:LITELLM_URL = "http://127.0.0.1:$LitePort"
  & "$ErgoHome\venv-litellm\Scripts\python.exe" "$ErgoHome\bin\ergo-helper.py" test-chat
  if ($LASTEXITCODE) { Note "The test failed. Common causes: brand-new AWS account still activating, wrong key, model not available in $AwsRegion. See the troubleshooting section of README.md." }
}

Say "Done"
Note "Open http://localhost:$OwuiPort and sign in with the email and password in $ErgoHome\openwebui.env."
Note "To make it feel like an app: in Edge or Chrome, open the menu and choose Install (Apps, Install this site as an app)."
Note "Logs: $ErgoHome\logs. Stop and remove the auto-start: .\install-windows.ps1 -Uninstall"
