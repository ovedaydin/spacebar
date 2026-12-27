import SceneKit

/// Every look in Space Mode is computed on the GPU, so there are no image files to ship.
/// All bodies of one kind share the same source: SceneKit compiles it once and each planet only
/// brings its own colors.
enum SpaceShaders {
    /// Passes the position on the unit sphere, in the world, and the body's center to the pixel shader.
    private static let geometry = """
    #pragma varyings
    float3 localPos;
    float3 worldPos;
    float3 center;
    float bodyRadius;
    #pragma body
    out.localPos = _geometry.position.xyz;
    out.worldPos = (scn_node.modelTransform * float4(_geometry.position.xyz, 1.0)).xyz;
    out.center = scn_node.modelTransform[3].xyz;
    out.bodyRadius = length(scn_node.modelTransform[0].xyz);
    """

    private static let noise = """
    float sm_hash(float3 p) {
        p = fract(p * 0.3183099 + float3(0.71, 0.113, 0.419));
        p *= 17.0;
        return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
    }
    float sm_noise(float3 x) {
        float3 i = floor(x);
        float3 f = fract(x);
        f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
        return mix(mix(mix(sm_hash(i), sm_hash(i + float3(1, 0, 0)), f.x),
                       mix(sm_hash(i + float3(0, 1, 0)), sm_hash(i + float3(1, 1, 0)), f.x), f.y),
                   mix(mix(sm_hash(i + float3(0, 0, 1)), sm_hash(i + float3(1, 0, 1)), f.x),
                       mix(sm_hash(i + float3(0, 1, 1)), sm_hash(i + float3(1, 1, 1)), f.x), f.y), f.z);
    }
    float sm_fbm(float3 p, int octaves) {
        float sum = 0.0, amp = 0.5, norm = 0.0;
        for (int i = 0; i < octaves; i++) {
            sum += amp * sm_noise(p);
            norm += amp;
            p = p * 2.03 + float3(11.3, 7.7, 3.1);
            amp *= 0.5;
        }
        return sum / norm;
    }
    float sm_craters(float3 p) {
        float3 i = floor(p), f = fract(p);
        float result = 0.0;
        for (int x = -1; x <= 1; x++) for (int y = -1; y <= 1; y++) for (int z = -1; z <= 1; z++) {
            float3 cell = float3(x, y, z);
            float h = sm_hash(i + cell);
            if (h < 0.45) continue;
            float3 at = cell + 0.5 + 0.35 * (float3(h, fract(h * 17.3), fract(h * 41.7)) - 0.5) - f;
            float size = 0.16 + 0.34 * fract(h * 7.1);
            float d = length(at) / size;
            result += (smoothstep(0.8, 1.0, d) - smoothstep(1.0, 1.35, d)) * 0.55 - (1.0 - smoothstep(0.35, 0.95, d)) * 0.5;
        }
        return result;
    }
    """

    // MARK: Planets

