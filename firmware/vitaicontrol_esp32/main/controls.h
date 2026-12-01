#pragma once
#include <stdbool.h>
#include <stdint.h>

/* the Vita's controls, decoded once for the controller output */
typedef struct {
    uint8_t lx, ly, rx, ry;           /* 0..255, 128 = centre, 0 = up / left */
    bool up, down, left, right;
    bool cross, circle, square, triangle;
    bool l1, r1, l2, r2, l3, r3;
    bool select, start, home, capture;
} controls_t;
