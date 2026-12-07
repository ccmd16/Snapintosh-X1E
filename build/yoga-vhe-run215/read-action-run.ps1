[CmdletBinding()]
param([ValidatePattern('^[0-9a-f]{40}$')][string]$Commit, [switch]$Download)
$ErrorActionPreference='Stop'
$env:GIT_TERMINAL_PROMPT='0'
$env:GCM_INTERACTIVE='Never'
$repo=Join-Path $PSScriptRoot 'actions-work'
if (!$Commit) { $Commit=(git -C $repo rev-parse HEAD) }
if ($LASTEXITCODE -or $Commit -notmatch '^[0-9a-f]{40}$') { throw 'Missing Actions commit.' }
$authSpec="protocol=https`nhost=github.com`npath=ccmd16/macos-driver-for-xelite.git`n`n"
$credential=$authSpec | git -C $repo credential fill 2>$null
if ($LASTEXITCODE) { throw 'GitHub credential helper failed for the private driver repository.' }
$secretLine=@($credential | Where-Object { $_.StartsWith('password=') })
if ($secretLine.Count -ne 1) { throw 'GitHub credential helper did not return an API credential.' }
$apiToken=ConvertTo-SecureString -AsPlainText -Force $secretLine[0].Substring(9)
Clear-Variable credential, secretLine
$api='https://api.github.com/repos/ccmd16/macos-driver-for-xelite'
$headers=@{Accept='application/vnd.github+json'; 'X-GitHub-Api-Version'='2022-11-28'}
$result=Invoke-RestMethod -Uri "$api/actions/runs?head_sha=$Commit&event=push&per_page=20" -Headers $headers -Authentication Bearer -Token $apiToken
$runs=@($result.workflow_runs | Where-Object { $_.path -eq '.github/workflows/run215-compiler.yml' -and $_.head_sha -eq $Commit })
if ($runs.Count -eq 0) { 'Actions has not indexed the pushed commit yet.'; exit 0 }
if ($runs.Count -ne 1) { throw 'Ambiguous Actions run for the pinned commit.' }
$run=$runs[0] | Select-Object id,head_sha,html_url,status,conclusion,run_started_at,updated_at
$run | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $PSScriptRoot 'ci-run.json') -Encoding utf8
$run | ConvertTo-Json
if (!$Download) { exit 0 }
if ($run.status -ne 'completed' -or $run.conclusion -ne 'success') { throw 'Actions has not passed.' }
$listed=Invoke-RestMethod -Uri "$api/actions/runs/$($run.id)/artifacts?per_page=20" -Headers $headers -Authentication Bearer -Token $apiToken
$items=@($listed.artifacts | Where-Object { $_.name -eq 'AdrenoMetal-a7xx-global-gep' -and !$_.expired })
if ($items.Count -ne 1) { throw 'Expected one live signed artifact.' }
$artifact=$items[0]
if ($artifact.digest -notmatch '^sha256:[0-9a-f]{64}$' -or
    $artifact.size_in_bytes -lt 1024 -or $artifact.size_in_bytes -gt 128MB) {
    throw 'Unexpected signed artifact metadata.'
}
$zipPath=Join-Path $PSScriptRoot "actions-$($artifact.id).zip"
if (!(Test-Path -LiteralPath $zipPath)) {
    $staged="$zipPath.partial"
    Invoke-WebRequest -Uri "$api/actions/artifacts/$($artifact.id)/zip" -Headers $headers `
        -Authentication Bearer -Token $apiToken -TimeoutSec 120 -OutFile $staged
    if ((Get-FileHash -LiteralPath $staged -Algorithm SHA256).Hash -ne $artifact.digest.Substring(7)) {
        throw 'Downloaded Actions ZIP does not match the recorded digest.'
    }
    [IO.File]::Move($staged, $zipPath)
}
if ((Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash -ne $artifact.digest.Substring(7)) {
    throw 'Local Actions ZIP does not match the recorded digest.'
}
$zip=[IO.Compression.ZipFile]::OpenRead($zipPath)
try {
    $expected=@('actions-artifact.json', 'AdrenoMetal-a7xx-global-gep.tar.gz', 'compiler-api.txt')
    if ($zip.Entries.Count -ne $expected.Count) { throw 'Unexpected files in the Actions artifact.' }
    foreach ($filename in $expected) {
        $entry=$zip.GetEntry($filename)
        if (!$entry -or $entry.Length -le 0 -or $entry.Length -gt 128MB) { throw "Invalid ZIP member $filename" }
        $dest=Join-Path $PSScriptRoot $filename
        if (!(Test-Path -LiteralPath $dest)) {
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $dest)
        }
    }
} finally { $zip.Dispose() }
$metadata=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'actions-artifact.json') -Raw | ConvertFrom-Json
$archive=Get-Item -LiteralPath (Join-Path $PSScriptRoot 'AdrenoMetal-a7xx-global-gep.tar.gz')
if ($metadata.run_id -ne $run.id -or $metadata.commit_sha -ne $Commit -or $metadata.archive_bytes -ne $archive.Length -or
    (Get-FileHash -LiteralPath $archive.FullName -Algorithm SHA256).Hash -ne $metadata.archive_sha256) {
    throw 'Signed bundle provenance did not verify.'
}
$artifact | Select-Object id,digest,size_in_bytes,name | ConvertTo-Json |
    Set-Content -LiteralPath (Join-Path $PSScriptRoot 'artifact-download.json') -Encoding utf8
$metadata | ConvertTo-Json
