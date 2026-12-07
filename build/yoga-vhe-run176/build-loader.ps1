param([switch]$Screen, [switch]$Step, [switch]$Timing, [switch]$BootProfile, [switch]$GuiTrial)

$ErrorActionPreference = 'Stop'
if ($GuiTrial) { $BootProfile = $true }
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$uefi = Join-Path $repo 'q1n1/platform/uefi'
$manifest = Get-Content -Raw -LiteralPath (Join-Path $repo 'build/yoga-vhe-run173/manifest.json') | ConvertFrom-Json
$buildDir = if ($GuiTrial) {
    Join-Path $repo 'build/yoga-vhe-run182'
} elseif ($BootProfile) {
    Join-Path $repo 'build/yoga-vhe-run181'
} elseif ($Timing) {
    Join-Path $repo 'build/yoga-vhe-run179'
} elseif ($Step) {
    Join-Path $repo 'build/yoga-vhe-run178'
} elseif ($Screen) {
    Join-Path $repo 'build/yoga-vhe-run177'
} else {
    $PSScriptRoot
}
$out = Join-Path $buildDir 'snapboot-boot-yoga.efi'
if (Test-Path -LiteralPath $out) { throw "Choose a fresh output path: $out" }

$scratch = Join-Path $buildDir 'obj'
New-Item -ItemType Directory -Path $scratch -Force | Out-Null
$fields = [ordered]@{
    base = $manifest.host_region.base
    guest_end = $manifest.guest_and_bootstrap_end
    reserve_bytes = $manifest.host_required_bytes
    entry_pa = $manifest.entry_pa
    monitor_bytes = $manifest.monitor_bytes
    image_bytes = $manifest.guest_image_bytes
}
$pins = @('static const struct snapboot_pins pins = {')
foreach ($entry in $fields.GetEnumerator()) {
    $pins += "    .$($entry.Key) = UINT64_C($($entry.Value)),"
}
foreach ($key in @('monitor', 'image')) {
    $digest = if ($key -eq 'monitor') { $manifest.monitor_sha256 } else { $manifest.guest_image_sha256 }
    if ($digest -cnotmatch '^[0-9a-f]{64}$') { throw "Invalid $key manifest digest" }
    $bytes = for ($i = 0; $i -lt 64; $i += 2) { '0x' + $digest.Substring($i, 2) }
    $pins += "    .${key}_sha = { $($bytes -join ', ') },"
}
$pins += '};'
Set-Content -LiteralPath (Join-Path $scratch 'snapboot-pins.h') -Value $pins -Encoding ASCII

$resetSeconds = if ($Screen -or $Step -or $Timing) { 12 } else { 3 }
$trialSeconds = if ($GuiTrial) { 540 } else { 420 }
$flags = @('--target=aarch64-pc-windows-msvc', '-O2', '-ffreestanding', '-fno-builtin',
    '-fno-stack-protector', '-fshort-wchar', '-mgeneral-regs-only', '-Wall', '-Wextra', '-Werror', '-I', $scratch,
    '-Wno-unused-but-set-global',
    '-DSNAPBOOT_EL2_PT_MODE=4', '-DSNAPBOOT_YOGA_BOOT_TRIAL=1', "-DSNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=$trialSeconds",
    "-DSNAPBOOT_YOGA_RESET_SECONDS=$resetSeconds", '-DSNAPBOOT_YOGA_QUIET_TRACE=1', '-DSNAPBOOT_YOGA_BATCH_TRACE=1',
    '-DSNAPBOOT_YOGA_PMU_RTC=1', '-DSNAPBOOT_YOGA_RTC_BUILD_EPOCH_US=1795600000000000ULL',
    '-DSNAPBOOT_YOGA_PROGRESS_DIAG=1', '-DSNAPBOOT_YOGA_NO_PROGRESS=1', '-DSNAPBOOT_YOGA_PANEL_CONSOLE=1',
    '-DSNAPBOOT_YOGA_KEEP_SERIAL3=1', '-DSNAPBOOT_YOGA_APFS_LOG_FILTER=0', '-DSNAPBOOT_YOGA_SMP=1',
    '-DSNAPBOOT_YOGA_SMP_CPUS=12', '-DSNAPBOOT_YOGA_USB_LOG=1')

$loader = Join-Path $uefi 'snapboot-boot.c'
if ($BootProfile) {
    $flags += '-DSNAPBOOT_YOGA_GPU_ADOPT=1'
    & clang @flags -fsyntax-only $loader
    if ($LASTEXITCODE) { throw 'Full-boot baseline compilation check failed' }
    Write-Output 'Full-boot baseline compilation check passed'
    $flags += '-DSNAPBOOT_YOGA_BOOT_PROFILE=1'
    if ($GuiTrial) { $flags += '-DSNAPBOOT_YOGA_TRACE_TIMING=0' }
} else {
    $flags += '-DSNAPBOOT_YOGA_DVFS_PROBE=1'
    & clang @flags -fsyntax-only $loader
    if ($LASTEXITCODE) { throw 'Legacy probe compilation check failed' }
    Write-Output 'Legacy probe compilation check passed'
    $flags += '-DSNAPBOOT_YOGA_DVFS_PROBE_GET_ONLY=1'
    if ($Screen -or $Step -or $Timing) { $flags += '-DSNAPBOOT_YOGA_DVFS_PROBE_SCREEN=1' }
    if ($Step -or $Timing) { $flags += '-DSNAPBOOT_YOGA_DVFS_PROBE_STEP=1' }
    if ($Timing) { $flags += '-DSNAPBOOT_YOGA_DVFS_PROBE_TIMING=1' }
}
$objects = foreach ($source in @('snapboot-boot', 'sha256', 'fbcon', 'xhci', 'usb-msc-log')) {
    $obj = Join-Path $scratch "$source.obj"
    & clang @flags -c (Join-Path $uefi "$source.c") -o $obj
    if ($LASTEXITCODE) { throw "Compilation failed: $source" }
    $obj
}
& ld.lld -flavor link /subsystem:efi_application /entry:efi_main /nodefaultlib /machine:arm64 /dynamicbase "/out:$out" @objects
if ($LASTEXITCODE) { throw 'Loader linking failed' }
Get-Item -LiteralPath $out | Select-Object FullName,Length
