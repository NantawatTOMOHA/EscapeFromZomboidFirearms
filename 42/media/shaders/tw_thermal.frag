#version 330

// Thermal scope image of Tarkov (Hidden/ThermalVision of the SPT bundles, read
// from its bytecode): u = sat(sat(L*MainTexColorCoef)*fade + Minimum/2 -
// RampShift/(1-RampShift)), colour = ramp(u); noise sqrt(c^2 + n*k). L is the
// heat buffer (warm bodies and sources) or, for the cold world, the scene
// brightness (Tarkov weights) times ENV and the automatic gain. The scope
// camera's chromatic aberration as in tw_nightvision.frag (Tarkov's
// Hidden/ChromaticAberration: radial, clean at the lens centre).

uniform sampler2D WorldTex;
uniform sampler2D HeatTex;
uniform sampler2D RampTex;
uniform sampler2D NoiseTex;
uniform vec2 WorldSize;
uniform vec3 MapX;
uniform vec3 MapY;
uniform vec4 Cone;
// Optional conservative view-cone early-out: x = angular margin (rad), y = rise levels, z > 0.5 enables clip.
uniform vec4 ConeClip;
uniform vec4 Thermal;
uniform vec4 Input;
// Light is no heat: the scene term saturates softly at EnvCap, below the coldest body.
uniform float EnvCap;
uniform vec4 Pixel;
uniform vec4 Viewport;
uniform vec4 Bloom;
// Lens: centre (texels, the viewer), diameter (texels), aberration shift S.
uniform vec4 Lens;

in vec4 vColor;
in vec2 vUV1;

float sat(float x)
{
    return clamp(x, 0.0, 1.0);
}

float hash(vec2 p)
{
    return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453);
}

bool inClipCone(vec2 world)
{
    vec2 p0 = world - Cone.xy;
    if (dot(p0, p0) < 12.25)
    {
        return true;
    }
    float limit = Cone.w + ConeClip.x;
    if (limit >= 3.14159265)
    {
        return true;
    }
    vec2 axis = vec2(cos(Cone.z), sin(Cone.z));
    float cosLimit = cos(limit);
    if (dot(p0, axis) >= length(p0) * cosLimit)
    {
        return true;
    }
    if (ConeClip.y > 0.0)
    {
        vec2 dv = vec2(3.0 * ConeClip.y);
        vec2 p1 = p0 + dv;
        if (dot(p1, p1) < 12.25 || dot(p1, axis) >= length(p1) * cosLimit)
        {
            return true;
        }
        float den = dv.x * axis.y - dv.y * axis.x;
        if (abs(den) > 1e-6)
        {
            float s = -(p0.x * axis.y - p0.y * axis.x) / den;
            if (s > 0.0 && s <= 1.0 && dot(p0 + s * dv, axis) > 0.0)
            {
                return true;
            }
        }
    }
    return false;
}

float inputAt(vec2 texel)
{
    vec2 uv = texel / WorldSize;
    vec3 c = texture2D(WorldTex, uv).rgb;
    float env = dot(c, vec3(0.22, 0.707, 0.071)) * Input.x * Input.y;
    if (EnvCap > 0.0)
    {
        env = EnvCap * (1.0 - exp(-env / EnvCap));
    }
    float body = texture2D(HeatTex, uv).r * 4.0;
    return max(env, body);
}

vec3 thermal(vec2 texel)
{
    float v = inputAt(texel);
    vec2 w = vec2(dot(MapX, vec3(texel, 1.0)), dot(MapY, vec3(texel, 1.0)));
    float fade = sqrt(sqrt(min(1.0, exp(-length(w - Cone.xy) * Thermal.w))));
    float s = Thermal.z;
    float u = sat(sat(v * Thermal.x) * fade + Thermal.y * 0.5 - s / (1.0 - s));
    return texture2D(RampTex, vec2(u, 0.5)).rgb;
}

vec3 image(vec2 texel)
{
    vec3 c = thermal(texel);
    if (Lens.w * Lens.z * 0.5 < 0.5)
    {
        return c;
    }
    vec2 d = texel - Lens.xy;
    float r = length(d) / Lens.z;
    vec2 k = (r > 0.5 ? d * (0.5 / r) : d) * Lens.w;
    vec3 a = thermal(texel - k), a2 = thermal(texel - 0.5 * k);
    vec3 b = thermal(texel + k), b2 = thermal(texel + 0.5 * k);
    vec3 fringe = 0.666 * vec3(a.r + 0.5 * a2.r, 0.5 * (c.g + a2.g + b2.g), b.b + 0.5 * b2.b);
    float w = max(0.0, 1.0 - 4.0 * r * r);
    return mix(fringe, c, w * w);
}

vec3 bloomAxis(vec2 texel, vec2 d)
{
    vec2 h = d * 0.5;
    return max(thermal(texel + h) - Bloom.y, 0.0)
         + max(thermal(texel + d) - Bloom.y, 0.0)
         + max(thermal(texel - h) - Bloom.y, 0.0)
         + max(thermal(texel - d) - Bloom.y, 0.0);
}

void main()
{
    vec2 texel = gl_FragCoord.xy;
    if (ConeClip.z > 0.5)
    {
        vec2 world = vec2(dot(MapX, vec3(texel, 1.0)), dot(MapY, vec3(texel, 1.0)));
        if (!inClipCone(world))
        {
            gl_FragColor = vec4(0.0, 0.0, 0.0, 1.0);
            return;
        }
    }
    float seed = Input.w;
    vec3 col = image(texel);
    // ScopeEffectsData.BloomOptimized: the bright part (over Threshold) blurred
    // over BlurSize and added with Intensity.
    if (Bloom.x > 0.0 && Bloom.z > 0.5)
    {
        vec2 d0 = vec2(0.92387953, 0.38268343) * Bloom.z;
        vec2 d1 = vec2(0.38268343, 0.92387953) * Bloom.z;
        vec2 d2 = vec2(-0.38268343, 0.92387953) * Bloom.z;
        vec2 d3 = vec2(-0.92387953, 0.38268343) * Bloom.z;
        vec3 glow = bloomAxis(texel, d0) + bloomAxis(texel, d1) + bloomAxis(texel, d2) + bloomAxis(texel, d3);
        col += glow / 16.0 * Bloom.x;
    }
    // PixelationUtilities: BlockCount blocks over the view height, mixed by Alpha.
    if (Pixel.x > 0.0 && Pixel.y > 0.0)
    {
        float block = Viewport.w / Pixel.x;
        vec2 snapped = (floor((texel - Viewport.xy) / block) + 0.5) * block + Viewport.xy;
        col = mix(col, image(snapped), sat(Pixel.y));
    }
    // Noise pass: sqrt(c^2 + n * NoiseIntensity * 0.785), a new offset every scope frame.
    if (Input.z > 0.0)
    {
        vec2 offset = vec2(hash(vec2(seed, 1.0)), hash(vec2(seed, 2.0))) * 512.0;
        float n = texture2D(NoiseTex, (gl_FragCoord.xy - Viewport.xy + offset) / 512.0).a;
        col = sqrt(col * col + n * Input.z);
    }
    gl_FragColor = vec4(col, 1.0);
}
