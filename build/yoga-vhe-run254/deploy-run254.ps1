$ErrorActionPreference='Stop'
$srcMon = Join-Path $PSScriptRoot 'xnuboot.bin'
$srcEfi = Join-Path $PSScriptRoot 'snapboot-boot-yoga.efi'
$dstMon = 'F:\Snapboot\xnuboot.bin'
$dstEfi = 'F:\EFI\q1n1\snapboot-boot-yoga.efi'
$expMon = '9f87edf508e1a7c9f5125a494c0dc43092cf0ee4b943106592f7e1f54b280eef'
$expEfi = '1787ffa407c0318ac224e8629ddb74e4694d9ed67659b5f6f8f9fb5bf3f81357'
$p = Get-Partition -DriveLetter F
$d = Get-Disk -Number $p.DiskNumber
if ($p.DiskNumber -ne 1 -or $p.PartitionNumber -ne 2 -or $p.Guid -ne '{e300ac96-0da1-4d83-a027-8d00832e892d}' -or $d.BusType -ne 'USB') { throw 'Unexpected F:' }
function Copy-Flushed($src, $dst) {
    $in = [IO.File]::OpenRead($src)
    try {
        $out = [IO.FileStream]::new($dst, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try { $in.CopyTo($out); $out.Flush($true) } finally { $out.Dispose() }
    } finally { $in.Dispose() }
}
Copy-Flushed $srcMon $dstMon
Copy-Flushed $srcEfi $dstEfi
$actMon = (Get-FileHash -LiteralPath $dstMon -Algorithm SHA256).Hash.ToLower()
$actEfi = (Get-FileHash -LiteralPath $dstEfi -Algorithm SHA256).Hash.ToLower()
if ($actMon -ne $expMon) { throw "Monitor readback mismatch: $actMon != $expMon" }
if ($actEfi -ne $expEfi) { throw "EFI readback mismatch: $actEfi != $expEfi" }
Write-Output ("PASS_RUN254_MON=" + $actMon)
Write-Output ("PASS_RUN254_EFI=" + $actEfi)
Get-Item 'F:\Snapboot\guest_image.bin' | Select-Object Name, Length, LastWriteTime | Format-Table -AutoSize
