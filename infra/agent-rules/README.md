# Agent rules and hooks for AWS safety

AWS safety is split into two layers so global machine config stays free of project-specific logic:

1. **Global hard block (`~/.agents/hooks/block-aws.ps1`)**: Registered in `~/.claude/settings.json` and `~/.gemini/config/hooks.json`. Hard-denies all direct AWS CLIs (`aws`, `sam`, `cdk`, `eksctl`), AWS SDK calls (`boto3`, `paws`, `aws.s3`, `AWS.Tools`), and `~/.aws` / SSO cache / `AWS_*` credential reads across every directory on the machine. Hyphenated project shims pass through to workspace hooks.
2. **Project-local PAF wrapper gate (`.agents/hooks/paf-aws-gate.ps1`)**: Tracked in this repo and auto-registered via `.agents/hooks.json` (Antigravity) and `.claude/settings.json` (Claude Code). Gates `scripts/paf-aws.ps1` and protects the hook/wrapper files themselves.

IAM (`infra/iam/paf-agent-permission-set.json`) and the Batch compute/budget caps remain the hard security boundary.

## 1. Project-local `paf-aws-gate.ps1` behavior

| Action / Command | Claude Code | Antigravity |
|---|---|---|
| Edits or shell writes to `.agents/hooks*`, `.agents/plugins.json`, `.claude/settings.json`, or `.paf-aws/paf-aws.sha256` | deny | deny |
| Edits to `scripts/paf-aws.ps1` or `R/cloud/` | ask | force_ask |
| Raw `aws`/`sam`/`cdk`/`eksctl`, AWS SDKs, or `~/.aws` / `AWS_*` credential reads | deny | deny |
| `Rscript`/`R` running `R/cloud/` or `paf_aws.R` directly (bypassing the shim) | ask | force_ask |
| `scripts/paf-aws.ps1 whoami/plan/status/logs/cost/sync/ls/get`, alone on one line | allow | allow |
| `scripts/paf-aws.ps1 launch/terminate/promote` | ask | force_ask |
| `paf-aws.ps1` in a compound or multi-line command, or an unknown subcommand | ask | force_ask |
| Wrapper files changed since pinned in `.paf-aws/paf-aws.sha256` | deny | deny |
| Gate error on a payload mentioning AWS or protected hook files | deny (fail closed) | deny |
| Anything else | no decision | allow |

## 2. Pinning the wrapper (`.paf-aws/paf-aws.sha256`)

After reviewing any change to `scripts/paf-aws.ps1`, `R/cloud/`, `R/utils.R`, or `R/helpers/logging.R` on `main`, update the local pin file in the main checkout (gitignored under `.paf-aws/`, automatically resolved from git worktrees via `git rev-parse --git-common-dir`):

```powershell
New-Item -ItemType Directory -Force .paf-aws | Out-Null
powershell -NoProfile -File .agents\hooks\paf-aws-gate.ps1 -PrintPin . | Out-File -Encoding ascii .paf-aws\paf-aws.sha256
```

## 3. Global machine setup (one-time per PC)

Register `~/.agents/hooks/block-aws.ps1` in:

- `~/.claude/settings.json` (`hooks.PreToolUse`, matcher `Bash|PowerShell|Monitor|mcp__terminal__run_in_terminal`):
  ```json
  {
    "matcher": "Bash|PowerShell|Monitor|mcp__terminal__run_in_terminal",
    "hooks": [
      {
        "type": "command",
        "command": "powershell -NoProfile -File \"$HOME\\.agents\\hooks\\block-aws.ps1\"",
        "timeout": 15
      }
    ]
  }
  ```
- `~/.gemini/config/hooks.json`:
  ```json
  "block-aws": {
    "PreToolUse": [
      {
        "matcher": "run_command",
        "hooks": [
          {
            "type": "command",
            "command": "powershell -NoProfile -ExecutionPolicy Bypass -File \"~/.agents/hooks/block-aws.ps1\"",
            "timeout": 10
          }
        ]
      }
    ]
  }
  ```
- `~/.agents/AGENTS.md`:
  ```markdown
  - Never run AWS CLI commands (`aws`, `sam`, `cdk`, `eksctl`), AWS SDK calls (`boto3`, `paws`, `aws.s3`, etc.), or `aws sso login` yourself, in commands or in scripts, and never read or handle `~/.aws` credentials, config files, SSO caches, or `AWS_*` credential/profile variables, unless a project's own `AGENTS.md` explicitly defines an approved project-scoped wrapper. For anything else on AWS, explain what is needed and give the user the exact command(s) to run themselves.
  - Agents never launch EC2 instances or create or change cloud infrastructure (IAM, roles, budgets, quotas, Batch environments, launch templates). Write the change (policy JSON, CloudFormation, commands) and let the user apply it.
  ```
