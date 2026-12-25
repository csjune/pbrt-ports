/* sys/display.h — Zero-CRT Linux x86-64 TCP DisplayServer (`tev` protocol). */
#pragma once

#include "types.h"

V4Z_EXTERN_C_BEGIN

/* Parse "host:port" ("localhost:port" or dotted IPv4 "a.b.c.d:port").
 * Writes network-order IPv4 address and host-order port only on success. */
bool pbrt_display_parse_hostport(const char *hp, u32 *out_ip_be, u16 *out_port);

/* Connect to a `tev` DisplayServer and send CreateImage + 128x128 tiled UpdateImage packets.
 * `pixels` is row-major interleaved float RGB/RGBA/Y data of size (w * h * nch). */
bool pbrt_display_send_rgb(const char *host_port, const char *title,
                           const f32 *pixels, i32 w, i32 h, i32 nch);

V4Z_EXTERN_C_END
