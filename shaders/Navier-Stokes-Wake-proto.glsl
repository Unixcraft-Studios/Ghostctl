// Ghostctl shader collection for use with ghostty 1.3.X+.
// Navier-Stokes-Wake Written by GrandBIRDLizard.
// Stateless Divergence-Free Kármán Vortex Street & Potential Inflow.
// BSD-3-Clause-v2 (Modified - Name Attribution Required)

// Copyright (c) 2026 GrandBIRDLizard.
// ALL rights reserved.

// ARCHITECTURE TOGGLES (Use 1 or 0 for GLSL preprocessor compliance)
// 0 = Fixed hollow bluff-body cylinder on the left with incoming laminar flow
// 1 = Dynamic smokey wake shedding directly behind the active terminal cursor
#define CURSOR_WAKE	0

#define FLOW_SPEED        0.22   // Freestream advection velocity (u)
#define VORTEX_LAMBDA     0.25   // Wavelength between shed vortex pairs
#define FLUID_OPACITY     0.42   // Master blend cap over dark terminal background
#define SMOKE_DETAIL      1.0    // 0.0 = smooth dye ribbons, 1.0 = wispy smokey tendrils

// FIXED CYLINDER & INCOMING REYNOLDS FLOW CONTROLS (Active when CURSOR_WAKE == 0)
#define SHOW_CYLINDER     1      // 1 = Render hollow glowing cylinder + inflow, 0 = Wake only
#define SHOW_INFLOW       1      // 1 = Render laminar streamlines (rho * u / mu), 0 = Off
#define CYL_RADIUS        0.038  // Hollow cylinder radius
#define CYL_THICKNESS     0.0022 // Crisp outline stroke width
#define CYL_GLOW_STRENGTH 0.65   // Bloom intensity around the cylinder ring

// CFD Vorticity & Inflow Palette
const vec3 VORTEX_POS_COLOR = vec3(0.95, 0.34, 0.14); // +Vorticity (Warm Red/Orange)
const vec3 VORTEX_NEG_COLOR = vec3(0.14, 0.48, 0.92); // -Vorticity (Cool Cobalt Blue)
const vec3 INFLOW_COLOR     = vec3(0.45, 0.78, 0.96); // Laminar freestream streamlines
const vec3 CYL_RING_COLOR   = vec3(0.65, 0.88, 1.00); // Hollow cylinder core & bloom tint

