#define YOGA_METAL_SCRIPT_BYTES 6123
#define YOGA_METAL_ARCHIVE_BYTES 18466209
#define YOGA_METAL_CHUNK_BYTES 942080
#define YOGA_METAL_CONTROL_BYTES 65536
#define YOGA_METAL_DATA_BYTES 69632
#define YOGA_METAL_CHUNKS 20
#define YOGA_METAL_BOOTSTRAP "s=$(/bin/dd if=/dev/rdisk0 bs=4096 skip=28448512 count=2 2>/dev/null | /usr/bin/tr -d '\\000'); h=$(printf %s \"$s\" | /usr/bin/shasum -a 256); if [ \"${h%% *}\" = 437ca192c76321621d19bd82f2c8245c14956cdd3aa21d568eeb21a8c013fec5 ]; then /bin/bash -c \"$s\" && exit; else printf 'YOGA_A7XX_%s\\n' BOOTSTRAP_FAIL; fi\r"
#define YOGA_METAL_DISK_BLOCKS 28448768
#define YOGA_METAL_TAIL_LBA 28448512
#define YOGA_METAL_TAIL_PA 0xfbc134000ULL