    private static let planetSurface = """
    #pragma arguments
    float style;
    float seed;
    float clock;
    float flash;
    float3 colorA;
    float3 colorB;
    float3 colorC;
    float3 air;
    #pragma declaration
    \(noise)
    #pragma body
    float3 p = normalize(in.localPos);
    float3 n = normalize(in.worldPos - in.center);
    float3 eye = (scn_frame.inverseViewTransform * float4(0, 0, 0, 1)).xyz;
    float3 v = normalize(eye - in.worldPos);
    float3 light = normalize(-in.center);
    float3 q = p * 2.1 + seed;
    float3 base = colorA;
    float height = 0.0, bump = 0.0, gloss = 0.0;
    float3 glow = float3(0.0);
    float3 holo = float3(0.0);

    if (style < 0.5) {            // rock with craters
        height = sm_fbm(q, 5);
        float pits = sm_craters(p * 3.1 + seed) + 0.5 * sm_craters(p * 7.3 + seed);
        base = mix(colorA, colorB, smoothstep(0.32, 0.66, height));
        base = mix(base, colorC, smoothstep(0.6, 0.8, sm_fbm(q * 2.6 + 4.0, 3)));
        base *= 0.86 + 0.42 * pits;
        bump = height * 0.55 + pits * 0.16;
    } else if (style < 1.5) {     // gas giant
        float wave = sm_fbm(float3(p.x * 2.2, p.y * 4.0, p.z * 2.2) + seed + clock * 0.012, 4);
        float band = p.y * 7.5 + (wave - 0.5) * 2.4;
        float b1 = 0.5 + 0.5 * sin(band * 1.7 + seed);
        float b2 = 0.5 + 0.5 * sin(band * 4.1 + seed * 2.0);
        base = mix(colorA, colorB, b1);
        base = mix(base, colorC, b2 * 0.45);
        float3 spot = normalize(float3(0.72, -0.32, 0.62));
        float d = length((p - spot) * float3(1.0, 2.1, 1.0));
        float swirl = 0.5 + 0.5 * sin(d * 34.0 - wave * 9.0);
        base = mix(base, colorC * (0.72 + 0.2 * swirl), 1.0 - smoothstep(0.2, 0.3, d));
        base *= 0.9 + 0.2 * wave;
    } else if (style < 2.5) {     // living world: seas, land, clouds
        height = sm_fbm(q * 0.95, 6);
        float land = smoothstep(0.505, 0.525, height);
        float3 sea = mix(colorA * 0.55, colorA, smoothstep(0.35, 0.51, height));
        float3 ground = mix(colorB, colorC, smoothstep(0.54, 0.68, height));
        ground = mix(ground, float3(0.9, 0.95, 1.0), smoothstep(0.78, 0.9, abs(p.y) + (height - 0.5) * 0.5));
        base = mix(sea, ground, land);
        gloss = (1.0 - land) * 0.9;
        bump = max(height - 0.515, 0.0) * 0.8;
        float cloud = smoothstep(0.52, 0.72, sm_fbm(float3(p.x, p.y * 1.7, p.z) * 2.6 + seed * 3.0 + clock * 0.018, 5));
        base = mix(base, float3(0.95), cloud * 0.85);
        gloss *= 1.0 - cloud;
    } else if (style < 3.5) {     // ice with cracks
        height = sm_fbm(q, 5);
        float crack = 1.0 - smoothstep(0.0, 0.055, abs(sm_fbm(q * 1.5 + 9.0, 4) - 0.5));
        float fine = 1.0 - smoothstep(0.0, 0.04, abs(sm_fbm(q * 3.6 + 2.0, 3) - 0.5));
        base = mix(colorA, colorB, smoothstep(0.35, 0.65, height));
        base = mix(base, colorC, max(crack, fine * 0.5) * 0.75);
        gloss = 0.5;
        bump = height * 0.3 - crack * 0.05;
    } else if (style < 4.5) {     // lava
        height = sm_fbm(q * 1.2, 5);
        float vein = 1.0 - smoothstep(0.0, 0.09, abs(sm_fbm(q * 1.35 + 5.0, 5) - 0.5));
        float pulse = 0.8 + 0.2 * sin(clock * 0.8 + height * 14.0);
        base = mix(colorA, colorB, height);
        glow = colorC * vein * vein * 2.6 * pulse;
        bump = height * 0.6 - vein * 0.1;
    } else {                      // uncharted: a survey hologram
        float lat = abs(fract(asin(clamp(p.y, -1.0, 1.0)) * 12.0 / 3.14159) - 0.5);
        float lon = abs(fract(atan2(p.z, p.x) * 12.0 / 3.14159) - 0.5);
        float edge = pow(1.0 - saturate(dot(n, v)), 2.0);
        float grid = max(1.0 - smoothstep(0.0, 0.05, lat), (1.0 - smoothstep(0.0, 0.05, lon)) * step(abs(p.y), 0.96));
        float scan = exp(-abs(fract(clock * 0.16 * (1.0 + style - 5.0) + seed) * 2.6 - 1.3 - p.y) * 9.0);
        float dust = sm_fbm(q * 1.4, 3);
        holo = colorA * (0.05 + 0.10 * dust + grid * 0.38 + edge * 0.75 + scan * (0.35 + 1.2 * (style - 5.0)));
    }

    // Shades slopes from the screen-space change in height: relief without extra noise lookups.
    if (bump != 0.0) {
        float3 dx = dfdx(in.worldPos), dy = dfdy(in.worldPos);
        // Fades out on small, far planets, where a pixel covers too much ground and slopes turn to noise.
        float scale = in.bodyRadius * 0.24 * (1.0 - smoothstep(0.004, 0.016, length(dfdx(p))));
        float hx = dfdx(bump) * scale, hy = dfdy(bump) * scale;
        float3 r1 = cross(dy, n), r2 = cross(n, dx);
        float det = dot(dx, r1);
        float3 slope = sign(det) * (hx * r1 + hy * r2);
        float3 bent = abs(det) * n - slope;
        if (length(bent) > 0.0) n = normalize(mix(n, normalize(bent), 0.85));
    }
    float sun = dot(n, light);
    float day = smoothstep(-0.10, 0.85, sun);
    float3 lit = base * (day * 1.02 + 0.02) + base * float3(0.10, 0.14, 0.26) * 0.35;
    float3 half_ = normalize(light + v);
    lit += gloss * pow(saturate(dot(n, half_)), 110.0) * 0.8 * day;
    float3 smooth_ = normalize(in.worldPos - in.center);
    float rim = pow(1.0 - saturate(dot(smooth_, v)), 3.2);
    lit += air * rim * (0.08 + 0.85 * smoothstep(-0.25, 0.7, dot(smooth_, light)));
    // A warm line where day turns to night.
    lit += air.zyx * 0.10 * exp(-pow(dot(smooth_, light) * 5.5, 2.0)) * step(0.01, dot(air, air));
    lit = style < 4.5 ? lit + glow : holo;
    _output.color = float4(lit + flash * float3(1.2, 1.5, 1.6), 1.0);
    """

