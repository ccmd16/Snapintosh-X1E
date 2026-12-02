# SPDX-License-Identifier: MIT
# Safe surgical 3-block (12 KiB) patcher for Disk 1 (. thinkplus USB SSD) Partition 4 ONLY.
# Writes Apple TSS-signed apticket.j614sap.0.im4m into Preboot/<VG>/cryptex1/current/.
param(
    [string]$PatchBin = "C:\Users\12\Documents\工程机\Snapintosh-X1E\build\yoga-vhe-run120\p4-apticket-patch.bin"
)
$ErrorActionPreference = "Stop"

$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$pr = New-Object Security.Principal.WindowsPrincipal($id)
if (-not $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw "请以管理员身份运行 PowerShell (Run as Administrator) 再执行此补丁脚本！"
}

$ExpectedGuid     = "{992ef378-40a7-4144-bf74-92c243ebcfc9}"
$ExpectedStartLba = [int64]6848512
$ExpectedOffset   = $ExpectedStartLba * 512
$OsBase           = [int64]513 * 1024 * 1024

$disk = Get-Disk -Number 1
if ($disk.BusType -ne "USB" -or $disk.FriendlyName -notmatch "thinkplus") {
    throw "SAFETY ABORT: Disk 1 is '$($disk.FriendlyName)' (BusType=$($disk.BusType)), NOT thinkplus USB SSD!"
}
$part = Get-Partition -DiskNumber 1 -PartitionNumber 4
if ($part.Guid.ToLower() -ne $ExpectedGuid.ToLower() -or $part.Offset -ne $ExpectedOffset) {
    throw "SAFETY ABORT: Disk 1 P4 mismatch! Guid=$($part.Guid) Offset=$($part.Offset)"
}

$patch = [System.IO.File]::ReadAllBytes($PatchBin)
if ($patch.Length -ne 12288) { throw "Unexpected patch size $($patch.Length) (expected 12288)" }

$blocks = @(
    @{ Name = "data (apticket.j614sap.0.im4m)"; Paddr = [int64]491527; Off = 0 },
    @{ Name = "inode_leaf (ino=61)";            Paddr = [int64]242086; Off = 4096 },
    @{ Name = "drec_leaf (rename+sort)";        Paddr = [int64]242088; Off = 8192 }
)

$volPath = "\\?\Volume$($part.Guid)"
$dst = [System.IO.File]::Open($volPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::ReadWrite)
try {
    foreach ($b in $blocks) {
        $target = $OsBase + ($b.Paddr * 4096)
        [void]$dst.Seek($target, [System.IO.SeekOrigin]::Begin)
        $dst.Write($patch, $b.Off, 4096)
        Write-Host ("  Patched {0,-32} @ P4 +0x{1:X}" -f $b.Name, $target)
    }
    $dst.Flush()

    # Readback verify
    $chk = New-Object byte[] 4096
    foreach ($b in $blocks) {
        $target = $OsBase + ($b.Paddr * 4096)
        [void]$dst.Seek($target, [System.IO.SeekOrigin]::Begin)
        [void]$dst.Read($chk, 0, 4096)
        for ($i = 0; $i -lt 4096; $i++) {
            if ($chk[$i] -ne $patch[$b.Off + $i]) { throw "Readback mismatch in $($b.Name) at byte $i" }
        }
    }
    Write-Host "=== SUCCESS: 3 blocks (12 KiB) patched & readback-verified! ==="
} finally {
    $dst.Close()
}
