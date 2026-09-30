//  MTTouch.h — C declarations for Apple private multitouch structures.
//
//  Only the data layout lives here; every private function is resolved at
//  runtime with dlsym (see Multitouch.swift) so the app never link-depends on
//  a private framework.

#ifndef CMULTITOUCH_MTTOUCH_H
#define CMULTITOUCH_MTTOUCH_H

#include <stdint.h>

typedef struct { float x, y; } MTPoint;
typedef struct { MTPoint pos, vel; } MTVector;

/// One contact in a multitouch frame. 96 bytes; verified against
/// MultitouchSupport on macOS 26 (arm64).
typedef struct {
    int32_t  frame;
    double   timestamp;
    int32_t  identifier;   // stable for the life of one finger-down
    int32_t  state;        // 4 == making full contact
    int32_t  unused1;
    int32_t  unused2;
    MTVector normalized;   // pos.x/pos.y in 0...1, origin at bottom-left
    float    size;
    int32_t  unused3;
    float    angle, majorAxis, minorAxis;
    MTVector absolute;     // millimetres
    int32_t  unused4[2];
    float    density;
} MTTouch;

#endif