    /// A soft halo just outside the planet's edge, brighter on the sunny side.
    private static let atmosphereSurface = """
    #pragma arguments
    float3 air;
    float shell;
    float strength;
    #pragma body
    float3 eye = (scn_frame.inverseViewTransform * float4(0, 0, 0, 1)).xyz;
    float3 ray = normalize(in.worldPos - eye);
    float3 toCenter = in.center - eye;
    float along = dot(toCenter, ray);
    float3 nearest = eye + ray * along;
    float planet = in.bodyRadius / shell;
    float b = length(nearest - in.center) / planet;
    float outside = saturate((shell - b) / (shell - 1.0));
    float halo = b < 1.0 ? pow(b, 14.0) * 0.55 : outside * outside * outside;
    float side = smoothstep(-0.55, 0.75, dot(normalize(nearest - in.center), normalize(-in.center)));
    _output.color = float4(air * halo * (0.07 + 0.85 * side) * strength, 0.0);
    """

    private static let ringSurface = """
    #pragma transparent
    #pragma arguments
    float seed;
    float inner;
    float3 colorA;
    float3 colorB;
    #pragma declaration
    \(noise)
    #pragma body
    float r = length(in.localPos.xz);
    float t = saturate((r - inner) / (1.0 - inner));
    float bands = sm_fbm(float3(t * 26.0 + seed, seed, 0.5), 4);
    float fine = sm_noise(float3(t * 130.0, seed, 2.0));
    float gap_ = smoothstep(0.0, 0.02, abs(t - 0.64) - 0.022);
    float alpha = smoothstep(0.0, 0.05, t) * (1.0 - smoothstep(0.93, 1.0, t)) * gap_ * smoothstep(0.22, 0.62, bands) * (0.72 + 0.28 * fine);
    float3 light = normalize(-in.center);
    // The planet's shadow falls across the ring.
    float3 rel = in.worldPos - in.center;
    float toward = dot(rel, light);
    float miss = length(rel - light * toward) / (in.bodyRadius * inner / 1.34);
    float shade = toward < 0.0 ? smoothstep(0.93, 1.06, miss) : 1.0;
    float3 tint = mix(colorA, colorB, bands) * (0.03 + 0.62 * shade);
    _output.color = float4(tint * alpha, alpha * 0.92);
    """

