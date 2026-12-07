// SPDX-License-Identifier: MIT
// Capture the target's wait records through the XNU stackshot configuration API.
function run(argv) {
    const [pidText, output] = argv;
    if (argv.length !== 2 || !/^[1-9][0-9]*$/.test(pidText) ||
        !/^(?:\/System\/Volumes\/Data)?\/Library\/Logs\/SnapintoshGUIProbe234-[0-9]+-[0-9]+-WindowServer\.stackshot$/.test(output)) {
        throw new Error("invalid stackshot arguments");
    }
    const pid = Number(pidText);
    if (pid > 2147483647) throw new Error("invalid WindowServer PID");
    console.log("YOGA234_STACKSHOT_BRIDGE");
    ObjC.bindFunction("stackshot_config_create", ["pointer", []]);
    ObjC.bindFunction("stackshot_config_set_pid", ["int", ["pointer", "int"]]);
    ObjC.bindFunction("stackshot_config_set_flags", ["int", ["pointer", "unsigned long"]]);
    ObjC.bindFunction("stackshot_capture_with_config", ["int", ["pointer"]]);
    ObjC.bindFunction("stackshot_config_get_stackshot_buffer", ["pointer", ["pointer"]]);
    ObjC.bindFunction("stackshot_config_get_stackshot_size", ["unsigned int", ["pointer"]]);
    ObjC.bindFunction("stackshot_config_dealloc", ["int", ["pointer"]]);
    ObjC.bindFunction("creat", ["int", ["string", "unsigned short"]]);
    ObjC.bindFunction("write", ["long", ["int", "pointer", "unsigned long"]]);
    ObjC.bindFunction("fsync", ["int", ["int"]]);
    ObjC.bindFunction("close", ["int", ["int"]]);
    ObjC.bindFunction("rename", ["int", ["string", "string"]]);
    ObjC.bindFunction("unlink", ["int", ["string"]]);

    const config = $.stackshot_config_create();
    function check(stage, rc) {
        if (rc !== 0) throw new Error(stage + " rc=" + rc);
    }
    const partial = output + ".partial";
    let published = false;
    try {
        check("target", $.stackshot_config_set_pid(config, pid));
        const flags = 0x10000 + 0x1000000; // KCDATA_FORMAT and THREAD_WAITINFO
        check("flags", $.stackshot_config_set_flags(config, flags));
        console.log("YOGA234_STACKSHOT_CAPTURE pid=" + pid);
        check("capture", $.stackshot_capture_with_config(config));

        const size = $.stackshot_config_get_stackshot_size(config);
        if (size < 32 || size > 8 * 1024 * 1024) {
            throw new Error("unexpected stackshot length=" + size);
        }
        const bytes = $.stackshot_config_get_stackshot_buffer(config);
        const fd = $.creat(partial, 0o600);
        if (fd < 0) throw new Error("open output failed");
        try {
            if ($.write(fd, bytes, size) !== size) throw new Error("short stackshot write");
            check("sync", $.fsync(fd));
        } finally {
            check("close", $.close(fd));
        }
        check("publish", $.rename(partial, output));
        published = true;
        return "YOGA234_STACKSHOT_SAVED pid=" + pid + " bytes=" + size;
    } finally {
        if (!published) $.unlink(partial);
        $.stackshot_config_dealloc(config);
    }
}
