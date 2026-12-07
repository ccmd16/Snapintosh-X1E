$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$repo=Join-Path $env:USERPROFILE 'Documents\工程机\Snapintosh-X1E'
$out=Join-Path $repo 'build\yoga-vhe-run227'
$previous=Get-Content -Raw -LiteralPath "$repo\build\yoga-vhe-run226\manifest.json" | ConvertFrom-Json
$build=Get-Content -Raw -LiteralPath "$out\manifest.json" | ConvertFrom-Json
if($previous.verification_run -ne 'run226' -or $build.verification_run -ne 'run227' -or
    $build.monitor_sha256 -ne 'c28c237a7d85fb6f605d4f3d25e7c44eb8a44610ab2d4a3ed08f4924b78a6564' -or
    $build.loader_sha256 -ne 'fd27c82c4f317adfa46140f635b6f31659a37ba353a66ec487d3d02fa50717aa' -or
    (Get-Content -Raw -LiteralPath "$out\offline-regression.txt") -notmatch 'PASS run227 offline regression'){
    throw 'Missing verified run227 artifacts or regression results.'
}
function UsbBootDisk {
    $p=Get-Partition -DriveLetter F
    $d=Get-Disk -Number $p.DiskNumber
    if($p.DiskNumber -ne 1 -or $p.PartitionNumber -ne 2 -or $p.Size -ne 3GB -or
        $p.IsBoot -or $p.IsSystem -or $d.BusType -ne 'USB' -or $d.IsBoot -or $d.IsSystem -or
        $d.IsOffline -or $d.IsReadOnly -or $d.LogicalSectorSize -ne 512){throw 'Unexpected external boot disk.'}
    $d.UniqueId
}
$id=UsbBootDisk
function SameBootDisk {
    if((UsbBootDisk) -ne $id){throw 'External boot disk changed.'}
}
function Verify-Bytes($file,[long]$size,$hash) {
    if((Get-Item -LiteralPath $file).Length -ne $size -or
        (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $hash){throw "Verification failed: $file"}
}
$artifacts=@(
    [pscustomobject]@{name='xnuboot.bin';target='F:\Snapboot\xnuboot.bin';bytes=$build.monitor_bytes;sha256=$build.monitor_sha256;old_bytes=$previous.monitor_bytes;old_sha256=$previous.monitor_sha256;backup='';stage=''}
    [pscustomobject]@{name='snapboot-boot-yoga.efi';target='F:\EFI\q1n1\snapboot-boot-yoga.efi';bytes=$build.loader_bytes;sha256=$build.loader_sha256;old_bytes=$previous.loader_bytes;old_sha256=$previous.loader_sha256;backup='';stage=''}
)
foreach($a in $artifacts){
    Verify-Bytes (Join-Path $out $a.name) $a.bytes $a.sha256
    Verify-Bytes $a.target $a.old_bytes $a.old_sha256
}
$stamp=Get-Date -Format 'yyyyMMdd-HHmmss-fff'
$backupDir=Join-Path $out "usb-backup-$stamp-run226"
[void](New-Item -ItemType Directory -Path $backupDir)
foreach($a in $artifacts){
    $a.backup=Join-Path $backupDir $a.name
    Copy-Item -LiteralPath $a.target -Destination $a.backup
    Verify-Bytes $a.backup $a.old_bytes $a.old_sha256
}
Add-Type -TypeDefinition 'using System.Runtime.InteropServices; public static class YogaMove227 { [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool MoveFileEx(string source, string target, uint flags); }'

function Stage-Verified($source,$target,[long]$size,$hash,$suffix) {
    SameBootDisk
    $stage="$target.$stamp.$suffix.stage"
    if(Test-Path -LiteralPath $stage){throw "Staging name is already in use: $stage"}
    Copy-Item -LiteralPath $source -Destination $stage
    $stream=[IO.File]::Open($stage,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::Read)
    try{$stream.Flush($true)}finally{$stream.Dispose()}
    Verify-Bytes $stage $size $hash
    $stage
}
function Move-Verified($stage,$target) {
    SameBootDisk
    if(-not [YogaMove227]::MoveFileEx($stage,$target,9)){
        throw [ComponentModel.Win32Exception]::new([Runtime.InteropServices.Marshal]::GetLastWin32Error())
    }
}
foreach($a in $artifacts){
    $a.stage=Stage-Verified (Join-Path $out $a.name) $a.target $a.bytes $a.sha256 'new'
}
try {
    foreach($a in $artifacts){
        Verify-Bytes $a.target $a.old_bytes $a.old_sha256
        Move-Verified $a.stage $a.target
        Verify-Bytes $a.target $a.bytes $a.sha256
    }
} catch {
    $failure=$_
    SameBootDisk
    foreach($a in $artifacts){
        if(!(Test-Path -LiteralPath $a.target) -or (Get-FileHash -LiteralPath $a.target).Hash -ne $a.old_sha256){
            $rollback=Stage-Verified $a.backup $a.target $a.old_bytes $a.old_sha256 'rollback'
            Move-Verified $rollback $a.target
        }
        Verify-Bytes $a.target $a.old_bytes $a.old_sha256
    }
    'ROLLED BACK AND VERIFIED run226 pair'
    throw $failure
}
$receipt=[ordered]@{
    run='run227';hardware='NOT RUN';installed_at=[DateTimeOffset]::Now.ToString('o');disk=1;partition=2
    previous_snaplog_seq=153;verified_readback=$true
    artifacts=@($artifacts | Select-Object name,target,bytes,sha256,old_bytes,old_sha256,backup)
}
$receipt | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $out 'usb-deployment.json') -Encoding utf8
'PASS run227 EFI and monitor readback'
$receipt | ConvertTo-Json -Depth 4
