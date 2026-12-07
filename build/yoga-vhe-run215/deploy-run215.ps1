[CmdletBinding()]
param([switch]$CheckOnly, [ValidateSet(215,216,218,221)][int]$CandidateRun=215)

$ErrorActionPreference='Stop'
$buildRoot=Split-Path -Parent $PSScriptRoot
$priorRun=$CandidateRun-1
$priorDir=Join-Path $buildRoot "yoga-vhe-run$priorRun"
$candidateDir=Join-Path $buildRoot "yoga-vhe-run$CandidateRun"
$priorLoader=@{214='771cd8245f0fcb95deb80f97a7f2c0c3cf94fd60f0779efdc8cf154b74a6193b'
               215='84eedaa3600bf20b413bad8bd92bc46464732f0bd2e122eb20cd61b5e3bb3553'
               217='c129990255cf8842971a4f8406eb5d654e2b708d56c5eb6f8d0ba28669d948db'
               220='1427e1c6a0b46fd4a593504e46693707f17077a240d34b679d6f872dcfa0ddd5'}
$priorMonitor=if ($priorRun -eq 220) {'c9cf3c15507c5561b95f18670d00d248c4fe8cfd8d033abc8308afc9612abb17'}
              elseif ($priorRun -eq 217) {'a0864459d1e45001374e28166013e09717708863f2440a5168488e3d815a0415'}
              else {'8d7d9c4249b28077b37d16ba45ac2c1471bb43991f6e586bf8b420df4aee9e74'}
$previousSequence=@{215=141;216=142;218=144;221=147}[$CandidateRun]
$prior=Get-Content -LiteralPath (Join-Path $priorDir 'manifest.json') -Raw | ConvertFrom-Json
if ($prior.verification_run -ne "run$priorRun" -or
    $prior.monitor_sha256 -ne $priorMonitor -or
    $prior.loader_sha256 -ne $priorLoader[$priorRun]) {
    throw "Unexpected run$priorRun pins."
}

function Confirm-YogaUsb {
    $esp=Get-Partition -DriveLetter F
    if ($esp.DiskNumber -ne 1 -or $esp.PartitionNumber -ne 2 -or $esp.Size -ne 3GB -or $esp.IsBoot -or $esp.IsSystem) {
        throw 'F: is not the designated USB boot partition.'
    }
    $disk=Get-Disk -Number 1
    if ($disk.BusType -ne 'USB' -or $disk.IsBoot -or $disk.IsSystem -or $disk.IsReadOnly -or $disk.LogicalSectorSize -ne 512) {
        throw 'The designated USB did not pass the identity checks.'
    }
    $log=Get-Partition -DiskNumber 1 -PartitionNumber 3
    if ($log.Offset -ne 3238002688L -or $log.Size -ne 256MB -or $log.DriveLetter -or
        $log.GptType -ne '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}') {
        throw 'Unexpected SNAPLOG partition geometry.'
    }
    return $disk.UniqueId
}

function Get-PlainItem($path) {
    $item=Get-Item -LiteralPath $path -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Reparse point at $path" }
    return $item
}

