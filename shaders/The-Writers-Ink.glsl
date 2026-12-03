// Ghostctl Shader collection for Ghostty 1.3.X+
// Bleed/ink-Prototype.glsl
// BSD-3-Clause-v2(Modified - Name Attribution Required)
   
//Copyright (c) 2026 GrandBIRDLizard.   
//ALL rights reserved.

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    vec2 uv = fragCoord / iResolution.xy;
    vec4 col = texture(iChannel0, uv);

    float timeSinceType = iTime - iTimeCursorChange;
    float bleedAge = clamp(timeSinceType / 1.8, 0.0, 1.0); // fades over 1.8s
    float bleedRadius = 0.008 * (1.0 - bleedAge); // shrinks as it "dries"

    // Sample neighbors to find bright pixels
    float inkBleed = 0.0;
    int samples = 8;
    for (int i = 0; i < samples; i++) {
        float angle = float(i) * 3.14159 * 2.0 / float(samples);
        vec2 offset = vec2(cos(angle), sin(angle)) * bleedRadius;
        vec4 neighbor = texture(iChannel0, uv + offset);
        float neighborLum = dot(neighbor.rgb, vec3(0.299, 0.587, 0.114));
        inkBleed = max(inkBleed, neighborLum);
    }

    // Blend original, bleed halo, and fade
    float bleedStrength = inkBleed * (1.0 - bleedAge) * 0.75;
    vec3 inkColor = col.rgb + bleedStrength * vec3(0.45, 0.02, 0.08); // Cool-Ink[0.1, 0.15, 0,3]
                                        // vec3(0.45, 0.02, 0.08); // Crimson-Red
    fragColor = vec4(inkColor, col.a);
}
