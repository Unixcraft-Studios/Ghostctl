// Ghostctl shader collection for use with Ghostty 1.3.x+
// Heart-and-Shapes Written by GrandBIRDLizard.
// Shape / Overlay / Auxiliary Engine
//
// Compile-time configurable shader architecture.
// Layer model:
//   1. Shape          -> core silhouette / distance field
//   2. Overlay        -> decorative or structural field
//   3. Auxiliary      -> motion layer unique to the selected shape/theme
//
// BSD-3-Clause-v2 (Modified - Name Attribution Required)
//
// Copyright (c) 2026 GrandBIRDLizard.
// ALL rights reserved.

// Feature Toggles
#define ENABLE_BREATHING 1
#define ENABLE_OVERLAY   1
#define ENABLE_AUX       1


// Engine Selection

// SHAPE:
// 0 = Heart
// 1 = Circle

// OVERLAY:
// 0 = None
// 1 = Sigil
// 2 = Spiral

// AUX:
// 0 = None
// 1 = Heart Pulse
// 2 = Black Hole Drift

#define SHAPE_HEART         0
#define SHAPE_CIRCLE        1

#define OVERLAY_NONE        0
#define OVERLAY_SIGIL       1
#define OVERLAY_SPIRAL      2

#define AUX_NONE            0
#define AUX_HEART_PULSE     1
#define AUX_BLACK_HOLE      2

#define SHAPE_TYPE          SHAPE_HEART
#define OVERLAY_TYPE        OVERLAY_NONE
#define AUX_TYPE            AUX_NONE


// Shared space for shapes

// Shared transform for all shapes/effects.
// Everything below operates in this local coordinate system.


#define SHAPE_SCALE         0.22
#define SHAPE_OFFSET        vec2(0.0, -0.10)

#define BREATH_SPEED        1.35
#define BREATH_STRENGTH     0.085


// SHAPE SETTINGS

#define HEART_Y_OFFSET      0.015
#define CIRCLE_RADIUS       0.55


// OVERLAY

#define SIGIL_NODE_COUNT        7
#define SIGIL_RADIUS            0.75
#define SIGIL_RING_THICKNESS    0.025
#define SIGIL_ROTATION_SPEED    0.40

#define SPIRAL_ARM_DENSITY      1.0
#define SPIRAL_SWIRL_STRENGTH   18.0
#define SPIRAL_SCROLL_SPEED     2.00
#define SPIRAL_DOT_COUNT        500


// AUXILIARY

#define HEART_PULSE_PERIOD      30.0
#define HEART_PULSE_THICKNESS   0.050
#define HEART_PULSE_SOFTNESS    0.020
#define HEART_PULSE_RANGE       1.5

#define BLACK_HOLE_PARTICLES    200


// COLORS
// Replace per theme/preset as desired.


const vec3 SHAPE_CORE    = vec3(255, 0, 0);  // <- Crimson OR |Pine green:(0.12, 0.42, 0.25)|
const vec3 SHAPE_GLOW    = vec3(0.75, 0.40, 0.10);  // <- Light yellow OR |Dark yellow/orange glow:(0.55, 0.32, 0.08)|

const vec3 OVERLAY_COLOR = vec3(0.86, 0.78, 0.98); //OR  |White: (0.72, 0.82, 0.76)|
const vec3 AUX_COLOR     = vec3(0.55, 0.38, 0.88); // //OR  |White: (0.78, 0.90, 0.84)|


// UTILS

float hash(vec2 p)
{
    return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453);
}


// DISTANCE FIELDS

float heartSDF(vec2 p)
{
    p.y += HEART_Y_OFFSET;
    p.x = abs(p.x);

    // Upper lobes
    if (p.y + p.x > 1.0)
    {
        vec2 q = p - vec2(0.25, 0.75);
        return length(q) - sqrt(2.0) * 0.25;
    }

    // Lower point
    vec2 q1 = p - vec2(0.0, 1.0);
    vec2 q2 = p - 0.5 * max(p.x + p.y, 0.0);

    float d = sqrt(min(dot(q1, q1), dot(q2, q2)));
    return d * sign(p.x - p.y);
}

float circleSDF(vec2 p)
{
    return length(p) - CIRCLE_RADIUS;
}


// SHAPE DISPATCH

float shapeDistance(vec2 p)
{
#if SHAPE_TYPE == SHAPE_HEART
    return heartSDF(p);
#elif SHAPE_TYPE == SHAPE_CIRCLE
    return circleSDF(p);
#else
    return circleSDF(p);
#endif
}


// SHAPE RENDER HELPERS

float shapeFill(float d)
{
    float aa = max(fwidth(d), 0.0015);
    return 1.0 - smoothstep(-aa, aa, d);
}

float shapeBloom(float d)
{
    float ad = abs(d);

    float tight  = exp(-28.0 * ad);
    float medium = exp(-11.0 * ad);
    float wide   = exp(-4.5 * ad);

    return tight * 0.55
         + medium * 0.30
         + wide * 0.15;
}


// OVERLAY ENGINE

float ringMask(vec2 p, float r, float t)
{
    float d = abs(length(p) - r);
    float aa = max(fwidth(d), 0.0015);
    return 1.0 - smoothstep(t - aa, t + aa, d);
}

