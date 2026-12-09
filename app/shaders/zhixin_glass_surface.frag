#version 460 core
precision highp float;

// 液态玻璃的切面：内阴影、加色高光与暗色轮廓，按像素法线逐点计算。
//
// 参数与构成取自参考实现 liquid_glass_renderer 的 FakeGlass 着色器
// （MIT，Tim Lehmann），形状按圆角矩形求距离，三档 uPass 分别画内阴影、高光与
// 轮廓。内阴影只输出黑色与透明度，画在面层换算之前，因此只压透射光；高光输出
// 加色光，轮廓输出压在外缘的暗线。

#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uRadius;
// 一个物理像素对应的逻辑长度。
uniform float uPixel;
// 0 内阴影，1 高光，2 轮廓。
uniform float uPass;
uniform float uGlint;
uniform float uContour;
uniform float uBevel;
// 光的方向（单位向量），往下照。
uniform vec2 uLight;

out vec4 fragColor;

// 圆角矩形的有符号距离：形状内为负。
float sdRoundedBox(vec2 p, vec2 halfSize, float radius) {
  vec2 q = abs(p) - halfSize + vec2(radius);
  return length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - radius;
}

float shapeDistance(vec2 position) {
  vec2 halfSize = uSize * 0.5;
  float radius = clamp(uRadius, 0.0, min(halfSize.x, halfSize.y));
  return sdRoundedBox(position, halfSize, radius);
}

vec2 shapeNormal(vec2 position) {
  float e = max(uPixel * 0.5, 0.25);
  float dx =
      shapeDistance(position + vec2(e, 0.0)) -
      shapeDistance(position - vec2(e, 0.0));
  float dy =
      shapeDistance(position + vec2(0.0, e)) -
      shapeDistance(position - vec2(0.0, e));
  vec2 n = vec2(dx, dy);
  float len = length(n);
  return len > 0.0001 ? n / len : vec2(0.0, -1.0);
}

void main() {
  vec2 position = FlutterFragCoord().xy - uSize * 0.5;
  float distance = shapeDistance(position);
  float inward = max(-distance, 0.0);
  float outwardPx = distance / uPixel;
  float inside = clamp(0.5 - outwardPx, 0.0, 1.0);

  vec2 normal = shapeNormal(position);
  vec2 lightDir = normalize(uLight + vec2(0.00001));
  float facing = dot(normal, -lightDir);
  float tangency = abs(dot(normal, vec2(-lightDir.y, lightDir.x)));

  if (uPass < 0.5) {
    // 内阴影：沿光位移 6、深 16、方向性 0.5。
    float depth = 16.0;
    float offset = 6.0;
    float shift = offset * facing;
    float penumbra = 2.0 * max(shift, 0.0);
    float leading = penumbra > 0.001 ? smoothstep(0.0, penumbra, inward) : 1.0;
    float falloff = 1.0 - smoothstep(0.0, depth, inward - shift);
    float wrapped = smoothstep(0.0, 1.0, facing * 0.5 + 0.5);
    float shadow = leading * falloff * mix(1.0, wrapped, 0.5) * uBevel;
    fragColor = vec4(0.0, 0.0, 0.0, clamp(shadow, 0.0, 1.0) * inside);
    return;
  }

  if (uPass < 1.5) {
    // 加色高光：1.2 宽的主线，同一条线 0.21 倍、铺到四倍宽的柔光。
    float glintWidth = 1.2;
    float profile =
        clamp(1.0 - inward / glintWidth, 0.0, 1.0) +
        0.21 * clamp(1.0 - inward / (glintWidth * 4.0), 0.0, 1.0);
    float lobe = clamp(1.0 - tangency, 0.0, 1.0);
    float amount = clamp(uGlint * 0.252 * lobe * profile, 0.0, 1.0) * 0.75;
    fragColor = vec4(vec3(amount * inside), 0.0);
    return;
  }

  // 暗色轮廓：只在外缘、方向性 0.77（两侧最重）。
  float contourWidthPx = max(0.75 / uPixel, 0.5);
  float band =
      smoothstep(contourWidthPx + 0.5, contourWidthPx - 0.5, outwardPx) *
      smoothstep(-0.5, 0.5, outwardPx);
  float strength = clamp(uContour, 0.0, 1.0) * mix(1.0, tangency, 0.77);
  fragColor = vec4(0.0, 0.0, 0.0, clamp(band * strength, 0.0, 1.0));
}
