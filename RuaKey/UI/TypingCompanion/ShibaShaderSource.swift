import Foundation

/// Metal Shading Language source for the native mega-batched Shiba companion renderer.
/// Compiled once per process in `ShibaMetalSharedContext` via `MTLDevice.makeLibrary(source:options:)`.
enum ShibaShaderSource {
    static let msl = """
    #include <metal_stdlib>
    using namespace metal;

    struct ShibaVertex {
        float3 position;
        float3 normal;
        float2 uv;
        float4 color;          // r=outlineWeight, g=innerDetail, b=rootPush
        ushort4 joints;
        float4 weights;
        uint4 meta;            // x=nodeIndex, y=materialIndex, z=flags (1=skinned, 2=hasMorph, 4=useInnerMask)
        float4 outlineParams;  // x=outlineWidth, y=rootPushAmount
    };

    struct ShibaMorphDelta {
        float3 dPos0;
        float3 dNorm0;
        float3 dPos1;
        float3 dNorm1;
        float3 dPos2;
        float3 dNorm2;
        float3 dPos3;
        float3 dNorm3;
    };

    struct ShibaMaterialParams {
        float4 baseColor;      // rgb linear, a=hasMap
        float4 shadeColor;     // rgb linear, a=shadeStrength
        float4 warmLight;      // rgb linear, a=grainStrength
        float4 inkRimColor;    // rgb linear, a=inkRimStrength
        float4 extra;          // x=rimWarmth, y=goldHighlight, z=rootPushAmount, w=isInk
    };

    struct FrameUniforms {
        float4x4 viewMatrix;
        float4x4 projMatrix;
        float4x4 viewProjMatrix;
        float3 cameraRight;
        float pad0;
        float3 cameraUp;
        float pad1;
        float4 outlineColor;
    };

    struct DeskVertex {
        float3 position;
        float3 normal;
        uint faceKind;
    };

    struct MergedSlabVertex {
        float3 position;
        float3 normal;
        float2 localXZ;
        float4 color;      // rgb linear, a=isFlat
        float4 shade;      // rgb linear, a=0
    };

    struct KeycapInstanceData {
        float4x4 modelMatrix;
        float4 topColor;
        float4 sideColor;
        float4 sideShade;
    };

    struct SlabUniforms {
        float4x4 modelMatrix;
        float4 color;
        float4 shade;
        uint isFlatColor;
        uint pad0;
        uint pad1;
        uint pad2;
    };

    struct BillboardUniforms {
        float3 worldPos;
        float scale;
        float opacity;
        float pad0;
        float pad1;
        float pad2;
    };

    static inline float hash21(float2 p) {
        p = fract(p * float2(123.34f, 456.21f));
        p += dot(p, p + 45.32f);
        return fract(p.x * p.y);
    }

    static inline float paperNoise(float3 p) {
        float2 q = p.xy * 26.0f + p.z * 19.0f;
        float2 i = floor(q);
        float2 f = fract(q);
        f = f * f * (3.0f - 2.0f * f);
        float a = hash21(i);
        float b = hash21(i + float2(1.0f, 0.0f));
        float c = hash21(i + float2(0.0f, 1.0f));
        float d = hash21(i + float2(1.0f, 1.0f));
        return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
    }

    static inline float deskHash21(float2 p) {
        p = fract(p * float2(127.1f, 311.7f));
        p += dot(p, p + 34.1f);
        return fract(p.x * p.y);
    }

    // MARK: - 1. Mega-Batched Shiba Watercolor Fill

    struct ShibaFillOut {
        float4 position [[position]];
        float2 uv;
        float3 viewNormal;
        float3 bindPos;
        float3 viewDir;
        float outlineWeight;
        uint matIndex [[flat]];
    };

    vertex ShibaFillOut shiba_fill_vert(
        uint vid [[vertex_id]],
        constant ShibaVertex *vertices [[buffer(0)]],
        constant ShibaMorphDelta *morphs [[buffer(1)]],
        constant FrameUniforms &frame [[buffer(2)]],
        constant float4x4 *nodeMatrices [[buffer(3)]],
        constant float4x4 *skinMatrices [[buffer(4)]],
        constant float4 *morphWeights [[buffer(5)]],
        constant ShibaMaterialParams *materials [[buffer(6)]]
    ) {
        ShibaVertex v = vertices[vid];
        uint nodeIdx = v.meta.x;
        uint matIdx = v.meta.y;
        uint flags = v.meta.z;

        float3 pos = v.position;
        float3 norm = v.normal;

        if ((flags & 2u) != 0u) {
            ShibaMorphDelta d = morphs[vid];
            float4 mw = morphWeights[nodeIdx];
            pos += d.dPos0 * mw.x + d.dPos1 * mw.y + d.dPos2 * mw.z + d.dPos3 * mw.w;
            norm += d.dNorm0 * mw.x + d.dNorm1 * mw.y + d.dNorm2 * mw.z + d.dNorm3 * mw.w;
        }

        float3 worldPos, worldNorm;
        if ((flags & 1u) != 0u) {
            float4x4 skinM =
                skinMatrices[v.joints.x] * v.weights.x +
                skinMatrices[v.joints.y] * v.weights.y +
                skinMatrices[v.joints.z] * v.weights.z +
                skinMatrices[v.joints.w] * v.weights.w;
            worldPos = (skinM * float4(pos, 1.0f)).xyz;
            float3x3 skinR = float3x3(skinM[0].xyz, skinM[1].xyz, skinM[2].xyz);
            worldNorm = skinR * norm;
        } else {
            float4x4 m = nodeMatrices[nodeIdx];
            worldPos = (m * float4(pos, 1.0f)).xyz;
            float3x3 modelR = float3x3(m[0].xyz, m[1].xyz, m[2].xyz);
            worldNorm = modelR * norm;
        }

        float rootPushAmt = materials[matIdx].extra.z;
        float4 mvPos = frame.viewMatrix * float4(worldPos, 1.0f);
        mvPos.z -= v.color.b * rootPushAmt;

        float3x3 viewR = float3x3(frame.viewMatrix[0].xyz, frame.viewMatrix[1].xyz, frame.viewMatrix[2].xyz);
        ShibaFillOut out;
        out.position = frame.projMatrix * mvPos;
        out.uv = v.uv;
        out.viewNormal = normalize(viewR * worldNorm);
        out.bindPos = v.position;
        out.viewDir = normalize(-mvPos.xyz);
        out.outlineWeight = v.color.r;
        out.matIndex = matIdx;
        return out;
    }

    fragment float4 shiba_fill_frag(
        ShibaFillOut in [[stage_in]],
        constant ShibaMaterialParams *materials [[buffer(6)]],
        texture2d<float> coatTex [[texture(0)]],
        sampler texSampler [[sampler(0)]]
    ) {
        ShibaMaterialParams mat = materials[in.matIndex];
        float3 albedo = mat.baseColor.rgb;
        if (mat.baseColor.a > 0.5f) {
            albedo = coatTex.sample(texSampler, in.uv).rgb;
        }

        if (mat.extra.w > 0.5f) {
            float g = (paperNoise(in.bindPos * 1.4f) - 0.5f) * 0.03f;
            return float4(albedo * (1.0f + g), 1.0f);
        }

        float3 n = normalize(in.viewNormal);
        float3 v = normalize(in.viewDir);

        float3 lightDir = normalize(float3(-0.36f, 0.72f, 0.58f));
        float ndl = dot(n, lightDir);
        float softLit = smoothstep(-0.55f, 0.78f, ndl);

        float3 shadowTint = albedo * mix(float3(1.0f), mat.shadeColor.rgb / max(float3(0.75f), mat.baseColor.rgb), 0.55f);
        float3 col = mix(shadowTint, albedo, mix(1.0f - mat.shadeColor.a, 1.0f, softLit));

        float topWarm = smoothstep(0.35f, 0.95f, ndl) * 0.05f;
        col = mix(col, mat.warmLight.rgb, topWarm);

        if (mat.extra.y > 0.01f) {
            float3 halfVec = normalize(lightDir + v);
            float specDot = smoothstep(0.86f, 0.93f, dot(n, halfVec));
            col = mix(col, mat.warmLight.rgb, specDot * mat.extra.y);
        }

        float ndv = clamp(dot(n, v), 0.0f, 1.0f);
        float edgePool = pow(1.0f - ndv, 2.0f) * mat.extra.x;
        col = mix(col, mat.shadeColor.rgb * 0.90f, edgePool);

        float p1 = paperNoise(in.bindPos * 1.6f);
        float p2 = paperNoise(in.bindPos * 4.5f + 7.1f);
        float grain = (p1 * 0.55f + p2 * 0.45f - 0.5f) * 2.0f;
        col *= 1.0f + grain * mat.warmLight.a;

        if (mat.inkRimColor.a > 0.001f) {
            float inkRim = (1.0f - smoothstep(0.18f, 0.36f, ndv)) * mat.inkRimColor.a * in.outlineWeight;
            col = mix(col, mat.inkRimColor.rgb, inkRim);
        }

        return float4(col, 1.0f);
    }

    // MARK: - 2. Mega-Batched Shiba BackSide Outline

    struct ShibaOutlineOut {
        float4 position [[position]];
        float mask;
    };

    vertex ShibaOutlineOut shiba_outline_vert(
        uint vid [[vertex_id]],
        constant ShibaVertex *vertices [[buffer(0)]],
        constant ShibaMorphDelta *morphs [[buffer(1)]],
        constant FrameUniforms &frame [[buffer(2)]],
        constant float4x4 *nodeMatrices [[buffer(3)]],
        constant float4x4 *skinMatrices [[buffer(4)]],
        constant float4 *morphWeights [[buffer(5)]]
    ) {
        ShibaVertex v = vertices[vid];
        uint nodeIdx = v.meta.x;
        uint flags = v.meta.z;
        float mask = ((flags & 4u) != 0u) ? v.color.g : v.color.r;

        float3 pos = v.position;
        float3 norm = v.normal;
        if ((flags & 2u) != 0u) {
            ShibaMorphDelta d = morphs[vid];
            float4 mw = morphWeights[nodeIdx];
            pos += d.dPos0 * mw.x + d.dPos1 * mw.y + d.dPos2 * mw.z + d.dPos3 * mw.w;
            norm += d.dNorm0 * mw.x + d.dNorm1 * mw.y + d.dNorm2 * mw.z + d.dNorm3 * mw.w;
        }

        pos += normalize(norm) * (v.outlineParams.x * mask);

        float3 worldPos;
        if ((flags & 1u) != 0u) {
            float4x4 skinM =
                skinMatrices[v.joints.x] * v.weights.x +
                skinMatrices[v.joints.y] * v.weights.y +
                skinMatrices[v.joints.z] * v.weights.z +
                skinMatrices[v.joints.w] * v.weights.w;
            worldPos = (skinM * float4(pos, 1.0f)).xyz;
        } else {
            worldPos = (nodeMatrices[nodeIdx] * float4(pos, 1.0f)).xyz;
        }

        float4 mvPos = frame.viewMatrix * float4(worldPos, 1.0f);
        mvPos.z -= v.color.b * v.outlineParams.y;
        float4 clipPos = frame.projMatrix * mvPos;
        clipPos.z += 0.000125f * clipPos.w;

        ShibaOutlineOut out;
        out.position = clipPos;
        out.mask = mask;
        return out;
    }

    fragment float4 shiba_outline_frag(
        ShibaOutlineOut in [[stage_in]],
        constant FrameUniforms &frame [[buffer(2)]]
    ) {
        if (in.mask < 0.02f) discard_fragment();
        return frame.outlineColor;
    }

    // MARK: - 3. Desk Slab & Instanced Keycap Shaders

    struct DeskOut {
        float4 position [[position]];
        float3 viewNormal;
        float3 localPos;
        float3 color;
        float3 shade;
        uint isFlat;
    };

    vertex DeskOut desk_merged_slab_vert(
        uint vid [[vertex_id]],
        constant MergedSlabVertex *vertices [[buffer(0)]],
        constant FrameUniforms &frame [[buffer(2)]]
    ) {
        MergedSlabVertex v = vertices[vid];
        float3x3 viewR = float3x3(frame.viewMatrix[0].xyz, frame.viewMatrix[1].xyz, frame.viewMatrix[2].xyz);
        DeskOut out;
        out.position = frame.viewProjMatrix * float4(v.position, 1.0f);
        out.viewNormal = normalize(viewR * v.normal);
        out.localPos = float3(v.localXZ.x, 0.0f, v.localXZ.y);
        out.color = v.color.rgb;
        out.shade = v.shade.rgb;
        out.isFlat = v.color.a > 0.5f ? 1u : 0u;
        return out;
    }

    vertex DeskOut desk_slab_vert(
        uint vid [[vertex_id]],
        constant DeskVertex *vertices [[buffer(0)]],
        constant FrameUniforms &frame [[buffer(2)]],
        constant SlabUniforms &slab [[buffer(3)]]
    ) {
        DeskVertex v = vertices[vid];
        float4 worldPos = slab.modelMatrix * float4(v.position, 1.0f);
        float3x3 modelR = float3x3(slab.modelMatrix[0].xyz, slab.modelMatrix[1].xyz, slab.modelMatrix[2].xyz);
        float3x3 viewR = float3x3(frame.viewMatrix[0].xyz, frame.viewMatrix[1].xyz, frame.viewMatrix[2].xyz);

        DeskOut out;
        out.position = frame.viewProjMatrix * worldPos;
        out.viewNormal = normalize(viewR * (modelR * v.normal));
        out.localPos = v.position;
        out.color = slab.color.rgb;
        out.shade = slab.shade.rgb;
        out.isFlat = slab.isFlatColor;
        return out;
    }

    fragment float4 desk_frag(DeskOut in [[stage_in]]) {
        if (in.isFlat != 0u) {
            return float4(in.color, 1.0f);
        }
        float3 n = normalize(in.viewNormal);
        float lit = smoothstep(-0.4f, 0.85f, dot(n, normalize(float3(-0.35f, 0.78f, 0.52f))));
        float3 col = mix(in.shade, in.color, mix(0.62f, 1.0f, lit));
        float grain = (deskHash21(floor(in.localPos.xz * 48.0f)) - 0.5f) * 0.025f;
        col *= 1.0f + grain;
        return float4(col, 1.0f);
    }

    vertex DeskOut keycap_instanced_vert(
        uint vid [[vertex_id]],
        uint iid [[instance_id]],
        constant DeskVertex *vertices [[buffer(0)]],
        constant KeycapInstanceData *instances [[buffer(1)]],
        constant FrameUniforms &frame [[buffer(2)]],
        constant uint &isOutlinePass [[buffer(3)]]
    ) {
        DeskVertex v = vertices[vid];
        KeycapInstanceData inst = instances[iid];

        float3 localP = v.position;
        if (isOutlinePass != 0u) {
            localP.x *= inst.sideColor.a;
            localP.z *= inst.sideShade.a;
        }

        float4 worldPos = inst.modelMatrix * float4(localP, 1.0f);
        float3x3 modelR = float3x3(inst.modelMatrix[0].xyz, inst.modelMatrix[1].xyz, inst.modelMatrix[2].xyz);
        float3x3 viewR = float3x3(frame.viewMatrix[0].xyz, frame.viewMatrix[1].xyz, frame.viewMatrix[2].xyz);

        DeskOut out;
        out.position = frame.viewProjMatrix * worldPos;
        out.viewNormal = normalize(viewR * (modelR * v.normal));
        out.localPos = v.position;

        if (isOutlinePass != 0u) {
            out.color = frame.outlineColor.rgb;
            out.shade = frame.outlineColor.rgb;
            out.isFlat = 1u;
        } else if (v.faceKind == 1u) {
            out.color = inst.topColor.rgb;
            out.shade = inst.topColor.rgb;
            out.isFlat = 1u;
        } else if (v.faceKind == 2u) {
            out.color = float3(0.078f, 0.043f, 0.026f);
            out.shade = out.color;
            out.isFlat = 1u;
        } else {
            out.color = inst.sideColor.rgb;
            out.shade = inst.sideShade.rgb;
            out.isFlat = 0u;
        }
        return out;
    }

    // MARK: - 4. Temper Mark Billboard Sprite

    struct BillboardOut {
        float4 position [[position]];
        float2 uv;
        float opacity;
    };

    vertex BillboardOut billboard_vert(
        uint vid [[vertex_id]],
        constant FrameUniforms &frame [[buffer(2)]],
        constant BillboardUniforms &bb [[buffer(3)]]
    ) {
        constexpr float2 offsets[4] = {
            float2(-0.5f, -0.5f),
            float2( 0.5f, -0.5f),
            float2(-0.5f,  0.5f),
            float2( 0.5f,  0.5f),
        };
        constexpr float2 uvs[4] = {
            float2(0.0f, 1.0f),
            float2(1.0f, 1.0f),
            float2(0.0f, 0.0f),
            float2(1.0f, 0.0f),
        };
        float2 o = offsets[vid] * bb.scale;
        float3 worldPos = bb.worldPos + frame.cameraRight * o.x + frame.cameraUp * o.y;
        BillboardOut out;
        out.position = frame.viewProjMatrix * float4(worldPos, 1.0f);
        out.uv = uvs[vid];
        out.opacity = bb.opacity;
        return out;
    }

    fragment float4 billboard_frag(
        BillboardOut in [[stage_in]],
        texture2d<float> spriteTex [[texture(0)]],
        sampler texSampler [[sampler(0)]]
    ) {
        float4 c = spriteTex.sample(texSampler, in.uv);
        return float4(c.rgb, c.a * in.opacity);
    }
    """
}
