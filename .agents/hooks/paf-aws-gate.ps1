# paf-aws-gate.ps1: project-scoped PreToolUse hook for paf-models (Claude Code & Antigravity).
# Registered via .agents/hooks.json (Antigravity) and .claude/settings.json (Claude Code).
# Works alongside global ~/.agents/hooks/block-aws.ps1:
#
#   File edits / shell writes to .agents/hooks*, .agents/plugins.json,
#     .claude/settings.json, or .paf-aws/paf-aws.sha256               -> deny
#   File edits to scripts/paf-aws.ps1 or R/cloud/                     -> ask / force_ask
#   Raw aws CLI, AWS SDKs, or ~/.aws / AWS_* credential reads         -> deny (defense in depth)
#   R/Rscript running R/cloud/ or paf_aws.R directly (bypassing shim) -> ask / force_ask
#   paf-aws.ps1 whose wrapper files changed since pinned              -> deny
#   paf-aws.ps1 read-only subcommand, alone on one line               -> allow
#   paf-aws.ps1 mutating (launch|terminate|promote) or compound       -> ask / force_ask
#   gate error on a payload mentioning aws or protected hook files    -> deny (fail closed)
#   anything else                                                     -> no decision (Claude) / allow (Antigravity)
#
# Re-pin after reviewing changes to scripts/paf-aws.ps1, R/cloud/, R/utils.R, or R/helpers/logging.R:
#   powershell -NoProfile -File .agents\hooks\paf-aws-gate.ps1 -PrintPin . | Out-File -Encoding ascii .paf-aws\paf-aws.sha256

param([string]$PrintPin = "")

$ReadOnly = @("whoami", "plan", "status", "logs", "cost", "sync", "ls", "get")
$Mutating = @("launch", "terminate", "promote")

function Get-WrapperHash([string]$root) {
    $files = @()
    foreach ($rel in @("scripts\paf-aws.ps1", "R\utils.R", "R\helpers\logging.R")) {
        $files += @(Get-Item -LiteralPath (Join-Path $root $rel) -ErrorAction SilentlyContinue)
    }
    $cloud = Join-Path $root "R\cloud"
    if (Test-Path -LiteralPath $cloud) {
        $files += Get-ChildItem -LiteralPath $cloud -Recurse -File -Filter *.R | Sort-Object FullName
    }
    if ($files.Count -eq 0) { return "" }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $joined = ($files | ForEach-Object {
        $rel = $_.FullName.Substring($root.Length).TrimStart('\', '/').Replace('\', '/')
        $text = [System.IO.File]::ReadAllText($_.FullName) -replace "`r`n", "`n"
        $fileHash = [System.BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($text))) -replace "-", ""
        $rel + ":" + $fileHash
    }) -join "`n"
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($joined)
    return ([System.BitConverter]::ToString($sha.ComputeHash($bytes)) -replace "-", "")
}

function Get-MainRepoRoot([string]$dir) {
    $common = (& git -C $dir rev-parse --git-common-dir 2>$null)
    if ($common) {
        if (-not [System.IO.Path]::IsPathRooted($common)) {
            $common = Join-Path $dir $common
        }
        $resolved = Resolve-Path -LiteralPath $common -ErrorAction SilentlyContinue
        if ($resolved) { return (Split-Path -Parent $resolved.Path) }
    }
    $top = (& git -C $dir rev-parse --show-toplevel 2>$null)
    if ($top) { return (Resolve-Path -LiteralPath $top).Path }
    return ""
}

if ($PrintPin) { Get-WrapperHash ((Resolve-Path $PrintPin).Path); exit 0 }

$raw = [Console]::In.ReadToEnd()
if ([string]::IsNullOrWhiteSpace($raw)) { exit 0 }
$isAgy = $raw -match '"toolCall"'