    // MARK: Sun

    private static let sunSurface = """
    #pragma arguments
    float clock;
    #pragma declaration
    \(noise)
    #pragma body
    float3 p = normalize(in.localPos);
    float3 n = normalize(in.worldPos - in.center);
    float3 eye = (scn_frame.inverseViewTransform * float4(0, 0, 0, 1)).xyz;
    float facing = saturate(dot(n, normalize(eye - in.worldPos)));
    float3 drift = float3(0.0, clock * 0.035, clock * 0.02);
    float warp = sm_fbm(p * 2.4 + drift, 3);
    float cells = sm_fbm(p * 6.5 + warp * 2.6 - drift * 1.6, 5);
    float fire = 1.0 - smoothstep(0.0, 0.16, abs(sm_fbm(p * 3.2 + warp * 1.7 + drift, 4) - 0.5));
    float heat = saturate(cells * 0.95 + fire * 0.45 - 0.12);
    float3 color = mix(float3(0.80, 0.13, 0.015), float3(1.0, 0.44, 0.07), smoothstep(0.2, 0.55, heat));
    color = mix(color, float3(1.0, 0.86, 0.48), smoothstep(0.55, 0.95, heat));
    color *= 0.62 + 0.75 * heat;
    color *= 0.6 + 0.75 * pow(facing, 0.6);
    color += float3(1.0, 0.36, 0.06) * pow(1.0 - facing, 2.5) * 0.9;
    _output.color = float4(color * 1.22, 1.0);
    """

    private static let coronaSurface = """
    #pragma arguments
    float clock;
    float core;
    #pragma declaration
    \(noise)
    #pragma body
    float2 c = in.localPos.xy * 2.0;
    float r = length(c);
    float2 dir = c / max(r, 0.0001);
    float rays = sm_fbm(float3(dir * 3.4, clock * 0.05), 4);
    float wisps = sm_fbm(float3(dir * 9.0, r * 2.0 - clock * 0.08), 3);
    float d = max(0.0, r - core * 0.96) / (1.0 - core);
    float reach = 0.55 + 0.9 * rays;
    float glow = exp(-d * 8.5 / reach) * 0.85 + exp(-d * 2.6) * 0.16 * (0.5 + wisps);
    glow *= 1.0 - smoothstep(0.55, 1.0, r);
    float3 tint = mix(float3(1.0, 0.72, 0.34), float3(1.0, 0.28, 0.08), saturate(d * 2.6));
    _output.color = float4(tint * glow, 0.0);
    """

    /// The disk's fuel gauge around the sun: the bright part is used, the faint part is free.
    private static let gaugeSurface = """
    #pragma arguments
    float used;
    float inner;
    #pragma body
    float r = length(in.localPos.xz);
    float t = (r - inner) / (1.0 - inner);
    float turn = fract(atan2(in.localPos.x, in.localPos.z) / 6.2831853 + 1.0);
    float tick = smoothstep(0.42, 0.46, abs(fract(turn * 60.0) - 0.5));
    float edge = smoothstep(0.0, 0.12, t) * (1.0 - smoothstep(0.88, 1.0, t));
    float isUsed = 1.0 - smoothstep(used, used + 0.0015, turn);
    float3 color = mix(float3(0.10, 0.42, 0.55) * 0.5, float3(1.0, 0.52, 0.16) * 1.35, isUsed);
    color += float3(1.0, 0.9, 0.7) * 1.6 * exp(-abs(turn - used) * 700.0);
    _output.color = float4(color * edge * (0.35 + 0.65 * tick), 0.0);
    """

    // MARK: Junk

