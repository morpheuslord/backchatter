// What the little display shows and what its knob and buttons do. Draws into a
// 128x64 picture, so the tests can look at it without a display.
#pragma once
#include "bc_ctl.h"

#define BC_UI_BYTES 1024 // 8 rows of 128 columns, top dot in the lowest bit

typedef enum { BC_UI_LEFT, BC_UI_RIGHT, BC_UI_PUSH, BC_UI_CONFIRM, BC_UI_BACK } bc_ui_input_t;

typedef struct {
    enum { BC_UI_HOME, BC_UI_MENU, BC_UI_JOB, BC_UI_RESULT } screen;
    int choice, scroll;
    bc_job_kind_t job; // the last one seen running
    const char *why;   // a start was refused
    uint64_t why_until;
    uint8_t picture[BC_UI_BYTES];
} bc_ui_t;

void bc_ui_input(bc_ui_t *u, bc_ctl_t *c, bc_ui_input_t in);
// Returns true if the picture changed.
bool bc_ui_draw(bc_ui_t *u, const bc_ctl_t *c);

// Turns the knob's two switches into steps. Call about every millisecond.
typedef struct { uint8_t was; int8_t sum; } bc_knob_t;
int bc_knob_read(bc_knob_t *k, bool a, bool b); // -1, 0 or 1
// True once when a button has gone down and stayed down.
typedef struct { uint8_t steady; bool down; } bc_button_t;
bool bc_button_read(bc_button_t *b, bool pressed);