function Out-Decision([string]$decision, [string]$reason) {
    if ($isAgy) {
        if ($decision -eq "ask") { $decision = "force_ask" }
        @{ decision = $decision; reason = $reason } | ConvertTo-Json -Compress
        exit 0
    }
    if ($decision -eq "none") { exit 0 }
    @{ hookSpecificOutput = @{
        hookEventName = "PreToolUse"; permissionDecision = $decision; permissionDecisionReason = $reason } } |
        ConvertTo-Json -Compress -Depth 5
    exit 0
}

function Exit-NoDecision { if ($isAgy) { Out-Decision "allow" "" } else { exit 0 } }

function Test-FileTarget([string]$filePath) {
    if ([string]::IsNullOrEmpty($filePath)) { return }
    $norm = $filePath.Replace('\', '/')
    if ($norm -match '(?i)(^|/)(\.agents/hooks(/|$)|\.agents/hooks\.json$|\.agents/plugins\.json$|\.claude/settings\.json$|\.paf-aws/paf-aws\.sha256$|paf-aws\.sha256$)') {
        Out-Decision "deny" "Hook configuration and wrapper hash-pin files are protected; ask the user to edit or re-pin manually."
    }
    if ($norm -match '(?i)(^|/)(scripts/paf-aws\.ps1$|R/cloud(/|$))') {
        Out-Decision "ask" "Editing the PAF cloud wrapper (scripts/paf-aws.ps1 or R/cloud/) requires explicit user approval, review, and re-pin before next run."
    }
}

function Invoke-Gate {
    $json = $raw | ConvertFrom-Json
    $cwd = $json.cwd

    if ($isAgy) {
        $toolName = $json.toolCall.name
        $fileTarget = $json.toolCall.args.Path
        if ([string]::IsNullOrEmpty($fileTarget)) { $fileTarget = $json.toolCall.args.TargetFile }
        $cmd = $json.toolCall.args.CommandLine
        if ([string]::IsNullOrEmpty($cmd)) { $cmd = $json.toolCall.args.command }
    } else {
        $toolName = $json.tool_name
        $fileTarget = $json.tool_input.file_path
        $cmd = $json.tool_input.command
    }

    if ($toolName -match '(?i)^(write_file|write_to_file|edit_file|replace_file_content|multi_replace_file_content|Write|Edit|MultiEdit)$') {
        Test-FileTarget $fileTarget
        Exit-NoDecision
    }

    if ([string]::IsNullOrEmpty($cmd)) { Exit-NoDecision }

    $shellHookTamper = '(?i)(Out-File|Set-Content|Add-Content|Copy-Item|Move-Item|Remove-Item|\brm\b|\bmv\b|\bcp\b|\btee\b|sed\s+-i|>{1,2}).*(\.agents[\\/]hooks|hooks\.json|\.agents[\\/]plugins\.json|\.claude[\\/]settings\.json|paf-aws\.sha256)'
    $shellHookTamperRev = '(?i)(\.agents[\\/]hooks|hooks\.json|\.agents[\\/]plugins\.json|\.claude[\\/]settings\.json|paf-aws\.sha256).*(Out-File|Set-Content|Add-Content|Remove-Item|>{1,2})'
    if ($cmd -match $shellHookTamper -or $cmd -match $shellHookTamperRev) {
        Out-Decision "deny" "Modifying hook configuration or wrapper hash-pin files via shell commands is off-limits for agents."
    }

    $rawAws = '(?i)(^|[\s;&|(){}\[\],''"`=\\/])(aws|sam|cdk|eksctl)(\.exe|\.cmd)?[''"]?(\s+\S|\s*[,)\]])'
    if ($cmd -match $rawAws) {
        Out-Decision "deny" ("Raw AWS CLI is off-limits for agents. Use scripts/paf-aws.ps1 (status/plan/logs/cost/sync/ls/get are allowed; " +
            "launch/terminate/promote need the user's approval), or give the user the exact command to run themselves.")
    }
    $sdk = '(?i)(\bboto3\b|\bbotocore\b|\bpaws(\.[a-z]+)?\b|\baws\.(s3|ec2|signature)\b|AWS\.Tools|AWSPowerShell)'
    if ($cmd -match $sdk) {
        Out-Decision "deny" "AWS SDK use is off-limits for agents; AWS access goes only through scripts/paf-aws.ps1."
    }
    $credRead = ('(?i)(\.aws[\\/]|[\\/]\.aws\b|sso[\\/]cache|export-credentials|AWS_SHARED_CREDENTIALS_FILE|AWS_CONFIG_FILE|' +
        'AWS_(PROFILE|DEFAULT_PROFILE|ACCESS_KEY_ID|SECRET_ACCESS_KEY|SESSION_TOKEN)|\$env:AWS_|printenv\s+AWS_|--profile\s+[''"]?paf-agent)')
    if ($cmd -match $credRead) {
        Out-Decision "deny" "Agents never read AWS credential or config files, SSO caches, or AWS credential/profile variables."
    }

    $runsR = '(?i)\b(Rscript|Rterm)(\.exe)?\b|\bR(\.exe)?[ \t]+(-e|-f|--file|--vanilla|--no-save|--slave)\b'
    if ($cmd -match $runsR -and $cmd -match '(?i)(R[\\/]cloud|paf_aws)') {
        Out-Decision "ask" "Runs the cloud wrapper's R code directly instead of scripts/paf-aws.ps1: approve only if you expect it."
    }

    if ($cmd -notmatch '(?i)paf-aws(\.ps1)?(?![-a-z0-9])') { Exit-NoDecision }

    if ($cwd) {
        $wtRoot = (& git -C $cwd rev-parse --show-toplevel 2>$null)
        $mainRoot = Get-MainRepoRoot $cwd
        if ($wtRoot -and $mainRoot) {
            $wtRoot = (Resolve-Path -LiteralPath $wtRoot).Path
            $pinFile = Join-Path $mainRoot ".paf-aws\paf-aws.sha256"
            if (Test-Path -LiteralPath $pinFile) {
                $pinned = (Get-Content -LiteralPath $pinFile -Raw).Trim()
                if ((Get-WrapperHash $wtRoot) -ne $pinned) {
                    Out-Decision "deny" "scripts/paf-aws.ps1 or R/cloud/ changed since the user pinned them. Review the change and re-pin .paf-aws/paf-aws.sha256."
                }
            }
        }
    }

    $launcher = '((powershell|pwsh)(\.exe)?[ \t]+(-(NoProfile|NonInteractive|ExecutionPolicy[ \t]+Bypass)[ \t]+)*-File[ \t]+)?'
    $single = '^[ \t]*(&[ \t]*)?' + $launcher + '[''"]?(\.[\\/])?scripts[\\/]paf-aws\.ps1[''"]?(?<args>([ \t]+[A-Za-z0-9._:/=,+-]+)*)[ \t]*$'
    if ($cmd -match '[\r\n]' -or $cmd -notmatch $single) {
        Out-Decision "ask" "paf-aws.ps1 inside a compound, multi-line, or unusual command line: approve only if every part is expected."
    }
    $sub = (($Matches["args"].Trim() -split '[ \t]+') | Select-Object -First 1).ToLower()

    if ($Mutating -contains $sub) {
        Out-Decision "ask" "PAF cloud action '$sub': approve only if it matches the plan you approved in chat (plan id, jobs, cost)."
    }
    if ($ReadOnly -contains $sub) { Out-Decision "allow" "Read-only paf-aws subcommand." }
    Out-Decision "ask" "Unknown paf-aws subcommand '$sub'."
}

try {
    $ErrorActionPreference = "Stop"
    Invoke-Gate
} catch {
    if ($raw -match '(?i)(aws|boto|paws|\.agents[\\/]hooks|hooks\.json|paf-aws\.sha256)') {
        Out-Decision "deny" ("paf-aws-gate failed on a sensitive payload, failing closed: " + $_.Exception.Message)
    }
    Exit-NoDecision
}
