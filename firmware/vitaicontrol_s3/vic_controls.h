/* VitaIControl (ESP32-S3): the Vita's controls, once, for both outputs.
 *
 * In a header, not in the .ino: the Arduino builder puts the prototypes it
 * generates before the first function of the sketch, which comes before a
 * type declared further down ("'Controls' does not name a type"). */
#pragma once
#include <stdint.h>

struct Controls {
    uint8_t lx, ly, rx, ry;
    bool up, down, left, right;
    bool cross, circle, square, triangle;
    bool l1, r1, l2, r2, l3, r3;
    bool select, start, home, capture;
};
