param([ValidateRange(191,2147483647)][int]$Run = 191)
$ErrorActionPreference = 'Stop'
$buildRoot = Split-Path -Parent $PSScriptRoot
$runName = "run$Run"
$previousName = "run$($Run - 1)"
$buildDir = Join-Path $buildRoot "yoga-vhe-$runName"
$previousDir = Join-Path $buildRoot "yoga-vhe-$previousName"
function Read-Manifest([string]$Directory, [string]$ExpectedRun) {
    $result = Get-Content -Raw -LiteralPath (Join-Path $Directory 'manifest.json') | ConvertFrom-Json
    if ($result.verification_run -cne $ExpectedRun -or $result.loader_sha256 -cnotmatch '^[a-f0-9]{64}$' -or
        $result.loader_bytes -le 0) {
        throw "Unexpected $ExpectedRun manifest."
    }
    return $result
}
$manifest = Read-Manifest $buildDir $runName
$previous = Read-Manifest $previousDir $previousName
$source = Join-Path $buildDir 'snapboot-boot-yoga.efi'
$target = 'F:\EFI\q1n1\snapboot-boot-yoga.efi'
$oldHash = $previous.loader_sha256
$oldBytes = $previous.loader_bytes
$shortHash = $oldHash.Substring(0, 8)
function Assert-File([string]$Path, [long]$Size, [string]$Sha) {
    $item = Get-Item -LiteralPath $Path
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        $item.Length -ne $Size -or (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -ine $Sha) {
        throw "Unexpected size or SHA-256 for $Path"
    }
}
function Assert-Usb {
    $esp = Get-Partition -DriveLetter F
    if ($esp.DiskNumber -ne 1 -or $esp.PartitionNumber -ne 2 -or
        $esp.Size -ne 3GB -or $esp.Offset -ne 16777216L) { throw 'Unexpected F: partition.' }
    $disk = Get-Disk -Number 1
    if ($disk.BusType -ne 'USB' -or $disk.IsBoot -or $disk.IsSystem -or $disk.LogicalSectorSize -ne 512) {
        throw 'F: is not on the designated non-system USB Disk 1.'
    }
    foreach ($directory in 'F:\EFI', 'F:\EFI\q1n1') {
        $item = Get-Item -LiteralPath $directory
        if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Unexpected directory $directory"
        }
    }
}

Assert-File $source $manifest.loader_bytes $manifest.loader_sha256
Assert-Usb
Assert-File $target $oldBytes $oldHash
$backupDir = Join-Path $buildDir "usb-backup-$(Get-Date -Format yyyyMMdd-HHmmss)-$shortHash"
$null = New-Item -ItemType Directory -Path $backupDir
$backup = Join-Path $backupDir "snapboot-boot-yoga.efi.bak-$shortHash"
Copy-Item -LiteralPath $target -Destination $backup
Assert-File $backup $oldBytes $oldHash
Assert-Usb
Assert-File $target $oldBytes $oldHash
try {
    Copy-Item -LiteralPath $source -Destination $target -Force
    Assert-File $target $manifest.loader_bytes $manifest.loader_sha256
} catch {
    $failure = $_
    Assert-Usb
    Copy-Item -LiteralPath $backup -Destination $target -Force
    Assert-File $target $oldBytes $oldHash
    throw "$runName deployment failed. Restored and verified $($previousName): $failure"
}
@(
    "Target=$target"
    "Bytes=$($manifest.loader_bytes)"
    "SHA256=$($manifest.loader_sha256)"
    "Backup=$backup"
    'Disk=1 (USB), Partition=2, Boot=False, System=False'
    'Hardware=NOT RUN'
) | Tee-Object -FilePath (Join-Path $backupDir 'deployment.txt')
