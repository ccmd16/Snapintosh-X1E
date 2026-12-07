[CmdletBinding()]
param([switch]$CheckOnly, [ValidateSet(217,219,220)][int]$CandidateRun=217)

$ErrorActionPreference = 'Stop'
$buildRoot = Split-Path -Parent $PSScriptRoot
$priorRun = $CandidateRun - 1
$priorDir = Join-Path $buildRoot "yoga-vhe-run$priorRun"
$candidateDir = Join-Path $buildRoot "yoga-vhe-run$CandidateRun"
$priorLoader = @{216='65bd3ec6a085fe2038b6544f70f3f17409ed736a2a23a48f20fe009e9e09a597'
                218='6771763f2d2c3750132f626afad2abf5aa89140272910b3eb28262d8bc43f4bb'
                219='27a4e3f19fc3ba14128821d0004f1799736373071f57e56364346342bbf8163d'}[$priorRun]
$priorMonitor = @{216='8d7d9c4249b28077b37d16ba45ac2c1471bb43991f6e586bf8b420df4aee9e74'
                 218='a0864459d1e45001374e28166013e09717708863f2440a5168488e3d815a0415'
                 219='74ae23dccd4aa3f4168f501ec4311e23718f0f3652464ad347ffb827dacf154e'}[$priorRun]
$previousSequence = @{217=143;219=145;220=146}[$CandidateRun]
$prior = Get-Content -LiteralPath (Join-Path $priorDir 'manifest.json') -Raw | ConvertFrom-Json
if ($prior.verification_run -cne "run$priorRun" -or $prior.loader_sha256 -cne $priorLoader -or
    $prior.monitor_sha256 -cne $priorMonitor) {
    throw "Unexpected run$priorRun baseline."
}

function Confirm-YogaUsb {
    $partition = Get-Partition -DriveLetter F
    if ($partition.DiskNumber -ne 1 -or $partition.PartitionNumber -ne 2 -or
        $partition.Size -ne 3GB -or $partition.Offset -ne 16MB -or $partition.IsBoot -or $partition.IsSystem) {
        throw 'F: is not the expected external boot partition.'
    }
    $disk = Get-Disk -Number 1
    if ($disk.BusType -ne 'USB' -or $disk.IsBoot -or $disk.IsSystem -or
        $disk.IsReadOnly -or $disk.LogicalSectorSize -ne 512 -or !$disk.UniqueId) {
        throw 'USB Disk 1 failed the identity checks.'
    }
    $log = Get-Partition -DiskNumber 1 -PartitionNumber 3
    if ($log.Offset -ne 3238002688L -or $log.Size -ne 256MB -or $log.DriveLetter -or
        $log.GptType -ne '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}') {
        throw 'Unexpected SNAPLOG partition.'
    }
    foreach ($directory in 'F:\Snapboot', 'F:\EFI', 'F:\EFI\q1n1') {
        $item = Get-Item -LiteralPath $directory -Force
        if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Unexpected directory $directory."
        }
    }
    return $disk.UniqueId
}

