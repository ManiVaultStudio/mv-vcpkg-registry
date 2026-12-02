<#
.SYNOPSIS
    Sync a port from microsoft/vcpkg into this registry and apply a local patch.

.DESCRIPTION
    1. Fetches ports/<Port> from the upstream vcpkg repo at a given commit (shallow, no full clone).
    2. Applies tools/<Port>-linkage.patch (fails loudly if it no longer applies).
    3. Sets "port-version" to (upstream port-version + 1), or higher if the registry
       already has a newer port-version for the same upstream version.
    4. Replaces ports/<Port> in the registry, unless nothing changed.
    5. Prints the follow-up commands (x-add-version, commit).

.EXAMPLE
    ./tools/sync-port.ps1 -UpstreamCommit 9eec002df1cd109f8f104cd966a763daf9751489 -Port hdf5
    ./tools/sync-hdf5.ps1 -UpstreamCommit <sha> -Port <portname> -CheckOnly    # exit code 2 if the registry copy is out of date
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$UpstreamCommit,
    [Parameter(Mandatory)][string]$Port,
    [string]$UpstreamRepo = 'https://github.com/microsoft/vcpkg.git',
    [switch]$CheckOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RegistryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$PatchFile = Join-Path -Path (Resolve-Path -Path (Join-Path $PSScriptRoot '..')).Path -ChildPath "ports\$Port\$Port-modify.patch"
Write-Host "patch file is $PatchFile"

if (-not (Get-Command git -ErrorAction SilentlyContinue)) { throw 'git was not found on PATH.' }

$RegistryPort = Join-Path $RegistryRoot "ports/$Port"

function Invoke-Git {
    & git @args
    if ($LASTEXITCODE -ne 0) { throw "git $($args -join ' ') failed with exit code $LASTEXITCODE" }
}

function Read-PortVersion([string]$ManifestPath) {
    $json = Get-Content $ManifestPath -Raw | ConvertFrom-Json
    foreach ($key in 'version', 'version-semver', 'version-date', 'version-string') {
        if ($json.PSObject.Properties.Name -contains $key) {
            $pv = 0
            if ($json.PSObject.Properties.Name -contains 'port-version') { $pv = [int]$json.'port-version' }
            return [pscustomobject]@{ Scheme = $key; Version = [string]$json.$key; PortVersion = $pv }
        }
    }
    throw "No version field found in $ManifestPath"
}

