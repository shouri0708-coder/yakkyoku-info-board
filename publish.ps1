#Requires -Version 5.1
<#
  publish.ps1 - Publish the board to GitHub Pages (first-time setup and every later update).

  Run it from the "publish to GitHub" bat file in this folder: a visible console window is
  required because the GitHub sign-in and the installer prompts are interactive.

  Steps:
    1. check Git and GitHub CLI, install them with winget when missing
    2. gh auth login (browser), gh auth setup-git
    3. git init / commit in this folder, create the GitHub repository, push
    4. enable GitHub Pages (built by GitHub Actions), wait for the first run, show the URL

  Keep this file ASCII-only (Windows PowerShell 5.1 reads BOM-less files as the ANSI code page);
  every Japanese message lives in sources.json -> publishMessages.
#>
[CmdletBinding()]
param(
    [switch]$NoWait,
    [switch]$Yes      # skip the initial "press Enter" confirmation
)
$ErrorActionPreference = 'Continue'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $Root

$cfgText = [IO.File]::ReadAllText((Join-Path $Root 'sources.json'), [Text.Encoding]::UTF8)
$cfg = $cfgText | ConvertFrom-Json
$pub = $cfg.publish
$msgs = $cfg.publishMessages

function Get-PropSafe($obj, [string]$name, $default) {
    if ($null -ne $obj -and $obj.PSObject.Properties[$name]) { return $obj.$name }
    return $default
}
function Say([string]$key, [string]$fallback, [object[]]$fmtArgs = @(), [string]$color = 'White') {
    $t = [string](Get-PropSafe $msgs $key $fallback)
    if ($fmtArgs.Count -gt 0) { $t = $t -f $fmtArgs }
    Write-Host $t -ForegroundColor $color
}
function Test-Cmd([string]$name) { return [bool](Get-Command $name -ErrorAction SilentlyContinue) }
function Update-PathFromRegistry {
    $m = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $u = [Environment]::GetEnvironmentVariable('Path', 'User')
    $env:Path = "$m;$u;$env:Path"
}
function Get-FirstLine($value) {
    $s = @($value | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
    if ($s.Count -eq 0) { return '' }
    return $s[0].Trim()
}

$repoName = [string](Get-PropSafe $pub 'repoName' 'yakkyoku-info-board')
$repoDesc = [string](Get-PropSafe $pub 'description' 'Pharmacy information board')

Write-Host ''
Say 'intro' 'Publishing the board to GitHub Pages.' @() 'Cyan'
Say 'steps' 'Steps: tools -> sign in -> upload -> first run'
Write-Host ''
if (-not $Yes) {
    Say 'pressEnter' 'Press Enter to continue (close this window to cancel)'
    [void](Read-Host)
}

# ---------------------------------------------------------------- 1. tools
Update-PathFromRegistry
$needGit = -not (Test-Cmd 'git')
$needGh = -not (Test-Cmd 'gh')
if ($needGit -or $needGh) {
    if (-not (Test-Cmd 'winget')) {
        Say 'needWinget' 'winget not found. Install Git and GitHub CLI manually, then run again.' @() 'Yellow'
        Write-Host '  Git        : https://git-scm.com/download/win'
        Write-Host '  GitHub CLI : https://cli.github.com/'
        exit 1
    }
    if ($needGit) {
        Say 'installing' 'Installing {0} ...' @('Git') 'Cyan'
        & winget install --id Git.Git -e --source winget
        if ($LASTEXITCODE -ne 0) { Say 'installFailed' 'Install of {0} failed: {1}' @('Git', 'https://git-scm.com/download/win') 'Yellow'; exit 1 }
    }
    if ($needGh) {
        Say 'installing' 'Installing {0} ...' @('GitHub CLI') 'Cyan'
        & winget install --id GitHub.cli -e --source winget
        if ($LASTEXITCODE -ne 0) { Say 'installFailed' 'Install of {0} failed: {1}' @('GitHub CLI', 'https://cli.github.com/') 'Yellow'; exit 1 }
    }
    Update-PathFromRegistry
    if (-not (Test-Cmd 'git') -or -not (Test-Cmd 'gh')) {
        Say 'installedRestart' 'Installed. Close this window and run the bat file again.' @() 'Green'
        exit 0
    }
}

# ---------------------------------------------------------------- 2. sign in
& gh auth status -h github.com *> $null
if ($LASTEXITCODE -ne 0) {
    Write-Host ''
    Say 'loginNeeded' 'Sign in to GitHub: answer the questions with Enter, note the code, press Enter to open the browser.' @() 'Cyan'
    Write-Host ''
    & gh auth login --hostname github.com --git-protocol https --web
    if ($LASTEXITCODE -ne 0) { Say 'loginFailed' 'GitHub sign-in failed.' @() 'Yellow'; exit 1 }
}
& gh auth setup-git *> $null
$login = Get-FirstLine (& gh api user --jq .login)
if (-not $login) { Say 'loginFailed' 'GitHub sign-in failed.' @() 'Yellow'; exit 1 }
Say 'loggedIn' 'GitHub account: {0}' @($login) 'Green'

# ---------------------------------------------------------------- 3. local repository
if (-not (Test-Path (Join-Path $Root '.git'))) {
    & git init -q -b main
    if ($LASTEXITCODE -ne 0) { & git init -q; & git checkout -q -b main }
}
# commit identity for this repository only (the user's global git settings are left alone)
if (-not (Get-FirstLine (& git config user.name))) { & git config user.name $login }
if (-not (Get-FirstLine (& git config user.email))) {
    $uid = Get-FirstLine (& gh api user --jq .id)
    & git config user.email ('{0}+{1}@users.noreply.github.com' -f $uid, $login)
}
& git add -A
if (Get-FirstLine (& git status --porcelain)) {
    & git commit -q -m ('Publish board ({0})' -f (Get-Date).ToString('yyyy-MM-dd HH:mm'))
} else {
    Say 'nothingToCommit' 'No changes since the last publish.'
}

# ---------------------------------------------------------------- 4. remote + push
$remote = Get-FirstLine (& git remote get-url origin 2>$null)
if (-not $remote) {
    & gh repo view ('{0}/{1}' -f $login, $repoName) *> $null
    if ($LASTEXITCODE -eq 0) {
        Say 'repoExists' 'Repository {0} exists; uploading the update.' @($repoName)
        & git remote add origin ('https://github.com/{0}/{1}.git' -f $login, $repoName)
    } else {
        Say 'repoCreate' 'Creating repository {0} on GitHub ...' @($repoName) 'Cyan'
        & gh repo create $repoName --public --source . --remote origin --description $repoDesc
        if ($LASTEXITCODE -ne 0) { Say 'repoFailed' 'Could not create the repository.' @() 'Yellow'; exit 1 }
    }
}
Say 'pushing' 'Uploading to GitHub ...' @() 'Cyan'
& git push -q -u origin main
if ($LASTEXITCODE -ne 0) {
    # a token without the "workflow" scope cannot upload .github/workflows: add the scope and retry once
    & gh auth refresh -h github.com -s workflow
    & git push -q -u origin main
    if ($LASTEXITCODE -ne 0) { Say 'pushFailed' 'Upload failed.' @() 'Yellow'; exit 1 }
}

# ---------------------------------------------------------------- 5. GitHub Pages (built by Actions)
$api = 'repos/{0}/{1}/pages' -f $login, $repoName
& gh api -X GET $api *> $null
if ($LASTEXITCODE -ne 0) {
    & gh api -X POST $api -f build_type=workflow *> $null
} else {
    & gh api -X PUT $api -f build_type=workflow *> $null
}
if ($LASTEXITCODE -eq 0) { Say 'pagesEnabled' 'GitHub Pages enabled.' @() 'Green' } else { Say 'pagesWarn' 'Pages setup failed (fine if it is already enabled).' @() 'Yellow' }

# ---------------------------------------------------------------- 6. first run on GitHub
$url = 'https://{0}.github.io/{1}/' -f $login.ToLower(), $repoName
if (-not $NoWait) {
    Say 'runWait' 'Running the collection on GitHub (3-6 minutes) ...' @() 'Cyan'
    Start-Sleep -Seconds 20
    $runId = Get-FirstLine (& gh run list --workflow update.yml --limit 1 --json databaseId --jq '.[0].databaseId')
    if (-not $runId -or $runId -eq 'null') {
        & gh workflow run update.yml --ref main *> $null
        Start-Sleep -Seconds 20
        $runId = Get-FirstLine (& gh run list --workflow update.yml --limit 1 --json databaseId --jq '.[0].databaseId')
    }
    if ($runId -and $runId -ne 'null') {
        & gh run watch $runId --exit-status
        if ($LASTEXITCODE -ne 0) {
            Say 'runFailed' 'The run on GitHub failed; last log lines:' @() 'Yellow'
            & gh run view $runId --log-failed | Select-Object -Last 40
            exit 1
        }
    }
}

Write-Host ''
Say 'done' 'Published: {0}' @($url) 'Green'
Say 'doneNote' 'It can take a few minutes until the page is visible.'
$urlFile = [string](Get-PropSafe $msgs 'urlFile' 'published-url.txt')
[IO.File]::WriteAllText((Join-Path $Root $urlFile), $url + "`r`n", (New-Object Text.UTF8Encoding $true))
Start-Process $url
exit 0