function Confirm-File($path,$size,$digest) {
    $file=Get-PlainItem $path
    if ($file.PSIsContainer -or $file.Length -ne $size -or (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $digest) {
        throw "Size or SHA-256 mismatch at $path"
    }
}

$identity=Confirm-YogaUsb
foreach ($path in @('F:\Snapboot','F:\EFI','F:\EFI\q1n1')) {
    if (!(Get-PlainItem $path).PSIsContainer) { throw "Expected a directory at $path" }
}
$monitor='F:\Snapboot\xnuboot.bin'
$target='F:\EFI\q1n1\snapboot-boot-yoga.efi'
Confirm-File $monitor $prior.monitor_bytes $prior.monitor_sha256
Confirm-File $target $prior.loader_bytes $prior.loader_sha256
if ($CheckOnly) {
    "PASS external USB Disk 1 partition 2 holds verified run$priorRun pair."
    exit 0
}

$new=Get-Content -LiteralPath (Join-Path $candidateDir 'manifest.json') -Raw | ConvertFrom-Json
if ($new.verification_run -ne "run$CandidateRun" -or $new.monitor_bytes -ne $prior.monitor_bytes -or
    $new.monitor_sha256 -ne $prior.monitor_sha256 -or $new.guest_image_sha256 -ne $prior.guest_image_sha256 -or
    $new.a7xx_install.actions_run -ne 46830430775) {
    throw 'The candidate manifest does not match the authorized compiler comparison.'
}
if ($CandidateRun -eq 215 -and $new.a7xx_install.previous_plugin_cdhash -ne $prior.a7xx_install.plugin_cdhash) {
    throw 'Unexpected predecessor for run215 upgrade.'
}
if ($CandidateRun -in 216,218,221 -and ($new.a7xx_install.plugin_cdhash -ne $prior.a7xx_install.plugin_cdhash -or
    $new.a7xx_install.compiler_cdhash -ne $prior.a7xx_install.compiler_cdhash -or
    $new.guest_bytes -ne $prior.guest_bytes -or $new.guest_time_budget_seconds -ne $prior.guest_time_budget_seconds -or
    $new.a7xx_install.archive_bytes -ne 0 -or $new.a7xx_install.chunks -ne 0)) {
    throw "run$CandidateRun must observe the installed pair and preserve the previous guest settings."
}
if ($CandidateRun -eq 221 -and ($new.display_probe.actions_run -ne 46879943057 -or
    $new.display_probe.sha256 -cne '055f8c86267c4d0f814d381e289534b0ee960abcb63962b94fb209113b54eb00' -or
    $new.display_probe.cdhash -cne 'c0f4f0dae6341b884b7b71620649ee6984b7b3a0')) {
    throw 'The run221 probe does not match the qualified artifact.'
}
$source=Join-Path $candidateDir 'snapboot-boot-yoga.efi'
Confirm-File $source $new.loader_bytes $new.loader_sha256

$stamp=Get-Date -Format 'yyyyMMdd-HHmmss-fff'
$backupDir=Join-Path $candidateDir "usb-backup-$stamp-run$priorRun"
[void](New-Item -ItemType Directory -Path $backupDir)
$saved=Join-Path $backupDir ('snapboot-boot-yoga.efi.bak-' + $prior.loader_sha256.Substring(0,8))
[IO.File]::Copy($target,$saved,$false)
Confirm-File $saved $prior.loader_bytes $prior.loader_sha256
$savedMonitor=Join-Path $backupDir ('xnuboot.bin.bak-' + $prior.monitor_sha256.Substring(0,8))
[IO.File]::Copy($monitor,$savedMonitor,$false)
Confirm-File $savedMonitor $prior.monitor_bytes $prior.monitor_sha256

$stage="$target.run$CandidateRun-$([Guid]::NewGuid().ToString('N'))"
$moved=$false
try {
    if ((Confirm-YogaUsb) -ne $identity) { throw 'USB changed before staging.' }
    [IO.File]::Copy($source,$stage,$false)
    Confirm-File $stage $new.loader_bytes $new.loader_sha256
    if ((Confirm-YogaUsb) -ne $identity) { throw 'USB changed before activation.' }
    Confirm-File $target $prior.loader_bytes $prior.loader_sha256
    [IO.File]::Move($stage,$target,$true)
    $moved=$true
    Confirm-File $target $new.loader_bytes $new.loader_sha256
    Confirm-File $monitor $new.monitor_bytes $new.monitor_sha256
} catch {
    $failure=$_
    if ($moved) {
        try {
            if ((Confirm-YogaUsb) -ne $identity) { throw 'USB identity changed.' }
            [IO.File]::Copy($saved,$target,$true)
            Confirm-File $target $prior.loader_bytes $prior.loader_sha256
        } catch { throw "Failed deployment and restoration. Backups are at $backupDir. $failure. $_" }
        throw "Failed deployment. Restored and verified run$priorRun. $failure"
    }
    throw
} finally {
    try {
        if ((Confirm-YogaUsb) -eq $identity) { [IO.File]::Delete($stage) }
    } catch { Write-Warning "Unable to clean staging file $stage. $($_.Exception.Message)" }
}

$receipt=@(
    "Run=run$CandidateRun"
    'Disk=1 USB partition 2'
    'Hardware=NOT RUN'
    "PreviousLogSequence=$previousSequence"
    "Target=$target"
    "Bytes=$($new.loader_bytes)"
    "SHA256=$($new.loader_sha256)"
    "Backup=$saved"
    "BackupSHA256=$($prior.loader_sha256)"
    "VerifiedMonitor=$monitor"
    "MonitorSHA256=$($new.monitor_sha256)"
    "MonitorBackup=$savedMonitor"
    "CandidatePluginCDHash=$($new.a7xx_install.plugin_cdhash)"
    "CandidateCompilerCDHash=$($new.a7xx_install.compiler_cdhash)"
    "ActionsRun=$($new.a7xx_install.actions_run)"
)
if ($CandidateRun -eq 221) {
    $receipt += @(
        "DisplayProbeActionsRun=$($new.display_probe.actions_run)"
        "DisplayProbeSHA256=$($new.display_probe.sha256)"
        "DisplayProbeCDHash=$($new.display_probe.cdhash)"
    )
}
$receiptPath=Join-Path $backupDir 'deployment.txt'
[IO.File]::WriteAllLines($receiptPath,[string[]]$receipt,[Text.UTF8Encoding]::new($false))
$receipt
"Receipt=$receiptPath"
