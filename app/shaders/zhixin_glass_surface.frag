#version 460 core
precision highp float;

// 液态玻璃的切面：内阴影、加色高光与暗色轮廓，按像素法线逐点计算。
//
// 参数与构成取自参考实现 liquid_glass_renderer 的 FakeGlass 着色器
// （MIT，Tim Lehmann）；形状求的是 Flutter 超椭圆（RSuperellipse）的有符号距离，
// 参数由 Dart 侧照 round_superellipse_param.cc 算出后传进来，因此与裁剪边重合。
// 两档 uPass：内阴影只输出黑色与透明度，画在面层换算之前，因此只压透射光；
// 高光输出加色光。外缘的暗色轮廓仍由 Skia 描边，不在这里画。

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
// 超椭圆几何：两轴的次数与弧张角、圆心、半轴与弧半径，见 ZhixinGlassSurface.rseParameters。
uniform vec4 uRseDegreeAndSpans;
uniform vec4 uRseCircleCenters;
uniform vec4 uRseSemiAxisAndRadii;
// 形状中心在画布里的位置：轮廓那一遍画在放大一圈的画布上，中心仍是原形状的中心。
// 放在最后，与 Dart 侧 setFloat 的下标顺序一致。
uniform vec2 uOrigin;

out vec4 fragColor;

// 圆角矩形的有符号距离：形状内为负。
float sdRoundedBox(vec2 p, vec2 halfSize, float radius) {
  vec2 q = abs(p) - halfSize + vec2(radius);
  return length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - radius;
}

// 单位超椭圆 |x|^n + |y|^n = 1 的一阶距离 F / |grad F|，贴近轮廓时误差小于 0.03。
float sdSuperellipseArc(vec2 p, float n) {
  p = abs(p) + vec2(1e-6);
  float s = pow(p.x, n) + pow(p.y, n);
  float f = pow(s, 1.0 / n) - 1.0;
  vec2 gradient =
      vec2(pow(p.x, n - 1.0), pow(p.y, n - 1.0)) *
      pow(s, 1.0 / n - 1.0);
  return f / max(length(gradient), 1e-3);
}

// 一个八分之一角的距离：落在圆弧段就用圆心与半径的精确距离，其余退回超椭圆弧。
float sdOctant(vec2 octant, float degree, float axis, float span,
    vec2 circleCenter, float circleRadius) {
  vec2 relative = octant - circleCenter;
  float deltaTheta = atan(relative.y, relative.x) - 0.78539816;
  deltaTheta = mod(deltaTheta + 3.14159265, 6.28318531) - 3.14159265;
  if (abs(deltaTheta) < abs(span)) {
    return length(relative) - circleRadius;
  }
  if (degree < 2.0) {
    return max(abs(octant).x - axis, abs(octant).y - axis);
  }
  return sdSuperellipseArc(octant / max(axis, 1e-4), degree) * axis;
}

// 形状是否走超椭圆距离场：圆角等于短边一半（胶囊、圆）时改走圆角矩形的精确解。
bool usesRoundedSuperellipse() {
  float limit = min(uSize.x, uSize.y) * 0.5;
  float radius = clamp(uRadius, 0.0, limit);
  return radius > 1e-4 && radius < limit - 1e-3;
}

// 接缝一侧那一套八分之一参数给出的距离，两套各算一次时用。
float octantField(vec2 position, bool topOctant) {
  vec2 local = abs(position);
  float c = uRseSemiAxisAndRadii.x - uRseSemiAxisAndRadii.y;
  if (topOctant) {
    return sdOctant(local + vec2(0.0, c), uRseDegreeAndSpans.x,
        uRseSemiAxisAndRadii.x, uRseDegreeAndSpans.z,
        uRseCircleCenters.xy, uRseSemiAxisAndRadii.z);
  }
  return sdOctant(vec2(local.y, max(local.x - c, 0.0)), uRseDegreeAndSpans.y,
      uRseSemiAxisAndRadii.y, uRseDegreeAndSpans.w,
      uRseCircleCenters.zw, uRseSemiAxisAndRadii.w);
}

// 45 度接缝到当前位置的有符号距离，0 就是接缝本身。
float seamOffset(vec2 position) {
  vec2 local = abs(position);
  return local.x - local.y - (uRseSemiAxisAndRadii.x - uRseSemiAxisAndRadii.y);
}