function Set-PortVersion([string]$ManifestPath, [int]$Number) {
    $text = [IO.File]::ReadAllText($ManifestPath)
    if ($text -match '"port-version"\s*:\s*\d+') {
        $new = [regex]::Replace($text, '"port-version"\s*:\s*\d+', "`"port-version`": $Number")
    }
    else {
        # Insert directly after the version line, keeping the rest of the file untouched.
        $pattern = '(?m)^(\s*)("version(?:-semver|-date|-string)?"\s*:\s*"[^"]*",?)[ \t]*$'
        $repl    = '${1}${2}' + "`n" + '${1}"port-version": ' + $Number + ','
        $new     = ([regex]::new($pattern)).Replace($text, $repl, 1)
    }
    if ($new -eq $text -and $text -notmatch "`"port-version`"\s*:\s*$Number\b") {
        throw "Could not set port-version in $ManifestPath"
    }
    [IO.File]::WriteAllText($ManifestPath, $new, (New-Object Text.UTF8Encoding $false))
}

function Get-TreeHash([string]$Root) {
    $Root = (Resolve-Path $Root).Path
    $result = @{}
    Get-ChildItem $Root -Recurse -File | ForEach-Object {
        $rel = $_.FullName.Substring($Root.Length).TrimStart('\', '/').Replace('\', '/')
        $result[$rel] = (Get-FileHash $_.FullName -Algorithm SHA256).Hash
    }
    return $result
}

function Test-TreesEqual([string]$A, [string]$B) {
    if (-not (Test-Path $A) -or -not (Test-Path $B)) { return $false }
    $ha = Get-TreeHash $A
    $hb = Get-TreeHash $B
    if ($ha.Count -ne $hb.Count) { return $false }
    foreach ($k in $ha.Keys) {
        if (-not $hb.ContainsKey($k) -or $hb[$k] -ne $ha[$k]) { return $false }
    }
    return $true
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("sync-$Port-" + [guid]::NewGuid().ToString('N'))
$gitDir = Join-Path $tmp 'repo'
$stage  = Join-Path $tmp 'stage'
New-Item -ItemType Directory -Path $gitDir, $stage | Out-Null

try {
    # 1. Fetch only the requested commit, without blobs, then check out just ports/<Port>.
    Write-Host "Fetching $UpstreamRepo @ $UpstreamCommit ..."
    Invoke-Git -C $gitDir init -q
    Invoke-Git -C $gitDir config core.autocrlf false
    Invoke-Git -C $gitDir remote add origin $UpstreamRepo
    Invoke-Git -C $gitDir fetch -q --depth 1 --filter=blob:none origin $UpstreamCommit
    Invoke-Git --git-dir="$gitDir/.git" --work-tree=$stage checkout -q FETCH_HEAD -- "ports/$Port"

    $stagePort = Join-Path $stage "ports/$Port"
    if (-not (Test-Path $stagePort)) { throw "ports/$Port not found at commit $UpstreamCommit" }

    # 2. Apply the local patch. It is expected in the usual `git diff` layout of a vcpkg checkout
    #    (a/ports/<Port>/portfile.cmake), so it is applied from the staging root.
    Write-Host "Applying $(Split-Path $PatchFile -Leaf) ..."
    Invoke-Git -C $stage apply --allow-empty --check $PatchFile
    Invoke-Git -C $stage apply --allow-empty $PatchFile

    # 3. Work out the port-version.
    $manifest = Join-Path $stagePort 'vcpkg.json'
    $upstream = Read-PortVersion $manifest
    $current  = $null
    $currentManifest = Join-Path $RegistryPort 'vcpkg.json'
    if (Test-Path $currentManifest) { $current = Read-PortVersion $currentManifest }

    $portVersion = $upstream.PortVersion + 1
    Set-PortVersion $manifest $portVersion

    $upToDate = Test-TreesEqual $stagePort $RegistryPort
    if (-not $upToDate -and $current -and $current.Version -eq $upstream.Version -and $current.PortVersion -ge $portVersion) {
        $portVersion = $current.PortVersion + 1
        Set-PortVersion $manifest $portVersion
    }

    if ($upToDate) {
        Write-Host "ports/$Port is already up to date ($($upstream.Version), port-version $portVersion)."
        return
    }

    $summary = "$Port $($upstream.Version) port-version $portVersion (upstream vcpkg $UpstreamCommit)"
    if ($CheckOnly) {
        Write-Warning "ports/$Port is out of date: would become $summary"
        exit 2
    }

    # 4. Replace the registry copy.
    # Keep the patch file in the registry copy, so that it can be re-applied if the port is updated again.
    Copy-Item $PatchFile (Join-Path $stagePort (Split-Path $PatchFile -Leaf)) -Force
    if (Test-Path $RegistryPort) { Remove-Item $RegistryPort -Recurse -Force }
    New-Item -ItemType Directory -Path (Split-Path $RegistryPort) -Force | Out-Null


    Copy-Item $stagePort $RegistryPort -Recurse

    Write-Host "Updated ports/$Port -> $summary"
    Write-Host ''
    Write-Host 'Next steps (x-add-version reads the committed port tree):'
    Write-Host "  git add ports/$Port"
    Write-Host "  git commit -m `"$Port : sync to $summary`""
    Write-Host "  vcpkg --x-builtin-ports-root=./ports --x-builtin-registry-versions-dir=./versions x-add-version --all --verbose --overwrite-version"
    Write-Host '  git add versions'
    Write-Host '  git commit --amend --no-edit'
}
finally {
    if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}