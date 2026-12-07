
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
Set-Location -LiteralPath (Join-Path $env:USERPROFILE 'Documents\工程机\Snapintosh-X1E')
$out='build\yoga-vhe-run226'
$src=Join-Path $out 'snapboot-boot-yoga.efi'
$dst='F:\EFI\q1n1\snapboot-boot-yoga.efi'
$old='63f45c4121afb74a2c03760753bf826fe8698355895a9b25f06c6330a870c00e'
$new='204a4e44126932efeabd3df51ee40ac157c72f796358aca0532fe891b35b0437'
function Device {
    $p=Get-Partition -DriveLetter F
    $d=$p|Get-Disk
    if($p.DiskNumber -ne 1 -or $p.PartitionNumber -ne 2 -or $p.Size -ne 3GB -or $d.BusType -ne 'USB' -or $d.IsBoot -or $d.IsSystem -or $d.IsOffline -or $d.IsReadOnly -or $p.IsBoot -or $p.IsSystem -or $d.LogicalSectorSize -ne 512){throw 'Unexpected boot disk.'}
    $d.UniqueId
}
function Check-File($f,[long]$n,$h){
    if((Get-Item -LiteralPath $f).Length -ne $n -or (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash -ne $h){throw "Integrity mismatch: $f"}
}
$id=Device
Check-File $src 390656 $new
Check-File $dst 387072 $old
$stamp=Get-Date -Format 'yyyyMMdd-HHmmss-fff'
$dir=Join-Path $out "usb-backup-$stamp-run225"
[void](New-Item -ItemType Directory -Path $dir)
$backup=Join-Path (Resolve-Path -LiteralPath $dir).Path 'snapboot-boot-yoga.efi'
Copy-Item -LiteralPath $dst -Destination $backup
Check-File $backup 387072 $old
'BACKUP_VERIFIED='+$backup
Add-Type -TypeDefinition 'using System.Runtime.InteropServices; public static class YogaMove226 { [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool MoveFileEx(string source, string target, uint flags); }'

function Install-Efi($f,[long]$n,$h,$suffix){
    if((Device) -ne $id){throw 'Boot disk changed before staging.'}
    $stage=Join-Path (Split-Path -Parent $dst) "snapboot-boot-yoga.$stamp.$suffix.stage"
    if(Test-Path -LiteralPath $stage){throw 'Deployment staging path already in use.'}
    Copy-Item -LiteralPath $f -Destination $stage
    $st=[IO.File]::Open($stage,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::Read)
    try{$st.Flush($true)}finally{$st.Dispose()}
    Check-File $stage $n $h
    if((Device) -ne $id){throw 'Boot disk changed before replacement.'}
    if($suffix -eq 'new'){Check-File $dst 387072 $old}
    if(-not [YogaMove226]::MoveFileEx($stage,$dst,9)){throw [ComponentModel.Win32Exception]::new([Runtime.InteropServices.Marshal]::GetLastWin32Error())}
    Check-File $dst $n $h
}
try{Install-Efi $src 390656 $new 'new'}
catch{
    $failure=$_
    if((Device) -eq $id -and (-not(Test-Path -LiteralPath $dst -PathType Leaf) -or (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash -ne $old)){
        Install-Efi $backup 387072 $old 'rollback'
        'ROLLED_BACK_AND_VERIFIED=run225'
    }
    throw $failure
}
$receipt=[ordered]@{run='run226';hardware='NOT RUN';installed_at=[DateTimeOffset]::Now.ToString('o');disk=1;partition=2;target=$dst;bytes=390656;sha256=$new;backup=$backup;backup_sha256=$old;previous_snaplog_seq=152;verified_readback=$true}
$receipt | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $out 'usb-deployment.json') -Encoding utf8
'PASS run226 USB deployment and readback'
$receipt | ConvertTo-Json

