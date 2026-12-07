$ErrorActionPreference='Stop'
$src = Join-Path $PSScriptRoot 'snapboot-boot-yoga.efi'
$dst = 'F:\EFI\q1n1\snapboot-boot-yoga.efi'
$expected = '2011de3b4a2a175efc9d9cf66c18e42df165a504ad17287a39643256699bea25'
$p = Get-Partition -DriveLetter F
$d = Get-Disk -Number $p.DiskNumber
if ($p.DiskNumber -ne 1 -or $p.PartitionNumber -ne 2 -or $p.Guid -ne '{e300ac96-0da1-4d83-a027-8d00832e892d}' -or $d.BusType -ne 'USB') { throw 'Unexpected F:' }
$in = [IO.File]::OpenRead($src)
try {
    $out = [IO.FileStream]::new($dst, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $in.CopyTo($out); $out.Flush($true) } finally { $out.Dispose() }
} finally { $in.Dispose() }
$actual = (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash.ToLower()
if ($actual -ne $expected) { throw "Readback mismatch: $actual != $expected" }
Write-Output ("PASS_F_EFI=" + $actual)
Write-Output ("PASS_F_MON=" + (Get-FileHash -LiteralPath 'F:\Snapboot\xnuboot.bin' -Algorithm SHA256).Hash.ToLower())
Get-Item 'F:\Snapboot\guest_image.bin' | Select-Object Name, Length, LastWriteTime | Format-Table -AutoSize
