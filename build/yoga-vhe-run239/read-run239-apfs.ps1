param([switch]$GuiRun191, [string]$OutputFile, [switch]$GuiRun193, [switch]$GuiRun194,
      [switch]$GuiRun195, [int]$WindowServerPid, [switch]$GuiRun196, [switch]$GuiRun197,
      [switch]$GuiRun198, [switch]$GuiRun199, [switch]$GuiRun200, [switch]$GuiRun201, [switch]$GuiRun202,
      [switch]$GuiRun203, [switch]$GuiRun204, [switch]$GuiRun205, [switch]$GuiRun206,
      [switch]$GuiRun207, [switch]$GuiRun208, [switch]$GuiRun209, [switch]$GuiRun210, [switch]$GuiRun211,
      [switch]$GuiRun212, [switch]$GuiRun213, [switch]$GuiRun214, [switch]$GuiRun215, [switch]$GuiRun216,
      [switch]$GuiRun217, [switch]$GuiRun218, [switch]$GuiRun219, [switch]$GuiRun220, [switch]$GuiRun221,
      [switch]$GuiRun222, [switch]$GuiRun223, [switch]$GuiRun224, [switch]$GuiRun225, [switch]$GuiRun226, [switch]$GuiRun227, [switch]$GuiRun239)
$ErrorActionPreference = 'Stop'
function Read-AuditExact([IO.Stream]$Stream,[byte[]]$Buffer,[int]$Offset,[int]$Count) {
    for ($n=0; $n -lt $Count; $n+=$got) {
        $got=$Stream.Read($Buffer,$Offset+$n,$Count-$n)
        if ($got -le 0) { throw 'Short external APFS reader transfer.' }
    }
}
$guiSelection = @($GuiRun191, $GuiRun193, $GuiRun194, $GuiRun195, $GuiRun196, $GuiRun197, $GuiRun198, $GuiRun199,
                  $GuiRun200, $GuiRun201, $GuiRun202, $GuiRun203, $GuiRun204, $GuiRun205, $GuiRun206,
                  $GuiRun207, $GuiRun208, $GuiRun209, $GuiRun210, $GuiRun211, $GuiRun212, $GuiRun213,
                  $GuiRun214, $GuiRun215, $GuiRun216, $GuiRun217, $GuiRun218, $GuiRun219, $GuiRun220,
                  $GuiRun221, $GuiRun222, $GuiRun223, $GuiRun224, $GuiRun225, $GuiRun226, $GuiRun227, $GuiRun239).Where({ $_.IsPresent })
if ($guiSelection.Count -gt 1) {
    throw 'Select a single GUI report.'
}
if ($PSBoundParameters.ContainsKey('WindowServerPid') -and
    ($WindowServerPid -le 0 -or $guiSelection.Count -ne 1)) {
    throw 'A positive WindowServer PID requires a GUI report selection.'
}
$esp = Get-Partition -DriveLetter F
if ($esp.DiskNumber -ne 1 -or $esp.PartitionNumber -ne 2 -or $esp.Guid -ne '{e300ac96-0da1-4d83-a027-8d00832e892d}') {
    throw 'F: is not Disk 1 partition 2'
}
$disk = Get-Disk -Number 1
if ($disk.BusType -ne 'USB' -or $disk.IsBoot -or $disk.IsSystem -or $disk.LogicalSectorSize -ne 512) {
    throw 'Disk 1 does not match the external USB geometry'
}
$part = Get-Partition -DiskNumber 1 -PartitionNumber 4
if ($part.Guid -ne '{992ef378-40a7-4144-bf74-92c243ebcfc9}' -or $part.Offset -ne 3506438144 -or $part.Size -ne 116527202304 -or
    $part.GptType -ne '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}') {
    throw 'Unexpected APFS partition geometry'
}
$manifest = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '../yoga-vhe-run172/manifest.json') |
    ConvertFrom-Json
