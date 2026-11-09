#version 460 core

#include <flutter/runtime_effect.glsl>

// Experimental distance-field morph: renders the zero level set of a weighted
// mix of up to three glyph fields, plus style terms. Same code for every pair.
// Three fields let an interrupted transition continue from the visible shape
// without rebuilding a field on the CPU.

uniform vec2 uSize;      // logical size of the icon box
uniform vec3 uWeights;   // weights of fields A, B, C (may extrapolate)
uniform float uBell;     // 0 at endpoints, 1 mid-transition
uniform float uInflate;  // em
uniform float uSoft;     // em
uniform float uScale;    // glyph scale (scale dip)
uniform float uPad;      // field padding around the em box, em
uniform float uRange;    // encoded distance range, em
uniform float uDpr;      // device pixel ratio
uniform vec4 uColor;     // premultiplied
uniform sampler2D uA;
uniform sampler2D uB;
uniform sampler2D uC;

out vec4 fragColor;

float decode(vec4 c) {
  float q = (c.r * 255.0 * 256.0 + c.g * 255.0) / 65535.0;
  return (q - 0.5) * 2.0 * uRange;
}

float field(vec2 uv) {
  float d = uWeights.x * decode(texture(uA, uv)) +
            uWeights.y * decode(texture(uB, uv));
  if (uWeights.z != 0.0) {
    d += uWeights.z * decode(texture(uC, uv));
  }
  return d - uInflate * uBell;
}

void main() {
  vec2 p = FlutterFragCoord().xy / uSize;
  p = 0.5 + (p - 0.5) / uScale;
  vec2 uv = (p + uPad) / (1.0 + 2.0 * uPad);
  // One device pixel, in em and in field uv.
  float emPerPixel = 1.0 / (uSize.x * uScale * uDpr);
  float uvPerPixel = emPerPixel / (1.0 + 2.0 * uPad);
  float d = field(uv);
  // Gradient of the blended field per device pixel (forward differences;
  // derivatives are not available in SkSL). A blend of distance fields is
  // not a distance field; normalising keeps edges crisp and stops flat
  // regions from smearing into a glow.
  float gx = field(uv + vec2(uvPerPixel, 0.0)) - d;
  float gy = field(uv + vec2(0.0, uvPerPixel)) - d;
  float g = max(0.2 * emPerPixel, length(vec2(gx, gy)));
  float px = d / g;
  float width = 1.0 + uSoft * uSize.x * uDpr * uBell;
  float alpha = clamp(0.5 - px / width, 0.0, 1.0);
  fragColor = uColor * alpha;
}
