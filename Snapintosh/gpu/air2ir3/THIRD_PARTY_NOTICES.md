# Third-party notices

air2ir3 is MIT licensed (see LICENSE). It builds against Mesa and LLVM, which are fetched at build time and are not
part of this repository. The files below are derived from Mesa and keep Mesa's MIT terms and copyright holders.

| Files | Upstream | Licence | Copyright | How used |
| --- | --- | --- | --- | --- |
| `patches/*.patch`, `ir3_parse_stub.c`, `ir3_parser.h` | Mesa @ `bbeb2dca9fee` | MIT (the licence of the patched files) | Copyright 2024 Igalia S.L. (`ir3_ra_predicates.c`); Copyright © 2014 Rob Clark (`ir3_legalize.c`); Copyright © 2010 Intel Corporation (`glcpp-parse.y`); Copyright © 2008, 2009 Intel Corporation (`glsl_parser.yy`); Copyright © 2017 Intel Corporation (`src/compiler/nir/meson.build`); Copyright © 2018 Rob Clark (`src/freedreno/ir3/meson.build`) | Patches applied to a Mesa checkout by `tools/mesa-setup.sh`. See `patches/README.md`. |
| `src/a8xx_sampler.c` | Mesa `src/gallium/drivers/freedreno/a6xx/fd6_texture.cc` | MIT | Copyright © 2016 Rob Clark <robclark@freedesktop.org>; Copyright © 2018 Google, Inc. | Descriptor packing follows `fd6_sampler_state_create<A8XX>`. |
| `` (compiler) | Mesa NIR/ir3; [LLVM](https://llvm.org) | MIT (Mesa, per file); Apache-2.0 WITH LLVM-exception (LLVM) | Mesa contributors; LLVM Project contributors | Built against a Mesa checkout fetched at the pinned revision and against Homebrew LLVM. Neither is redistributed here; binary releases must ship their licences. |
