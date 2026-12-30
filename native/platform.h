#pragma once

#include <stdint.h>

typedef struct {
    uint32_t id, width, height;
    double scale, width_mm;
} DKPanel;

typedef struct {
    double margin_value;
    uint8_t margin_in_cm, custom_mode, hidpi;
    uint32_t width, height;
} DKSettings;

typedef struct {
    uint32_t width, height, pixel_width, pixel_height, margin;
    double x, y, view_width, view_height;
} DKLayout;

uint32_t dk_rust_layout(DKPanel, DKSettings, DKLayout *);
void dk_rust_activate(DKSettings);
void dk_rust_first_frame(uint64_t token);
void dk_rust_failed(uint64_t token, const char *message);
void dk_rust_stop(void);
void dk_rust_blocker(uint8_t mask, uint8_t blocked);
uint8_t dk_rust_current(uint64_t token);

int dk_run_app(void);
int dk_probe_display(uint32_t width, uint32_t height, uint8_t hidpi);
uint8_t dk_find_panel(DKPanel *);
void dk_status(const char *text, uint8_t running);
void dk_start(uint64_t token, DKPanel panel, DKLayout layout);
void dk_present(uint64_t token);
void dk_pause(void);
void dk_stop(void);
