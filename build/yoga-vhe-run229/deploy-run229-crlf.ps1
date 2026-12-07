$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$here=Join-Path $env:USERPROFILE 'Documents\工程机\Snapintosh-X1E\build\yoga-vhe-run229'
$oldHash='2B8E41FD1A3D14B91F5EEA65F9AFDC7A16994122519281F5722768B1B2B0DD61'
$probeHash='8E4A5A36B58972BF1C8F0DDB1959D11FEA094F8071350C5B5694D157C426C486'
$target='F:\EFI\q1n1\snapboot-boot-yoga.efi'
$source=Join-Path $here 'snapboot-boot-yoga.efi'

function Hash([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }

$p=Get-Partition -DriveLetter F
$d=Get-Disk -Number $p.DiskNumber
$v=Get-Volume -DriveLetter F
if ($d.Number -ne 1 -or $d.BusType -ne 'USB' -or $d.IsBoot -or $d.IsSystem -or $p.PartitionNumber -ne 2 -or $v.FileSystem -ne 'FAT32') {
    throw 'The expected external EFI partition is not F.'
}
$log=Get-Partition -DiskNumber $d.Number -PartitionNumber 3
if ($log.Guid -ne '{0114761e-34bd-4987-b628-dfa77ce94e86}' -or $log.Offset -ne 3238002688 -or $log.Size -ne 268435456) {
    throw 'Dedicated SNAPLOG partition does not match the Yoga disk manifest.'
}
if ((Hash $target) -ne $oldHash -or (Hash $source) -ne $probeHash -or (Get-Item -LiteralPath $source).Length -ne 302592) {
    throw 'EFI hashes do not match the verified build and first-run229 backup manifest.'
}
if ((Hash 'F:\Snapboot\xnuboot.bin') -ne '236780C71153FFC2F14C8982ED42211524D452875EB1C06311FC1F781EFB1DD3') {
    throw 'Installed run229 monitor pin does not match the new EFI.'
}
$startup=Get-Content -LiteralPath 'F:\startup.nsh' -Raw
if ($startup -notmatch 'slbounce-always\.efi' -or $startup -notmatch 'snapboot-boot-yoga\.efi') {
    throw 'The expected external startup chain is different.'
}
$moment=Get-Date -Format 'yyyyMMdd-HHmmss-fff'
$backupDir=Join-Path $here ('usb-backup-'+$moment+'-first-run229')
[void][IO.Directory]::CreateDirectory($backupDir)
$backup=Join-Path $backupDir 'snapboot-boot-yoga.efi'
[IO.File]::Copy($target,$backup)
if ((Hash $backup) -ne $oldHash) { throw 'first run229 EFI EFI backup verification failed.' }

Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
public static class YogaComProbeFile {
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool MoveFileEx(string existing, string target, int flags);
}
'@
$staged=$target+'.com-probe-'+$moment+'.new'
try {
    $stream=[IO.FileStream]::new($staged,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try {
        $bytes=[IO.File]::ReadAllBytes($source)
        $stream.Write($bytes,0,$bytes.Length)
        $stream.Flush($true)
    } finally { $stream.Dispose() }
    if ((Hash $staged) -ne $probeHash -or (Hash $target) -ne $oldHash) { throw 'EFI staging verification failed.' }
    if (-not [YogaComProbeFile]::MoveFileEx($staged,$target,9)) {
        throw [ComponentModel.Win32Exception]::new([Runtime.InteropServices.Marshal]::GetLastWin32Error())
    }
    if ((Hash $target) -ne $probeHash) { throw 'COM probe EFI readback did not match.' }
} finally {
    if (Test-Path -LiteralPath $staged) { Remove-Item -LiteralPath $staged }
}
$receipt=[pscustomobject]@{
    scenario='run229-crcrlf'; target=$target; usb_disk=$d.Number; partition=$p.PartitionNumber;
    bytes=(Get-Item -LiteralPath $target).Length; sha256=$probeHash; original_sha256=$oldHash;
    original_backup=$backup; verified_readback=$true; installed_at=(Get-Date -Format o)
}
$json=$receipt | ConvertTo-Json
[IO.File]::WriteAllText((Join-Path $here 'usb-deployment-crlf.json'),$json,[Text.UTF8Encoding]::new($false))
'PASS external EFI readback'
$json
