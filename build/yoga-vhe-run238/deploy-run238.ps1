$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$here=Join-Path $env:USERPROFILE 'Documents\工程机\Snapintosh-X1E\build\yoga-vhe-run238'
$old=Get-Content -LiteralPath (Join-Path $here '..\yoga-vhe-run237\manifest.json') -Raw | ConvertFrom-Json
$new=Get-Content -LiteralPath (Join-Path $here 'manifest.json') -Raw | ConvertFrom-Json
if ($old.verification_run -ne 'run237' -or $new.verification_run -ne 'run238') { throw 'Unexpected build pair.' }
if ($new.full_console.archive -ne 'YOGACON1') { throw 'Missing full-console feature pin.' }

$p=Get-Partition -DriveLetter F
$d=Get-Disk -Number $p.DiskNumber
$v=Get-Volume -DriveLetter F
if ($p.DiskNumber -ne 1 -or $p.PartitionNumber -ne 2 -or $p.Guid -ne '{e300ac96-0da1-4d83-a027-8d00832e892d}' -or $p.Size -ne 3GB -or $d.BusType -ne 'USB' -or
    $d.IsBoot -or $d.IsSystem -or $d.LogicalSectorSize -ne 512 -or $v.FileSystem -ne 'FAT32') {
    throw 'F: is not the designated Yoga USB EFI partition.'
}
$log=Get-Partition -DiskNumber 1 -PartitionNumber 3
if ($log.Guid -ne '{0114761e-34bd-4987-b628-dfa77ce94e86}' -or $log.Offset -ne 3238002688 -or $log.Size -ne 256MB) {
    throw 'Unexpected dedicated SNAPLOG partition.'
}
$startup=Get-Content -LiteralPath 'F:\startup.nsh' -Raw
if ($startup -notmatch 'slbounce-always\.efi' -or $startup -notmatch 'snapboot-boot-yoga\.efi') {
    throw 'Unexpected USB startup chain.'
}

function Hash-File([string]$Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}
function Copy-Flushed([string]$Source,[string]$Target) {
    $inputStream=[IO.File]::OpenRead($Source)
    try {
        $outputStream=[IO.FileStream]::new($Target,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try { $inputStream.CopyTo($outputStream); $outputStream.Flush($true) }
        finally { $outputStream.Dispose() }
    } finally { $inputStream.Dispose() }
}
Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
public static class YogaRun238File {
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool MoveFileEx(string existing, string target, int flags);
}
'@
function Move-Flushed([string]$From,[string]$To) {
    if (-not [YogaRun238File]::MoveFileEx($From,$To,9)) {
        throw [ComponentModel.Win32Exception]::new([Runtime.InteropServices.Marshal]::GetLastWin32Error())
    }
}

$stamp=Get-Date -Format 'yyyyMMdd-HHmmss-fff'
$backupDir=Join-Path $here ('usb-backup-'+$stamp+'-run237')
$entries=@(
    [pscustomobject]@{Name='xnuboot.bin'; Target='F:\Snapboot\xnuboot.bin'; Before=$old.monitor_sha256; After=$new.monitor_sha256},
    [pscustomobject]@{Name='snapboot-boot-yoga.efi'; Target='F:\EFI\q1n1\snapboot-boot-yoga.efi'; Before=$old.loader_sha256; After=$new.loader_sha256}
)
foreach ($file in $entries) {
    if ((Hash-File (Join-Path $here $file.Name)) -ne $file.After -or (Hash-File $file.Target) -ne $file.Before) {
        throw "Unexpected source or installed hash for $($file.Name)."
    }
}
$verify=$entries
$entries=@($entries | Where-Object { $_.Before -ne $_.After })
if ($entries.Count -ne 1 -or $entries[0].Name -ne 'snapboot-boot-yoga.efi') { throw 'This deployment expects an EFI-only update.' }
[void][IO.Directory]::CreateDirectory($backupDir)
$applied=[Collections.Generic.List[object]]::new()
$stages=[Collections.Generic.List[string]]::new()
try {
    foreach ($file in $entries) {
        $backup=Join-Path $backupDir $file.Name
        $stage=$file.Target+'.run238-'+$stamp+'.new'
        $stages.Add($stage)
        Copy-Flushed $file.Target $backup
        Copy-Flushed (Join-Path $here $file.Name) $stage
        if ((Hash-File $backup) -ne $file.Before -or (Hash-File $stage) -ne $file.After) {
            throw "Backup or staging readback differs for $($file.Name)."
        }
    }
    foreach ($file in $entries) {
        if ((Hash-File $file.Target) -ne $file.Before) { throw "Target changed during staging: $($file.Name)." }
        Move-Flushed ($file.Target+'.run238-'+$stamp+'.new') $file.Target
        $applied.Add($file)
    }
    foreach ($file in $verify) {
        if ((Hash-File $file.Target) -ne $file.After) { throw "Installed readback differs for $($file.Name)." }
    }
} catch {
    $failure=$_
    foreach ($file in $applied) {
        $restore=$file.Target+'.run237-'+$stamp+'.restore'
        $stages.Add($restore)
        Copy-Flushed (Join-Path $backupDir $file.Name) $restore
        Move-Flushed $restore $file.Target
        if ((Hash-File $file.Target) -ne $file.Before) { throw "Rollback verification failed for $($file.Name)." }
    }
    throw $failure
} finally {
    foreach ($stage in $stages) {
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage }
    }
}
$receipt=[pscustomobject]@{
    scenario='run238'; usb_disk=1; partition=2; installed_at=(Get-Date -Format o);
    verified_readback=$true; original_backup=$backupDir; files=$verify; changed_files=@($entries.Name)
}
$json=$receipt | ConvertTo-Json -Depth 5 -Compress
[IO.File]::WriteAllText((Join-Path $here 'usb-deployment.json'),$json,[Text.UTF8Encoding]::new($false))
Write-Output 'PASS run238 external EFI and monitor readback'
Write-Output $json
