$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$here=Join-Path $env:USERPROFILE 'Documents\工程机\Snapintosh-X1E\build\yoga-vhe-run229'
$manifest=Get-Content -LiteralPath (Join-Path $here 'manifest.json') -Raw | ConvertFrom-Json
$expectedMonitor='236780C71153FFC2F14C8982ED42211524D452875EB1C06311FC1F781EFB1DD3'
$expectedLoader='2B8E41FD1A3D14B91F5EEA65F9AFDC7A16994122519281F5722768B1B2B0DD61'
if ($manifest.verification_run -ne 'run229' -or $manifest.monitor_sha256 -ne $expectedMonitor -or
    $manifest.loader_sha256 -ne $expectedLoader -or $manifest.single_user_probe.boot_args -ne '-s snapdiag=229') {
    throw 'The run229 build manifest does not match the offline-verified pair.'
}

$p=Get-Partition -DriveLetter F
$d=Get-Disk -Number $p.DiskNumber
$v=Get-Volume -DriveLetter F
if ($d.Number -ne 1 -or $d.BusType -ne 'USB' -or $d.IsBoot -or $d.IsSystem -or $p.PartitionNumber -ne 2 -or
    $p.Size -ne 3GB -or $v.FileSystem -ne 'FAT32') { throw 'The expected external EFI partition is not F.' }
$l=Get-Partition -DiskNumber 1 -PartitionNumber 3
if ($l.Guid -ne '{0114761e-34bd-4987-b628-dfa77ce94e86}' -or $l.Offset -ne 3238002688 -or $l.Size -ne 256MB) {
    throw 'External log partition differs from the verified Yoga disk.'
}
$startup=Get-Content -LiteralPath 'F:\startup.nsh' -Raw
if ($startup -notmatch 'slbounce-always\.efi' -or $startup -notmatch 'snapboot-boot-yoga\.efi') {
    throw 'The external startup chain has changed.'
}
function Hash([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }
function Stage([string]$Source,[string]$Destination) {
    $inputFile=[IO.File]::OpenRead($Source)
    try {
        $newFile=[IO.FileStream]::new($Destination,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try { $inputFile.CopyTo($newFile); $newFile.Flush($true) } finally { $newFile.Dispose() }
    } finally { $inputFile.Dispose() }
}

$moment=Get-Date -Format 'yyyyMMdd-HHmmss-fff'
$backupDir=Join-Path $here ('usb-backup-'+$moment)
$files=@(
    [pscustomobject]@{name='xnuboot.bin';target='F:\Snapboot\xnuboot.bin';bytes=513696;sha256=$expectedMonitor;
        previous='9669F9039AB295CD3D426F17E7D72F78C5BABE52D8039FD31B911EFAA9F15F28';staged='';backup=''},
    [pscustomobject]@{name='snapboot-boot-yoga.efi';target='F:\EFI\q1n1\snapboot-boot-yoga.efi';bytes=302592;sha256=$expectedLoader;
        previous='5DD3075D741DD918AB675E0D406C7F7FC4634D82B790BDDBEDD683B8448FC878';staged='';backup=''}
)
foreach($file in $files) {
    $source=Join-Path $here $file.name
    if ((Hash $source) -ne $file.sha256 -or (Get-Item -LiteralPath $source).Length -ne $file.bytes -or
        (Hash $file.target) -ne $file.previous) { throw ('Unexpected old or new file '+$file.name) }
}

Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
public static class YogaRun229File {
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool MoveFileEx(string existing, string target, int flags);
}
'@
function Install([string]$Stage,[string]$Target) {
    if (-not [YogaRun229File]::MoveFileEx($Stage,$Target,9)) {
        throw [ComponentModel.Win32Exception]::new([Runtime.InteropServices.Marshal]::GetLastWin32Error())
    }
}

[void][IO.Directory]::CreateDirectory($backupDir)
$installed=@()
$cleanup=@()
try {
    foreach ($file in $files) {
        $file.backup=Join-Path $backupDir $file.name
        Stage $file.target $file.backup
        if ((Hash $file.backup) -ne $file.previous) { throw ('Backup verification failed '+$file.name) }
        $file.staged=$file.target+'.run229-'+$moment+'.new'
        $cleanup+=$file.staged
        Stage (Join-Path $here $file.name) $file.staged
        if ((Hash $file.staged) -ne $file.sha256) { throw ('Staging verification failed '+$file.name) }
    }
    foreach ($file in $files) {
        if ((Hash $file.target) -ne $file.previous) { throw ('The previous file changed '+$file.name) }
        Install $file.staged $file.target
        $installed+=$file
        if ((Hash $file.target) -ne $file.sha256) { throw ('Readback verification failed '+$file.name) }
    }
} catch {
    $failure=$_
    for ($i=$installed.Count-1; $i -ge 0; $i--) {
        $file=$installed[$i]
        $restore=$file.target+'.run229-'+$moment+'.restore'
        $cleanup+=$restore
        Stage $file.backup $restore
        if ((Hash $restore) -ne $file.previous) { throw ('Backup verification during rollback failed '+$file.name) }
        Install $restore $file.target
        if ((Hash $file.target) -ne $file.previous) { throw ('Rollback readback failed '+$file.name) }
    }
    throw $failure
} finally {
    foreach ($path in $cleanup) {
        if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path }
    }
}
$receipt=[pscustomobject]@{
    scenario='run229'; disk=$d.Number; partition=$p.PartitionNumber; installed_at=(Get-Date -Format o);
    previous_snaplog_seq=159; watchdog_seconds=$manifest.guest_time_budget_seconds;
    verified_readback=$true; artifacts=$files | Select-Object name,target,bytes,sha256,previous,backup
}
$json=$receipt | ConvertTo-Json -Depth 4
[IO.File]::WriteAllText((Join-Path $here 'usb-deployment.json'),$json,[Text.UTF8Encoding]::new($false))
'PASS both run229 files read back'
$json
