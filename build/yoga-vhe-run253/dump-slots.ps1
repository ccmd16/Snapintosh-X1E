$ErrorActionPreference='Stop'
$f = [IO.File]::Open('\\?\GLOBALROOT\Device\Harddisk1\Partition3', [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
try {
    foreach ($slot in 218, 220, 233) {
        $b = [byte[]]::new(4096 + 65536)
        [void]$f.Seek(($slot + 1) * 256KB, [IO.SeekOrigin]::Begin)
        $f.ReadExactly($b, 0, $b.Length)
        [IO.File]::WriteAllBytes((Join-Path 'C:\Users\12\Documents\工程机\Snapintosh-X1E\build\yoga-vhe-run253' "slot$slot-raw.bin"), $b)
    }
} finally { $f.Dispose() }
"DUMPED"
