/* SPDX-License-Identifier: MIT */
#pragma once

#include "call-service.h"
#include "yoga-metal-pins.h"

extern const uint8_t yoga_metal_script[YOGA_METAL_SCRIPT_BYTES];
#ifdef YOGA_DISPLAY_PROBE_BYTES
extern const uint8_t yoga_display_probe[YOGA_DISPLAY_PROBE_BYTES];
_Static_assert(YOGA_METAL_CHUNKS == 0 && YOGA_DISPLAY_PROBE_OFFSET % 4096 == 0 &&
               YOGA_DISPLAY_PROBE_OFFSET >= YOGA_METAL_SCRIPT_BYTES &&
               YOGA_DISPLAY_PROBE_OFFSET + YOGA_DISPLAY_PROBE_BYTES <= YOGA_METAL_DATA_BYTES &&
               YOGA_METAL_DATA_BYTES <= 251 * 4096, "Display probe cannot overlap script, archive or GPT");
#endif
#if YOGA_METAL_CHUNKS
extern const uint8_t yoga_metal_archive[YOGA_METAL_ARCHIVE_BYTES];
#endif

#ifndef YOGA_METAL_SUCCESS_TAG
#define YOGA_METAL_SUCCESS_TAG "YOGA_A7XX_INSTALLED"
#define YOGA_METAL_FAILURE_TAG "YOGA_A7XX_FAILED"
#define YOGA_METAL_BOOTSTRAP_FAILURE_TAG "YOGA_A7XX_BOOTSTRAP_FAIL"
#endif

struct yoga_metal_stage {
    volatile uint8_t *tail;
    uint64_t cursor;
    unsigned chunks, sent, installed, failed;
    unsigned line_length;
    char line[64];
};

static inline void yoga_metal_copy(volatile uint8_t *dst, const uint8_t *src, uint64_t size)
{
    for (uint64_t i = 0; i < size; ++i) dst[i] = src[i];
}

#ifdef YOGA_DISPLAY_PROBE_BYTES
static inline void yoga_display_probe_seed(volatile uint8_t *tail)
{
    yoga_metal_copy(tail + YOGA_DISPLAY_PROBE_OFFSET, yoga_display_probe, YOGA_DISPLAY_PROBE_BYTES);
}
#endif

static inline int yoga_metal_text(const char *line, const char *expected)
{
    while (*expected && *line == *expected) {
        ++expected;
        ++line;
    }
    return !*expected && !*line;
}

#if YOGA_METAL_CHUNKS
static inline void yoga_metal_publish(struct yoga_metal_stage *stage)
{
    volatile uint8_t *header = stage->tail + YOGA_METAL_CONTROL_BYTES;
    volatile uint8_t *payload = stage->tail + YOGA_METAL_DATA_BYTES;
    const uint64_t offset = (uint64_t)stage->chunks * YOGA_METAL_CHUNK_BYTES;
    uint64_t size = YOGA_METAL_ARCHIVE_BYTES - offset;
    if (size > YOGA_METAL_CHUNK_BYTES) size = YOGA_METAL_CHUNK_BYTES;
    yoga_metal_copy(payload, yoga_metal_archive + offset, size);
    for (uint64_t i = size; i < (size + 4095) / 4096 * 4096; ++i) payload[i] = 0;

    /* Publish the tag last. The guest requests the next chunk only after its
     * previous raw-device read has completed. */
    __atomic_thread_fence(__ATOMIC_RELEASE);
    header[0] = (uint8_t)('0' + stage->chunks / 10);
    header[1] = (uint8_t)('0' + stage->chunks % 10);
    stage->chunks++;
}
#endif

static inline void yoga_metal_line(struct yoga_metal_stage *stage)
{
#if YOGA_METAL_CHUNKS
    char request[] = "YOGA_MEDIA_REQUEST:00";
    if (stage->chunks < YOGA_METAL_CHUNKS) {
        request[sizeof(request) - 3] += (char)(stage->chunks / 10);
        request[sizeof(request) - 2] += (char)(stage->chunks % 10);
        if (yoga_metal_text(stage->line, request)) {
            yoga_metal_publish(stage);
            return;
        }
    }
#endif
    if (stage->chunks == YOGA_METAL_CHUNKS && yoga_metal_text(stage->line, YOGA_METAL_SUCCESS_TAG))
        stage->installed = 1;
    if (yoga_metal_text(stage->line, YOGA_METAL_FAILURE_TAG) ||
        yoga_metal_text(stage->line, YOGA_METAL_BOOTSTRAP_FAILURE_TAG))
        stage->failed = 1;
}

static inline void yoga_metal_poll(struct yoga_metal_stage *stage, struct q1n1_console_view *view)
{
    static const char command[] = YOGA_METAL_BOOTSTRAP;
    if (!stage->sent) {
        if (view->in_room < sizeof(command) - 1) return;
        yoga_metal_copy((volatile void *)(uintptr_t)view->in_base, (const uint8_t *)command,
                        sizeof(command) - 1);
        view->in_fill = sizeof(command) - 1;
        stage->sent = 1;
        stage->cursor = view->out_produced;
        return;
    }
    if (stage->installed || stage->failed || stage->cursor > view->out_produced) return;
    if (view->out_produced - stage->cursor > view->out_size) {
        stage->cursor = view->out_produced - view->out_size;
        stage->line_length = sizeof(stage->line);
    }
    const uint8_t *ring = (const void *)(uintptr_t)view->out_base;
    while (stage->cursor < view->out_produced) {
        const uint8_t ch = ring[stage->cursor++ & (view->out_size - 1)];
        if (ch == '\r' || ch == '\n') {
            if (stage->line_length && stage->line_length < sizeof(stage->line)) {
                stage->line[stage->line_length] = 0;
                yoga_metal_line(stage);
            }
            stage->line_length = 0;
        } else if (stage->line_length < sizeof(stage->line)) {
            stage->line[stage->line_length++] = (char)ch;
        }
    }
}
