function Read-YogaHostProfile([byte[]]$Header) {
    if ($Header.Length -ne 4096) { throw 'Expected a 4096-byte SNAPLOG header.' }
    $ascii = [Text.Encoding]::ASCII
    if ($ascii.GetString($Header, 1024, 8) -cne 'YBTPROF1') { return }
    $profile = [ordered]@{}

    if ($ascii.GetString($Header, 0xae0, 8) -ceq "YODVFS1`0") {
        $samples = [ordered]@{requests_sent = $false}
        foreach ($phase in 'before', 'after') {
            $off = if ($phase -eq 'before') { 0xae8 } else { 0xb00 }
            $attempted = [BitConverter]::ToUInt32($Header, $off) -eq 1
            $mask = [BitConverter]::ToUInt32($Header, $off + 4)
            $domains = for ($domain = 0; $domain -lt 3; $domain++) {
                $valid = $attempted -and ($mask -band (1 -shl $domain)) -ne 0
                [ordered]@{
                    domain = $domain
                    read_ok = $valid
                    level = if ($valid) { [BitConverter]::ToUInt32($Header, $off + 8 + 4 * $domain) } else { $null }
                }
            }
            $samples[$phase] = [ordered]@{attempted = $attempted; domains = @($domains)}
        }
        $profile.dvfs = $samples
    }

    if ($ascii.GetString($Header, 0xb18, 8) -ceq 'YEFIMEM1') {
        $base = 0xb18
        $descriptorCount = [BitConverter]::ToUInt32($Header, $base + 36)
        $stored = [BitConverter]::ToUInt32($Header, $base + 40)
        $invalid = [BitConverter]::ToUInt32($Header, $base + 44)
        $flags = [BitConverter]::ToUInt32($Header, $base + 48)
        $omitted = [BitConverter]::ToUInt32($Header, $base + 52)
        $sizes = for ($type = 0; $type -lt 16; $type++) {
            [ordered]@{type = $type; pages = [BitConverter]::ToUInt64($Header, $base + 56 + 8 * $type)}
        }
        $rangeCountValid = $stored -le 31 -and $stored -le $descriptorCount
        $ranges = if ($rangeCountValid) {
            for ($i = 0; $i -lt $stored; $i++) {
                $off = $base + 184 + 32 * $i
                [pscustomobject]@{
                    start = [BitConverter]::ToUInt64($Header, $off)
                    end_exclusive = [BitConverter]::ToUInt64($Header, $off + 8)
                    attributes = '0x{0:x}' -f [BitConverter]::ToUInt64($Header, $off + 16)
                    type = [BitConverter]::ToUInt32($Header, $off + 24)
                }
            }
        }
        $profile.efi_memory = [ordered]@{
            descriptor_stride = [BitConverter]::ToUInt64($Header, $base + 8)
            reserve_base = '0x{0:x}' -f [BitConverter]::ToUInt64($Header, $base + 16)
            reserve_bytes = [BitConverter]::ToUInt64($Header, $base + 24)
            descriptor_version = [BitConverter]::ToUInt32($Header, $base + 32)
            descriptor_count = $descriptorCount
            stored_count = $stored
            invalid_count = $invalid
            malformed = !$rangeCountValid -or ($flags -band 1) -ne 0
            truncated = ($flags -band 2) -ne 0
            omitted_conventional = $omitted
            pages_by_type = @($sizes)
            ranges = @($ranges | Sort-Object start | ForEach-Object {
                [ordered]@{
                    start = '0x{0:x}' -f $_.start
                    end_exclusive = '0x{0:x}' -f $_.end_exclusive
                    attributes = $_.attributes
                    type = $_.type
                }
            })
        }
    }
    $cdcRecord = $ascii.GetString($Header, 0xfb0, 8)
    if ($cdcRecord -cin 'YOGACDC1','YOGACDC2') {
        $v2 = $cdcRecord -ceq 'YOGACDC2'
        $state = if ($v2) { [BitConverter]::ToUInt32($Header, 0xfb8) } else { [BitConverter]::ToUInt64($Header, 0xfb8) }
        $stateNames = @('unavailable','clocks_off','wrong_role_or_core','init_failed','active','lost','stopped')
        if ($v2) { $stateNames[2] = 'wrong_role'; $stateNames += 'bad_core' }
        $stateName = if ($state -lt $stateNames.Length) { $stateNames[$state] } else { 'unknown' }
        $profile.usb_console = [ordered]@{
            state = $stateName
            init_rc = if ($v2) { [BitConverter]::ToInt32($Header, 0xfc0) } else { [BitConverter]::ToInt64($Header, 0xfc0) }
            init_step = if ($v2) { [BitConverter]::ToUInt32($Header, 0xfc8) } else { [BitConverter]::ToUInt64($Header, 0xfc8) }
            rx_bytes = [BitConverter]::ToUInt64($Header, 0xfd0)
            tx_bytes = [BitConverter]::ToUInt64($Header, 0xfd8)
            bytes_skipped = [BitConverter]::ToUInt64($Header, 0xfe0)
            resets = [BitConverter]::ToUInt64($Header, 0xfe8)
            disconnects = [BitConverter]::ToUInt64($Header, 0xff0)
            shell_ready = [BitConverter]::ToUInt64($Header, 0xff8) -eq 1
        }
        if ($v2) {
            $console = $profile.usb_console
            $startFlags = [BitConverter]::ToUInt32($Header, 0xfcc)
            $roles = @('reserved','host','device','otg')
            $console.role_retries = $startFlags -shr 8
            if ($startFlags -band 2) { $console.first_role = $roles[($startFlags -shr 2) -band 3] }
            $console.start_registers_valid = ($startFlags -band 1) -ne 0
            if ($console.start_registers_valid) {
                $gctl = [BitConverter]::ToUInt32($Header, 0xfbc)
                $console.start_gctl = '0x{0:x8}' -f $gctl
                $console.start_gsnpsid = '0x{0:x8}' -f [BitConverter]::ToUInt32($Header, 0xfc4)
                $console.start_role = $roles[($gctl -shr 12) -band 3]
            }
        }
    }
    if ($ascii.GetString($Header, 0x280, 8) -ceq 'YOGAROL1') {
        $roles = @('reserved','host','device','otg')
        $mask = [BitConverter]::ToUInt32($Header, 0x28c)
        $trace = [ordered]@{
            attempts = [BitConverter]::ToUInt32($Header, 0x288)
            roles_seen = @(for ($i = 0; $i -lt $roles.Length; $i++) {
                if ($mask -band (1 -shl $i)) { $roles[$i] }
            })
            clocks_off = [BitConverter]::ToUInt32($Header, 0x290)
            host_connected = [BitConverter]::ToUInt32($Header, 0x294)
        }
        $base = 0x298
        foreach ($name in 'first_sync','arm','last') {
            $flags = [BitConverter]::ToUInt32($Header, $base)
            if ($flags -band 1) {
                $sample = [ordered]@{clocks_on = ($flags -band 2) -ne 0; valid_core = ($flags -band 4) -ne 0}
                if ($sample.clocks_on) {
                    $gctl = [BitConverter]::ToUInt32($Header, $base + 4)
                    $sample.gctl = '0x{0:x8}' -f $gctl
                    $sample.gsnpsid = '0x{0:x8}' -f [BitConverter]::ToUInt32($Header, $base + 8)
                    if ($sample.valid_core) {
                        $sample.role = $roles[($gctl -shr 12) -band 3]
                        $sample.gsts = '0x{0:x8}' -f [BitConverter]::ToUInt32($Header, $base + 12)
                        $sample.hs_phy_ctrl = '0x{0:x8}' -f [BitConverter]::ToUInt32($Header, $base + 16)
                        $sample.ss_phy_ctrl = '0x{0:x8}' -f [BitConverter]::ToUInt32($Header, $base + 20)
                    }
                }
                if ($flags -band 8) {
                    $sample.xhci_connected = ($flags -band 16) -ne 0
                    $sample.portsc = @(24, 28 | ForEach-Object {
                        '0x{0:x8}' -f [BitConverter]::ToUInt32($Header, $base + $_)
                    })
                }
                $trace[$name] = $sample
            }
            $base += 32
        }
        $profile.usb_role_trace = $trace
    }
    if ($profile.Count) { return $profile }
}