$base = 513MB
$region = [long]$manifest.ans_window_bytes - $base - 1MB
if ($region -le 0 -or $base + $region -gt $part.Size) { throw 'Invalid APFS container region' }
$path = '\\?\GLOBALROOT\Device\Harddisk1\Partition4'
$file = [IO.FileStream]::new($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite, 4096)
$process = $null
try {
    $start = [Diagnostics.ProcessStartInfo]::new('wsl.exe')
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $argList=[Collections.Generic.List[string]]::new()
    foreach ($argument in @('-d', 'Ubuntu-24.04', '--cd', $PSScriptRoot, '--exec', './volume-audit-run239',
        $region.ToString(), $manifest.container_uuid.ToLowerInvariant(),
        $manifest.volume_group_uuid.ToLowerInvariant(), $manifest.system_uuid.ToLowerInvariant(), '482')) {
        $argList.Add($argument)
    }
    if ($GuiRun191) { $argList.Add('--gui-run191') }
    if ($GuiRun193) { $argList.Add('--gui-run193') }
    if ($GuiRun194) { $argList.Add('--gui-run194') }
    if ($GuiRun195) { $argList.Add('--gui-run195') }
    if ($GuiRun196) { $argList.Add('--gui-run196') }
    if ($GuiRun197) { $argList.Add('--gui-run197') }
    if ($GuiRun198) { $argList.Add('--gui-run198') }
    if ($GuiRun199) { $argList.Add('--gui-run199') }
    if ($GuiRun200) { $argList.Add('--gui-run200') }
    if ($GuiRun201) { $argList.Add('--gui-run201') }
    if ($GuiRun202) { $argList.Add('--gui-run202') }
    if ($GuiRun203) { $argList.Add('--gui-run203') }
    if ($GuiRun204) { $argList.Add('--gui-run204') }
    if ($GuiRun205) { $argList.Add('--gui-run205') }
    if ($GuiRun206) { $argList.Add('--gui-run206') }
    if ($GuiRun207) { $argList.Add('--gui-run207') }
    if ($GuiRun208) { $argList.Add('--gui-run208') }
    if ($GuiRun209) { $argList.Add('--gui-run209') }
    if ($GuiRun210) { $argList.Add('--gui-run210') }
    if ($GuiRun211) { $argList.Add('--gui-run211') }
    if ($GuiRun212) { $argList.Add('--gui-run212') }
    if ($GuiRun213) { $argList.Add('--gui-run213') }
    if ($GuiRun214) { $argList.Add('--gui-run214') }
    if ($GuiRun215) { $argList.Add('--gui-run215') }
    if ($GuiRun216) { $argList.Add('--gui-run216') }
    if ($GuiRun217) { $argList.Add('--gui-run217') }
    if ($GuiRun218) { $argList.Add('--gui-run218') }
    if ($GuiRun219) { $argList.Add('--gui-run219') }
    if ($GuiRun220) { $argList.Add('--gui-run220') }
    if ($GuiRun221) { $argList.Add('--gui-run221') }
    if ($GuiRun222) { $argList.Add('--gui-run222') }
    if ($GuiRun223) { $argList.Add('--gui-run223') }
    if ($GuiRun224) { $argList.Add('--gui-run224') }
    if ($GuiRun225) { $argList.Add('--gui-run225') }
    if ($GuiRun226) { $argList.Add('--gui-run226') }
    if ($GuiRun227) { $argList.Add('--gui-run227') }
    if ($GuiRun239) { $argList.Add('--gui-run239') }
    if ($WindowServerPid) { $argList.Add($WindowServerPid.ToString()) }
    foreach ($item in $argList) { if ($item -match '[\x22\x0d\x0a]') { throw 'Invalid APFS helper argument.' } }
    foreach ($item in $argList) { if ($item -match '\s') { throw 'Space in APFS helper argument.' } }
    $start.Arguments = $argList -join ' '
    $process = [Diagnostics.Process]::Start($start)
    $output = $process.StandardOutput.BaseStream
    $inputStream = $process.StandardInput.BaseStream
    $report = $process.StandardError.ReadToEndAsync()
    $header = [byte[]]::new(16)
    $bytes = 0L
    $count = 0
    while (($first = $output.ReadByte()) -ge 0) {
        $header[0] = [byte]$first
        Read-AuditExact $output $header 1 15
        $offset = [BitConverter]::ToUInt64($header, 0)
        $length = [BitConverter]::ToUInt64($header, 8)
        if ($offset -ge $region -or $length -eq 0 -or $length -gt 1MB -or $length -gt $region - $offset) {
            throw "APFS reader requested an invalid partition range ($offset, $length)"
        }
        $leading = [int]($offset % 512)
        $aligned = [int]([Math]::Ceiling(($leading + $length) / 512.0) * 512)
        if ($bytes + $aligned -gt 128MB -or $count -ge 20000) {
            throw 'APFS metadata query reached its read limit'
        }
        $buffer = [byte[]]::new($aligned)
        $null = $file.Seek([long]($base + $offset - $leading), [IO.SeekOrigin]::Begin)
        Read-AuditExact $file $buffer 0 $aligned
        $inputStream.Write($buffer, $leading, [int]$length)
        $inputStream.Flush()
        $bytes += $aligned
        $count += 1
    }
    $process.WaitForExit()
    $result = $report.GetAwaiter().GetResult()
    $log = if ($GuiRun191) { '../yoga-vhe-run191/gui-runtime.txt' }
           elseif ($GuiRun193) { '../yoga-vhe-run193/gui-runtime.txt' }
           elseif ($GuiRun194) { '../yoga-vhe-run194/gui-runtime.txt' }
           elseif ($GuiRun195) { '../yoga-vhe-run195/gui-runtime.txt' }
           elseif ($GuiRun196) { '../yoga-vhe-run196/gui-runtime.txt' }
           elseif ($GuiRun197) { '../yoga-vhe-run197/gui-runtime.txt' }
           elseif ($GuiRun198) { '../yoga-vhe-run198/gui-runtime.txt' }
           elseif ($GuiRun199) { '../yoga-vhe-run199/gui-runtime.txt' }
           elseif ($GuiRun200) { '../yoga-vhe-run200/gui-runtime.txt' }
           elseif ($GuiRun201) { '../yoga-vhe-run201/gui-runtime.txt' }
           elseif ($GuiRun202) { '../yoga-vhe-run202/gui-runtime.txt' }
           elseif ($GuiRun203) { '../yoga-vhe-run203/gui-runtime.txt' }
           elseif ($GuiRun204) { '../yoga-vhe-run204/gui-runtime.txt' }
           elseif ($GuiRun205) { '../yoga-vhe-run205/gui-runtime.txt' }
           elseif ($GuiRun206) { '../yoga-vhe-run206/gui-runtime.txt' }
           elseif ($GuiRun207) { '../yoga-vhe-run207/gui-runtime.txt' }
           elseif ($GuiRun208) { '../yoga-vhe-run208/gui-runtime.txt' }
           elseif ($GuiRun209) { '../yoga-vhe-run209/gui-runtime.txt' }
           elseif ($GuiRun210) { '../yoga-vhe-run210/gui-runtime.txt' }
           elseif ($GuiRun211) { '../yoga-vhe-run211/gui-runtime.txt' }
           elseif ($GuiRun212) { '../yoga-vhe-run212/gui-runtime.txt' }
           elseif ($GuiRun213) { '../yoga-vhe-run213/gui-runtime.txt' }
           elseif ($GuiRun214) { '../yoga-vhe-run214/gui-runtime.txt' }
           elseif ($GuiRun215) { '../yoga-vhe-run215/gui-runtime.txt' }
           elseif ($GuiRun216) { '../yoga-vhe-run216/gui-runtime.txt' }
           elseif ($GuiRun217) { '../yoga-vhe-run217/gui-runtime.txt' }
           elseif ($GuiRun218) { '../yoga-vhe-run218/gui-runtime.txt' }
           elseif ($GuiRun219) { '../yoga-vhe-run219/gui-runtime.txt' }
           elseif ($GuiRun220) { '../yoga-vhe-run220/gui-runtime.txt' }
           elseif ($GuiRun221) { '../yoga-vhe-run221/gui-runtime.txt' }
           elseif ($GuiRun222) { '../yoga-vhe-run222/gui-runtime.txt' }
           elseif ($GuiRun223) { '../yoga-vhe-run223/gui-runtime.txt' }
           elseif ($GuiRun224) { '../yoga-vhe-run224/gui-runtime.txt' }
           elseif ($GuiRun225) { '../yoga-vhe-run225/gui-runtime.txt' }
           elseif ($GuiRun226) { '../yoga-vhe-run226/gui-runtime.txt' }
           elseif ($GuiRun227) { '../yoga-vhe-run227/gui-runtime.txt' }
           elseif ($GuiRun239) { 'gui-runtime.txt' }
           else { '../yoga-vhe-run190/post-boot-volume.txt' }
    if (!$OutputFile) { $OutputFile = Join-Path $PSScriptRoot $log }
    $result | Set-Content -LiteralPath $OutputFile -NoNewline
    $result
    Write-Output "Read-only check exit=$($process.ExitCode) requests=$count bytes=$bytes"
    exit $process.ExitCode
} finally {
    $file.Dispose()
    if ($null -ne $process) {
        if (!$process.HasExited) {
            $process.StandardInput.Close()
            if (!$process.WaitForExit(1500)) {
                $process.Kill()
            }
        }
        $process.Dispose()
    }
}