    private static let junkSurface = """
    #pragma arguments
    float state;
    float clock;
    #pragma body
    float3 base = _output.color.rgb;
    float3 eye = (scn_frame.inverseViewTransform * float4(0, 0, 0, 1)).xyz;
    // Flat facets: the face's own direction, from how its position changes across the screen.
    float3 n = normalize(cross(dfdx(in.worldPos), dfdy(in.worldPos)));
    float3 v = normalize(eye - in.worldPos);
    if (dot(n, v) < 0.0) n = -n;
    float3 toSun = normalize(-in.worldPos);
    float day = saturate(dot(n, toSun));
    float fill = saturate(dot(n, v));
    float shine = pow(saturate(dot(n, normalize(toSun + v))), 24.0);
    float3 lit = base * (day * 1.0 + fill * 0.26 + 0.06) + shine * 0.45;
    float rim = pow(1.0 - fill, 2.0);
    if (state > 2.5) {          // pointed at
        lit = lit * 1.35 + float3(0.35, 0.75, 1.0) * (0.12 + rim * 0.9);
    } else if (state > 1.5) {   // locked
        lit = lit * 0.45 + float3(0.35, 0.42, 0.55) * rim * 0.35;
    } else if (state > 0.5) {   // targeted
        float pulse = 0.75 + 0.25 * sin(clock * 3.2);
        lit = lit * 0.95 + float3(1.0, 0.42, 0.10) * (0.10 + rim * 1.15) * pulse;
    }
    _output.color = float4(lit, 1.0);
    """

    // MARK: Effects

    private static let shockSurface = """
    #pragma arguments
    float progress;
    float3 tint;
    #pragma body
    float r = length(in.localPos.xy) * 2.0;
    float front = progress * 0.9;
    float ring = exp(-pow((r - front) * 16.0, 2.0)) * (1.0 - progress);
    float core = exp(-r * r * (16.0 + progress * 60.0)) * pow(1.0 - progress, 3.0) * 1.6;
    _output.color = float4(tint * ring * 1.6 + float3(1.0, 0.95, 0.85) * core, 0.0) * (1.0 - smoothstep(0.85, 1.0, r));
    """

    private static let beamSurface = """
    #pragma arguments
    float strength;
    float3 tint;
    #pragma body
    float3 eye = (scn_frame.inverseViewTransform * float4(0, 0, 0, 1)).xyz;
    float facing = saturate(abs(dot(normalize(_surface.normal), float3(0, 0, 1))));
    _output.color = float4((tint * facing * 1.8 + pow(facing, 5.0) * 1.4) * strength, 0.0);
    """

    // MARK: Materials

    enum Look {
        case planet, atmosphere, ring, sun, corona, gauge, junk, shock, beam

        fileprivate var fragment: String {
            switch self {
            case .planet: return SpaceShaders.planetSurface
            case .atmosphere: return SpaceShaders.atmosphereSurface
            case .ring: return SpaceShaders.ringSurface
            case .sun: return SpaceShaders.sunSurface
            case .corona: return SpaceShaders.coronaSurface
            case .gauge: return SpaceShaders.gaugeSurface
            case .junk: return SpaceShaders.junkSurface
            case .shock: return SpaceShaders.shockSurface
            case .beam: return SpaceShaders.beamSurface
            }
        }
    }

    static func material(_ look: Look) -> SCNMaterial {
        let material = SCNMaterial()
        // Lighting is worked out in the shaders: the sun is the only light.
        material.lightingModel = .constant
        material.diffuse.contents = NSColor.white
        material.shaderModifiers = [.geometry: geometry, .fragment: look.fragment]
        switch look {
        case .planet, .sun, .junk: break
        case .ring:
            material.isDoubleSided = true
            material.writesToDepthBuffer = false
            material.blendMode = .alpha
        case .atmosphere, .corona, .gauge, .shock, .beam:
            material.isDoubleSided = look != .atmosphere
            material.writesToDepthBuffer = false
            material.blendMode = .add
        }
        return material
    }
}

extension SCNMaterial {
    func set(_ name: String, _ value: Float) { setValue(NSNumber(value: value), forKey: name) }
    func set(_ name: String, _ value: SIMD3<Float>) {
        setValue(NSValue(scnVector3: SCNVector3(value.x, value.y, value.z)), forKey: name)
    }
}