function Confirm-Payload([string]$Path, [long]$Bytes, [string]$Sha) {
    $item = Get-Item -LiteralPath $Path -Force
    if ($Sha -cnotmatch '^[0-9a-f]{64}$' -or $Bytes -le 0 -or $item.PSIsContainer -or
        ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $item.Length -ne $Bytes -or
        (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -ine $Sha) {
        throw "Unexpected size or SHA-256 at $Path."
    }
}

$identity = Confirm-YogaUsb
$monitorTarget = 'F:\Snapboot\xnuboot.bin'
$loaderTarget = 'F:\EFI\q1n1\snapboot-boot-yoga.efi'
Confirm-Payload $monitorTarget $prior.monitor_bytes $prior.monitor_sha256
Confirm-Payload $loaderTarget $prior.loader_bytes $prior.loader_sha256
if ($CheckOnly) {
    "PASS verified run$priorRun on external USB Disk 1 partition 2."
    return
}

$new = Get-Content -LiteralPath (Join-Path $candidateDir 'manifest.json') -Raw | ConvertFrom-Json
if ($new.verification_run -cne "run$CandidateRun" -or $new.guest_image_sha256 -cne $prior.guest_image_sha256 -or
    $new.guest_bytes -ne $prior.guest_bytes -or $new.guest_time_budget_seconds -ne $prior.guest_time_budget_seconds -or
    $new.monitor_sha256 -ceq $prior.monitor_sha256 -or $new.loader_sha256 -ceq $prior.loader_sha256 -or
    $new.a7xx_install.plugin_cdhash -cne $prior.a7xx_install.plugin_cdhash -or
    $new.a7xx_install.compiler_cdhash -cne $prior.a7xx_install.compiler_cdhash -or
    $new.a7xx_install.archive_bytes -ne 0 -or $new.a7xx_install.chunks -ne 0) {
    throw "The run$CandidateRun manifest does not match this diagnostic trial."
}

$files = @(
    @{ Name='xnuboot.bin'; Target=$monitorTarget; OldBytes=$prior.monitor_bytes; OldSha=$prior.monitor_sha256;
       Bytes=$new.monitor_bytes; Sha=$new.monitor_sha256 },
    @{ Name='snapboot-boot-yoga.efi'; Target=$loaderTarget; OldBytes=$prior.loader_bytes; OldSha=$prior.loader_sha256;
       Bytes=$new.loader_bytes; Sha=$new.loader_sha256 }
)
foreach ($file in $files) {
    $file.Source = Join-Path $candidateDir $file.Name
    Confirm-Payload $file.Source $file.Bytes $file.Sha
}

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
$backupDir = Join-Path $candidateDir "usb-backup-$stamp-run$priorRun"
[void](New-Item -ItemType Directory -Path $backupDir)
$nonce = [Guid]::NewGuid().ToString('N')
$activated = $false
try {
    foreach ($file in $files) {
        if ((Confirm-YogaUsb) -ne $identity) { throw 'USB changed before staging.' }
        Confirm-Payload $file.Target $file.OldBytes $file.OldSha
        $file.Backup = Join-Path $backupDir ($file.Name + '.bak-' + $file.OldSha.Substring(0, 8))
        [IO.File]::Copy($file.Target, $file.Backup, $false)
        Confirm-Payload $file.Backup $file.OldBytes $file.OldSha
        $file.Stage = $file.Target + ".run$CandidateRun-$nonce"
        [IO.File]::Copy($file.Source, $file.Stage, $false)
        Confirm-Payload $file.Stage $file.Bytes $file.Sha
    }
    foreach ($file in $files) {
        if ((Confirm-YogaUsb) -ne $identity) { throw 'USB changed before activation.' }
        Confirm-Payload $file.Target $file.OldBytes $file.OldSha
        $activated = $true
        [IO.File]::Move($file.Stage, $file.Target, $true)
    }
    if ((Confirm-YogaUsb) -ne $identity) { throw 'USB changed during verification.' }
    foreach ($file in $files) { Confirm-Payload $file.Target $file.Bytes $file.Sha }
} catch {
    $failure = $_
    if ($activated) {
        try {
            foreach ($file in $files) {
                if ((Confirm-YogaUsb) -ne $identity) { throw 'USB changed during rollback.' }
                [IO.File]::Copy($file.Backup, $file.Target, $true)
                Confirm-Payload $file.Target $file.OldBytes $file.OldSha
            }
        } catch { throw "Deployment and rollback failed. Backups are in $backupDir. $failure. $_" }
        throw "Deployment failed. Restored and verified both run$priorRun files. $failure"
    }
    throw
} finally {
    try {
        if ((Confirm-YogaUsb) -eq $identity) {
            foreach ($file in $files) { if ($file.Stage) { [IO.File]::Delete($file.Stage) } }
        }
    } catch { Write-Warning "Could not clean staging files. $($_.Exception.Message)" }
}

$receipt = @("Run=run$CandidateRun", 'Disk=1 USB partition 2', 'Hardware=NOT RUN', "PreviousLogSequence=$previousSequence")
foreach ($file in $files) {
    $receipt += @("Target=$($file.Target)", "Bytes=$($file.Bytes)", "SHA256=$($file.Sha)",
                  "Backup=$($file.Backup)", "BackupSHA256=$($file.OldSha)")
}
$receiptPath = Join-Path $backupDir 'deployment.txt'
[IO.File]::WriteAllLines($receiptPath, [string[]]$receipt, [Text.UTF8Encoding]::new($false))
$receipt
"Receipt=$receiptPath"