// Flutter 的超椭圆（Impeller 的对称 SDF）：每个八分之一由一段以对角线为心的
// 圆弧和一段朝边中点的超椭圆弧拼成，参数由 Dart 侧算好传进来。
//
// 两套八分之一参数在 45 度接缝上给出的距离并不相等：宽而扁的滑块上差约 0.27 个
// 逻辑像素。逐个像素在接缝上换用另一套，距离就有一个台阶，1.2 宽的高光走到接缝处
// 会先亮一下再消失，四个圆角各留下一个白点。接缝两侧各留一个逻辑像素，把两套
// 距离线性过渡；过渡只在贴着边的那一圈做，形状内部仍用各自的一套。
float sdRoundedSuperellipse(vec2 p, vec2 halfSize, float radius) {
  float seam = seamOffset(p);
  bool onTopOctant = seam < 0.0;
  float distance = octantField(p, onTopOctant);
  if (abs(seam) > 1.0 || abs(distance) > 8.0) return distance;
  float other = octantField(p, !onTopOctant);
  float t = smoothstep(-1.0, 1.0, seam);
  return onTopOctant ? mix(distance, other, t) : mix(other, distance, t);
}

float shapeDistance(vec2 position) {
  vec2 halfSize = uSize * 0.5;
  float radius = clamp(uRadius, 0.0, min(halfSize.x, halfSize.y));
  // 圆角等于短边一半就是胶囊或圆，圆角矩形求距离是精确的；超椭圆那套参数在
  // 这个退化情形下算不出圆弧，会画出断断续续的边。
  if (!usesRoundedSuperellipse()) {
    return sdRoundedBox(position, halfSize, radius);
  }
  return sdRoundedSuperellipse(position, halfSize, radius);
}

// 一个场在四个方向上的中心差分，取到单位法线。
vec2 unitGradient(float right, float left, float down, float up) {
  vec2 n = vec2(right - left, down - up);
  float len = length(n);
  return len > 0.0001 ? n / len : vec2(0.0, -1.0);
}

vec2 shapeGradient(vec2 position, float e) {
  vec2 dx = vec2(e, 0.0);
  vec2 dy = vec2(0.0, e);
  return unitGradient(shapeDistance(position + dx),
      shapeDistance(position - dx), shapeDistance(position + dy),
      shapeDistance(position - dy));
}

vec2 octantGradient(vec2 position, float e, bool topOctant) {
  vec2 dx = vec2(e, 0.0);
  vec2 dy = vec2(0.0, e);
  return unitGradient(octantField(position + dx, topOctant),
      octantField(position - dx, topOctant),
      octantField(position + dy, topOctant),
      octantField(position - dy, topOctant));
}

vec2 shapeNormal(vec2 position, float distance) {
  // 取样步长要比圆弧与超椭圆弧的接缝宽：两段弧在接缝处只是值相等，切线方向相差
  // 一小段，步长取半个物理像素时差分正好跨在接缝上，法线会突然转向光的方向，
  // 高光的 lobe 因此在一个像素上跳到最大，圆角 45 度处出现一个白点。步长取两个
  // 物理像素以上，差分把接缝两侧平均掉，法线连续，圆角上的高光平滑收尾。
  float e = max(uPixel * 2.0, 0.75);
  float seam = seamOffset(position);
  if (usesRoundedSuperellipse() && abs(seam) <= 1.0 && abs(distance) <= 8.0) {
    // 直接差分混合后的距离会多出一项沿接缝的梯度，法线被拽向接缝（实测 45 度
    // 处只有 30 度），圆角上的高光因此拱起一个包。这一圈里两套参数各求一次
    // 法线，再按同一个权重混合，法线沿圆角连续转过去。
    vec2 topNormal = octantGradient(position, e, true);
    vec2 sideNormal = octantGradient(position, e, false);
    float t = smoothstep(-1.0, 1.0, seam);
    return normalize(mix(topNormal, sideNormal, t));
  }
  return shapeGradient(position, e);
}

void main() {
  vec2 position = FlutterFragCoord().xy - uOrigin;
  float distance = shapeDistance(position);
  float inward = max(-distance, 0.0);
  float outwardPx = distance / uPixel;
  float inside = clamp(0.5 - outwardPx, 0.0, 1.0);

  vec2 normal = shapeNormal(position, distance);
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
    // 加色绘制也按预乘写：颜色与透明度同为这一份光，Skia 才认这个像素。
    float light = clamp(amount * inside, 0.0, 1.0);
    fragColor = vec4(vec3(light), light);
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
