/* SPDX-License-Identifier: MIT */
// What icon-pixels.m (output, census, devices, synth cases) and icon-pixels-icons.m (system icons) share.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

// One output line: LINE, a space, '*' and the zlib CRC-32 of LINE in 8 hex digits; newlines in LINE become spaces.
void IPEmit(NSString *line);
// FNV-1a 64 over n bytes.
uint64_t IPHash(const uint8_t *p, size_t n);
// Four bytes as RRGGBBAA hex.
NSString *IPHex(const uint8_t *rgba);
// Short pixel-format names used in the C, K and I lines (rgba8s, bgra8, rg16f, ...; fNNN for others).
NSString *IPFormatName(MTLPixelFormat f);
// s with whitespace runs replaced by '_' and cut to max characters (one space-free output field).
NSString *IPSquash(NSString *s, NSUInteger max);
// Census (icon-pixels-census.m): install the encoder hooks for device's classes (once, before the first case); name a
// texture's origin ("i<k>" input k, "o" destination) for the K lines; the case the following dispatches belong to; and
// the K line of a case.
void IPCensusInstall(id<MTLDevice> device);
void IPSetOrigin(id<MTLTexture> t, NSString *origin);
void IPBeginCase(NSString *name);
void IPEmitCensus(NSString *name);
// icons mode (icon-pixels-icons.m): every icon of the built-in list matching filter, from source gen (IconServices'
// ISGenerationRequest in this process, on the system default Metal device), ws (NSWorkspace, through iconservicesagent
// and its caches) or both. Returns the number of icons with an error; *count receives the number of icons run.
int IPRunIcons(id<MTLDevice> device, NSRegularExpression *filter, NSString *source, double size, double scale, int *count);
