// SPDX-License-Identifier: MIT
// macOS JXA probe for allocating one IOSurface without using Metal or submitting a swap.
function run(args) {
    var cases = {
        small: {width: 64, height: 64},
        panel: {width: 2880, height: 1800},
        "panel-stride": {width: 2880, height: 1800, stride: 11776}
    };
    var name = args[0];
    if (args.length !== 1 || !Object.prototype.hasOwnProperty.call(cases, name)) {
        throw new Error("Use one case: small, panel, or panel-stride.");
    }
    var geometry = cases[name];

    console.log("YOGA_IOSURFACE_BRIDGE_BEGIN case=" + name);
    ObjC.import("Foundation");
    ObjC.import("IOSurface");
    var properties = $.NSMutableDictionary.alloc.init;
    function setNumber(key, value) {
        if (typeof key === "undefined") {
            throw new Error("An IOSurface property key is unavailable in the Objective-C bridge.");
        }
        properties.setObjectForKey($.NSNumber.numberWithUnsignedInt(value), key);
    }
    setNumber($.kIOSurfaceWidth, geometry.width);
    setNumber($.kIOSurfaceHeight, geometry.height);
    setNumber($.kIOSurfaceBytesPerElement, 4);
    setNumber($.kIOSurfacePixelFormat, 0x42475241);
    if (geometry.stride !== undefined) {
        setNumber($.kIOSurfaceBytesPerRow, geometry.stride);
    }

    console.log("YOGA_IOSURFACE_ALLOC_BEGIN case=" + name + " size=" + geometry.width + "x" + geometry.height);
    var start = Date.now();
    var surface = $.IOSurface.alloc.initWithProperties(properties);
    console.log("YOGA_IOSURFACE_ALLOC_RETURN case=" + name + " ms=" + (Date.now() - start));

    var width = Number(surface && surface.width);
    var height = Number(surface && surface.height);
    var stride = Number(surface && surface.bytesPerRow);
    if (width !== geometry.width || height !== geometry.height ||
        !isFinite(stride) || stride < width * 4 ||
        (geometry.stride !== undefined && stride !== geometry.stride)) {
        throw new Error("IOSurface returned " + width + "x" + height + " stride=" + stride + " for " + name + ".");
    }
    console.log("YOGA_IOSURFACE_OK case=" + name + " stride=" + stride +
        " bytes=" + Number(surface.allocationSize));
}