// Lightweight branchless value noise for smokey filament breakup
float hash21(vec2 p) {
    p = fract(p * vec2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

float valueNoise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + vec2(1.0, 0.0));
    float c = hash21(i + vec2(0.0, 1.0));
    float d = hash21(i + vec2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    // Ghostty 1.3.x stability guard
    if (iResolution.y == 0.0) return;

    vec2 uv = fragCoord.xy / iResolution.xy;
    vec4 baseTex = texture(iChannel0, uv);
    vec3 finalColor = baseTex.rgb;
    float originalAlpha = baseTex.a;

    // Aspect corrected coordinates so cylinders and eddies remain circular
    float aspect = iResolution.x / iResolution.y;
    vec2 p = vec2(uv.x * aspect, uv.y);

    // Protect terminal text legibility by masking fluid to dark background pixels
    float lum = dot(finalColor, vec3(0.299, 0.587, 0.114));
    float darkMask = 1.0 - smoothstep(0.05, 0.22, lum);

    // Anchor obstacle either at left tunnel entrance or at live Ghostty cursor center
    #if CURSOR_WAKE == 1
        vec2 cursorCenterPx = iCurrentCursor.xy + vec2(iCurrentCursor.z * 0.5, -iCurrentCursor.w * 0.5);
        vec2 obsPos = vec2((cursorCenterPx.x / iResolution.x) * aspect, cursorCenterPx.y / iResolution.y);
    #else
        vec2 obsPos = vec2(0.15 * aspect, 0.50);
    #endif

    vec2 rel = p - obsPos;
    float distFromObs = length(rel);

    // 1. INCOMING LAMINAR FLOW (Speed over Density & Viscosity -> Re = u*D/nu)
    #if CURSOR_WAKE == 0 && SHOW_CYLINDER == 1 && SHOW_INFLOW == 1
        float r2Cyl = max(dot(rel, rel), 0.0001);
        // Exact 2D potential-flow streamfunction: parts cleanly around r = CYL_RADIUS
        float psiIn = rel.y * (1.0 - (CYL_RADIUS * CYL_RADIUS) / r2Cyl);

        // Keep streamlines strictly outside the hollow cylinder and upstream/alongside it
        float outsideCyl = smoothstep(CYL_RADIUS - 0.001, CYL_RADIUS + 0.004, distFromObs);
        float upstreamMask = smoothstep(0.14, -0.02, rel.x) * smoothstep(-0.35 * aspect, -0.05, rel.x);
        float verticalBand = exp(-(rel.y * rel.y) / 0.032);

        // Streamline bands + moving momentum tracer pulses
        float streamBands = pow(0.5 + 0.5 * cos(psiIn * 145.0), 4.0);
        float flowPackets = 0.55 + 0.45 * sin((rel.x - iTime * FLOW_SPEED * 1.45) * 38.0 - abs(psiIn) * 14.0);

        // Subtle viscous boundary-layer highlight hugging the cylinder shoulders
        float boundaryShear = exp(-abs(distFromObs - CYL_RADIUS) * 95.0) * smoothstep(0.03, -0.02, rel.x);

        float inflowIntensity = (streamBands * flowPackets * 0.55 + boundaryShear * 0.45)
                              * outsideCyl * upstreamMask * verticalBand;

        finalColor = mix(finalColor, INFLOW_COLOR, clamp(inflowIntensity, 0.0, 1.0) * darkMask * 0.48);
    #endif

    // 2. DIVERGENCE-FREE KÁRMÁN VORTEX STREET & SMOKEY SHEDDING TAILS
    float uPhase = (iTime * FLOW_SPEED) / VORTEX_LAMBDA;
    float kBase = floor(rel.x / VORTEX_LAMBDA - uPhase);

    float posVorticity = 0.0;
    float negVorticity = 0.0;
    vec2 totalVelocity = vec2(0.0);

    for (int j = -1; j <= 1; j++) {
        float k = kBase + float(j);

        // Alternating +1.0 / -1.0 spin for upper and lower vortex rows
        float sgn = cos(k * 3.14159265);
        float xVortex = (k + uPhase) * VORTEX_LAMBDA;

        // Smooth separation off the cylinder shoulders and viscous dissipation downstream
        float spawnMask = smoothstep(0.005, 0.075, xVortex);
        float decayMask = exp(-max(xVortex, 0.0) * 0.95);

        // Cross stream staggered Strouhal street & viscous core spreading
        float yVortex = sgn * 0.028 * smoothstep(0.0, 0.13, xVortex);
        float coreRadius = 0.024 + 0.024 * clamp(xVortex, 0.0, 1.3);

        vec2 d = rel - vec2(xVortex, yVortex);
        float r2 = dot(d, d);

        // Symmetric Lamb-Oseen rotational core for divergence free curl velocity
        float coreOmega = exp(-r2 / (coreRadius * coreRadius)) * spawnMask * decayMask;
        totalVelocity += vec2(-d.y, d.x) * (sgn * coreOmega) * 2.6;

        // Asymmetric trailing tail metric: stretches & curves upstream (d.x < 0.0)
        float isTail = step(d.x, 0.0);
        float tailLag = clamp(-d.x, 0.0, VORTEX_LAMBDA * 1.45);
        float dxTail = mix(d.x, d.x * 0.40, isTail);
        float dyTail = (d.y + sgn * 0.016 * sin(tailLag * 19.0)) * 1.15;
        float tailR2 = dxTail * dxTail + dyTail * dyTail;

        float tailEnvelope = exp(-tailR2 / (coreRadius * coreRadius * 1.35)) * spawnMask * decayMask;
        float combinedEnergy = mix(coreOmega, tailEnvelope, 0.68);

        posVorticity += max(sgn, 0.0) * combinedEnergy;
        negVorticity += max(-sgn, 0.0) * combinedEnergy;
    }

    // Advect smoke filaments along the divergence-free rotational velocity field
    vec2 advectedCoord = rel - totalVelocity * 0.19 - vec2(iTime * FLOW_SPEED * 0.65, 0.0);
    float smokeNoise = valueNoise(advectedCoord * 26.0) * 0.65
                     + valueNoise(advectedCoord * 54.0 + vec2(1.7, -2.3)) * 0.35;

    // Combine spiral curl ribbons with turbulent smoke wisps
    float spiralRibbon = 0.5 + 0.5 * sin((rel.y - totalVelocity.y * 0.24) * 58.0 + smokeNoise * 4.5);
    float wispySmoke = mix(spiralRibbon, spiralRibbon * (0.45 + 0.85 * smokeNoise), SMOKE_DETAIL);

    float wakeEnvelope = smoothstep(0.0, 0.075, rel.x) * exp(-max(rel.x, 0.0) * 0.78);
    float crossEnvelope = exp(-(rel.y * rel.y) / (0.013 + max(rel.x, 0.0) * 0.048));

    float posWeight = clamp(posVorticity * 1.45, 0.0, 1.0);
    float negWeight = clamp(negVorticity * 1.45, 0.0, 1.0);

    vec3 fluidColor = (VORTEX_POS_COLOR * posWeight + VORTEX_NEG_COLOR * negWeight) * (0.42 + 0.78 * wispySmoke);
    float fluidMask = clamp((posWeight + negWeight) * wakeEnvelope * crossEnvelope, 0.0, 1.0);

    finalColor = mix(finalColor, fluidColor, fluidMask * darkMask * FLUID_OPACITY);

    // 3. HOLLOW BLUFF-BODY CYLINDER WITH RADIAL BLOOM
    #if SHOW_CYLINDER == 1 && CURSOR_WAKE == 0
        float ringDist = abs(distFromObs - CYL_RADIUS);

        // Hollow Ring Outline 
        float ringCore = 1.0 - smoothstep(CYL_THICKNESS * 0.35, CYL_THICKNESS, ringDist);

        // Dual exponential bloom around ghe cylinder outline
        float innerBloom = exp(-ringDist * 75.0) * 0.55;
        float outerBloom = exp(-ringDist * 20.0) * 0.22;

        // Subtle stagnation highlight on the upstream leading edge (rel.x < 0.0)
        float stagnationBoost = 1.0 + 0.35 * smoothstep(0.01, -CYL_RADIUS, rel.x);

        float totalCylGlow = (ringCore + (innerBloom + outerBloom) * CYL_GLOW_STRENGTH) * stagnationBoost;
        finalColor += CYL_RING_COLOR * totalCylGlow * darkMask * 0.75;
    #endif

    fragColor = vec4(finalColor, originalAlpha);
}