float sigilOverlay(vec2 p)
{
    float rot = iTime * SIGIL_ROTATION_SPEED;
    float c = cos(rot);
    float s = sin(rot);

    p = mat2(c, -s, s, c) * p;

    float ring = ringMask(p, SIGIL_RADIUS, SIGIL_RING_THICKNESS);

    float nodes = 0.0;

    for (int i = 0; i < SIGIL_NODE_COUNT; i++)
    {
        float a = 6.2831853 * float(i) / float(SIGIL_NODE_COUNT);
        vec2 q = p - vec2(cos(a), sin(a)) * SIGIL_RADIUS;
        nodes += 1.0 - smoothstep(0.035, 0.055, length(q));
    }

    return clamp(ring + nodes * 0.5, 0.0, 1.0);
}

float spiralOverlay(vec2 p)
{
    float r = length(p);
    float a = atan(p.y, p.x);

    float swirl = a + SPIRAL_SWIRL_STRENGTH * r - iTime * SPIRAL_SCROLL_SPEED;
    float arms = abs(sin(swirl * SPIRAL_ARM_DENSITY));

    float band = exp(-2.8 * r) * pow(arms, 6.0);

    float dots = 0.0;

    for (int i = 0; i < SPIRAL_DOT_COUNT; i++)
    {
        float fi = float(i);
        float t = fract(fi / float(SPIRAL_DOT_COUNT) + iTime * 0.05);
        float rr = 0.15 + t * 1.05;
        float aa = fi * 0.9 + rr * 8.0;

        vec2 q = p - vec2(cos(aa), sin(aa)) * rr;
        dots += 1.0 - smoothstep(0.015, 0.030, length(q));
    }

    return clamp(band * 0.8 + dots * 0.9, 0.0, 1.0);
}

float overlayMask(vec2 p)
{
#if OVERLAY_TYPE == OVERLAY_SIGIL
    return sigilOverlay(p);
#elif OVERLAY_TYPE == OVERLAY_SPIRAL
    return spiralOverlay(p);
#else
    return 0.0;
#endif
}


// AUXILIARY ENGINE

float heartPulseAux(float d)
{
    float cycle = fract(iTime / HEART_PULSE_PERIOD);
    float radius = cycle * HEART_PULSE_RANGE;

    float wave = 1.0 - smoothstep(
        HEART_PULSE_THICKNESS,
        HEART_PULSE_THICKNESS + HEART_PULSE_SOFTNESS,
        abs(abs(d) - radius)
    );

    return wave * (1.0 - cycle);
}

float blackHoleAux(vec2 p)
{
    float accum = 0.0;

    for (int i = 0; i < BLACK_HOLE_PARTICLES; i++)
    {
        float fi = float(i);

        float seed1 = hash(vec2(fi, 11.0));
        float seed2 = hash(vec2(fi, 29.0));

        float life = fract(seed1 + iTime * (0.06 + seed2 * 0.05));
        float r = mix(1.4, 0.08, life);

        float ang = fi * 2.39996323
                  + iTime * (0.7 + seed2 * 0.8)
                  + r * 8.0;

        vec2 q = p - vec2(cos(ang), sin(ang)) * r;

        float mote = 1.0 - smoothstep(0.015, 0.035, length(q));
        accum += mote * (1.0 - life);
    }

    return clamp(accum, 0.0, 1.0);
}

float auxMask(vec2 p, float d)
{
#if AUX_TYPE == AUX_HEART_PULSE
    return heartPulseAux(d);
#elif AUX_TYPE == AUX_BLACK_HOLE
    return blackHoleAux(p);
#else
    return 0.0;
#endif
}


// MAIN

void mainImage(out vec4 fragColor, in vec2 fragCoord)
{
    if (iResolution.y == 0.0)
        return;

    // Screen/terminal
    vec2 uv = fragCoord.xy / iResolution.xy;
    vec3 col = texture(iChannel0, uv).rgb;

    float lum = dot(col, vec3(0.299, 0.587, 0.114));
    float darkMask = 1.0 - smoothstep(0.04, 0.20, lum);


    // Shared local space
    vec2 p = uv - 0.5;

    float aspect = iResolution.x / iResolution.y;
    p.x *= aspect;

    // Universal positioning
    p -= SHAPE_OFFSET;

    // Universal scale
    p /= SHAPE_SCALE;

#if ENABLE_BREATHING
    float beat = pow(max(0.0, sin(iTime * BREATH_SPEED)), 6.0);
    p /= 1.0 + beat * BREATH_STRENGTH;
#endif


    // SHAPE ENGINE

    float d = shapeDistance(p);
    float fill = shapeFill(d);
    float glow = shapeBloom(d);

    // OVERLAY/AUX ENGINE
    float overlay = 0.0;
    float aux = 0.0;

#if ENABLE_OVERLAY
    overlay = overlayMask(p);
#endif

#if ENABLE_AUX
    aux = auxMask(p, d);
#endif

    // Composite
    col += SHAPE_GLOW
         * glow
         * 0.30
         * darkMask;

    col += SHAPE_CORE
         * fill
         * 0.22
         * darkMask;

    col += OVERLAY_COLOR
         * overlay
         * 0.18
         * darkMask;

    col += AUX_COLOR
         * aux
         * 0.22
         * darkMask;

    fragColor = vec4(col, 1.0);
}
