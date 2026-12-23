"""Build RuaKey White Shiba Typing Companion GLB asset (Round 6 iconic White Shiba sculpt).

Run via:
  /Applications/Blender.app/Contents/MacOS/Blender --background \
    --python artwork/shiba/build_shiba_glb.py -- RuaKey/Resources/BuddyScene/shiba.glb

Coordinates:
  Authoring helpers use Three.js Y-up right-handed world space:
    +X = screen-right (dog's anatomical left; tail curls over +X rear haunch)
    -X = screen-left  (dog's anatomical right; reaches left keys & Magic Trackpad)
    +Y = up (ground plane y = 0)
    +Z = forward (dog faces camera)
  Converted to Blender Z-up (-Y forward) via to_bl(x, y, z) = (x, -z, y),
  which Blender's glTF exporter (export_yup=True) maps back identically to (x, y, z).
"""

import argparse
import math
import os
import sys
import tempfile

import bpy
import bmesh
from mathutils import Vector, Matrix
from mathutils.bvhtree import BVHTree
import numpy as np


# ---------------------------------------------------------------------------
# Coordinate & math helpers
# ---------------------------------------------------------------------------

def to_bl(x, y, z):
    """Three.js Y-up (+Z forward) -> Blender Z-up (-Y forward)."""
    return Vector((float(x), -float(z), float(y)))


def from_bl(v):
    """Blender Z-up (-Y forward) -> Three.js Y-up (+Z forward)."""
    return Vector((float(v.x), float(v.z), -float(v.y)))


def clamp(v, lo, hi):
    return max(lo, min(hi, v))


def smoothstep(edge0, edge1, x):
    if edge0 == edge1:
        return 0.0 if x < edge0 else 1.0
    t = clamp((x - edge0) / (edge1 - edge0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def lerp(a, b, t):
    return a + (b - a) * t


def eval_catmull_rom(pts, t):
    n = len(pts)
    if n == 1:
        return pts[0].copy()
    u = clamp(t, 0.0, 1.0) * (n - 1)
    i = min(int(math.floor(u)), n - 2)
    f = u - i
    p0 = pts[max(0, i - 1)]
    p1 = pts[i]
    p2 = pts[i + 1]
    p3 = pts[min(n - 1, i + 2)]
    f2 = f * f
    f3 = f2 * f
    return 0.5 * (
        (2.0 * p1)
        + (-p0 + p2) * f
        + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * f2
        + (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * f3
    )


def eval_scalar_spline(vals, t):
    n = len(vals)
    u = clamp(t, 0.0, 1.0) * (n - 1)
    i = min(int(math.floor(u)), n - 2)
    f = u - i
    return lerp(vals[i], vals[i + 1], f)


# ---------------------------------------------------------------------------
# Exact Shared Bone Rest Positions (Three.js Y-up world space)
# ---------------------------------------------------------------------------

BONE_DEFS = [
    # Spine / Head
    ("pelvis",    None,        (0.000, 0.315, -0.055), (0.000, 0.500,  0.010)),
    ("spine",     "pelvis",    (0.000, 0.500,  0.010), (0.000, 0.705,  0.075)),
    ("chest",     "spine",     (0.000, 0.705,  0.075), (0.000, 0.900,  0.115)),
    ("neck",      "chest",     (0.000, 0.900,  0.115), (0.000, 1.055,  0.140)),
    ("head",      "neck",      (0.000, 1.055,  0.140), (0.000, 1.420,  0.175)),

    # Stout, cuddly rounded-triangle upright Shiba ears (~15 deg gentle outward tilt, less fox-like!)
    ("earR",      "head",      (-0.275, 1.525,  0.115), (-0.365, 1.845,  0.108)),
    ("earL",      "head",      ( 0.275, 1.525,  0.115), ( 0.365, 1.845,  0.108)),

    # Fluffier, fuller curled Shiba tail (+18% volume) proudly peeking over screen-right haunch
    ("tail1",     "pelvis",    ( 0.160, 0.220, -0.295), ( 0.465, 0.305, -0.325)),
    ("tail2",     "tail1",     ( 0.465, 0.305, -0.325), ( 0.590, 0.560, -0.255)),
    ("tail3",     "tail2",     ( 0.590, 0.560, -0.255), ( 0.380, 0.640, -0.195)),

    # Forelegs: preserved exact Round 5 bone positions & paw contact offsets (soleY=0.083, padCenterZ=+0.065)
    ("shoulderR", "chest",     (-0.200, 0.760,  0.145), (-0.222, 0.742,  0.188)),
    ("upperArmR", "shoulderR", (-0.222, 0.742,  0.188), (-0.238, 0.412,  0.130)),
    ("foreArmR",  "upperArmR", (-0.238, 0.412,  0.130), (-0.210, 0.085,  0.365)),
    ("pawR",      "foreArmR",  (-0.210, 0.085,  0.365), (-0.210, 0.042,  0.495)),

    ("shoulderL", "chest",     ( 0.200, 0.760,  0.145), ( 0.222, 0.742,  0.188)),
    ("upperArmL", "shoulderL", ( 0.222, 0.742,  0.188), ( 0.238, 0.412,  0.130)),
    ("foreArmL",  "upperArmL", ( 0.238, 0.412,  0.130), ( 0.210, 0.085,  0.365)),
    ("pawL",      "foreArmL",  ( 0.210, 0.085,  0.365), ( 0.210, 0.042,  0.495)),

    # Plump seated hind haunches + tucked hind paws
    ("hindR",     "pelvis",    (-0.335, 0.270, -0.025), (-0.420, 0.055,  0.215)),
    ("hindL",     "pelvis",    ( 0.335, 0.270, -0.025), ( 0.420, 0.055,  0.215)),
]


# ---------------------------------------------------------------------------
# Hand-painted White Shiba Urajiro ("Toasted Marshmallow") Watercolor Atlas (512x512)
# ---------------------------------------------------------------------------

def _value_noise_2d(h, w, grid_h, grid_w, seed):
    rng = np.random.default_rng(seed)
    grid = rng.random((grid_h + 1, grid_w + 1), dtype=np.float32)
    ys = np.linspace(0.0, grid_h, h, endpoint=False, dtype=np.float32)
    xs = np.linspace(0.0, grid_w, w, endpoint=False, dtype=np.float32)
    yi = np.floor(ys).astype(np.int32)
    xi = np.floor(xs).astype(np.int32)
    fy = ys - yi
    fx = xs - xi
    sy = fy * fy * (3.0 - 2.0 * fy)
    sx = fx * fx * (3.0 - 2.0 * fx)
    sy = sy[:, None]
    sx = sx[None, :]
    c00 = grid[yi[:, None], xi[None, :]]
    c10 = grid[yi[:, None], xi[None, :] + 1]
    c01 = grid[yi[:, None] + 1, xi[None, :]]
    c11 = grid[yi[:, None] + 1, xi[None, :] + 1]
    top = c00 + (c10 - c00) * sx
    bot = c01 + (c11 - c01) * sx
    return top + (bot - top) * sy


def _fbm_2d(size, octaves, seed=42):
    out = np.zeros((size, size), dtype=np.float32)
    amp = 1.0
    total = 0.0
    for idx, freq in enumerate(octaves):
        out += amp * _value_noise_2d(size, size, freq, freq, seed + idx * 17)
        total += amp
        amp *= 0.55
    return out / total


def generate_watercolor_texture(size=512):
    """Paint authentic White Shiba Urajiro ("里白 / toasted marshmallow") watercolor UV atlas.

    Crisp clean creamy-white (#FDF8EE) on lower cheeks, muzzle, brow dots, chest ruff, belly, inner legs
    vs. warm toasted-apricot / biscuit (#E7BE94 -> #D9A472) on forehead/crown, ear backs/tips,
    upper back, and outer tail curl!
    """
    urajiro_white = np.array([0.992, 0.973, 0.933], dtype=np.float32)  # #FDF8EE crisp Shiba white
    toasted = np.array([0.906, 0.745, 0.580], dtype=np.float32)        # #E7BE94 warm toasted-apricot
    biscuit = np.array([0.851, 0.643, 0.447], dtype=np.float32)        # #D9A472 rich toasted ear/crown/tail
    warm_shade = np.array([0.925, 0.858, 0.778], dtype=np.float32)     # #ECDBC6 soft underside warmth
    cheek_blush = np.array([0.978, 0.892, 0.835], dtype=np.float32)    # #F9E3D5 gentle cozy cheek warmth

    u = np.linspace(0.0, 1.0, size, dtype=np.float32)[None, :]
    v = np.linspace(0.0, 1.0, size, dtype=np.float32)[:, None]

    wash_noise = _fbm_2d(size, [6, 12, 24, 48], seed=101)
    paper_grain = _fbm_2d(size, [48, 96, 192], seed=202)
    brush_flow = _fbm_2d(size, [10, 20, 40], seed=303)

    img = np.broadcast_to(urajiro_white, (size, size, 3)).copy()

    def sstep(e0, e1, x):
        t = np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
        return t * t * (3.0 - 2.0 * t)

    def mix_col(dst, col, weight):
        w = np.clip(weight, 0.0, 1.0)[..., None]
        return dst * (1.0 - w) + col[None, None, :] * w

    wob = (wash_noise - 0.5) * 0.075

    # --- Region 1: Head [0..0.5, 0.5..1.0] ---
    # Classic White Shiba Urajiro mask:
    #   - Crisp white lower cheeks, full muzzle, chin, and distinct cream eyebrow spots (まろ眉 urajiro)
    #   - Warm toasted-apricot forehead cap with gentle Shiba M/widow's-peak curve between the eyes,
    #     sweeping back over the crown and back of skull!
    m_head = (u < 0.50) & (v >= 0.50)
    hu = np.clip((u - 0.02) / 0.46, 0.0, 1.0)
    hv = np.clip((v - 0.52) / 0.46, 0.0, 1.0)
    h_side = np.abs(hu - 0.5) * 2.0  # 0 at nose front center, 1 at back of skull

    # Classic Shiba M-shaped crown boundary: dips slightly between eyes (h_side ~ 0), arches over eyes (h_side ~ 0.24),
    # curves down along temples (h_side ~ 0.55) while leaving full lower cheeks crisp creamy white!
    widow_dip = 0.055 * np.exp(-((h_side) / 0.14) ** 2)
    eye_arch = 0.065 * np.exp(-((h_side - 0.24) / 0.14) ** 2)
    crown_edge = 0.57 - widow_dip + eye_arch - 0.22 * sstep(0.32, 0.88, h_side)
    head_toast = sstep(crown_edge - 0.10, crown_edge + 0.08, hv + wob)

    # Keep entire lower cheeks & short white Shiba snout crisp #FDF8EE urajiro white!
    lower_face_white = (1.0 - sstep(0.40, 0.56, hv)) * (1.0 - sstep(0.55, 0.85, h_side))
    head_toast = head_toast * (1.0 - lower_face_white * 0.96)

    # Distinct creamy-white urajiro brow spots (まろ眉 pads right under/around the bean brows!)
    brow_dist = np.sqrt(((h_side - 0.23) / 0.115) ** 2 + ((hv - 0.635) / 0.072) ** 2)
    brow_spot = (1.0 - sstep(0.35, 1.0, brow_dist)) * 0.72
    head_toast = np.clip(head_toast - brow_spot, 0.0, 1.0)

    # Deeper toasted-biscuit warmth on top crown & upper temples
    head_biscuit = (sstep(0.74, 0.96, hv + wob * 0.5) * 0.55 +
                    sstep(0.58, 0.92, h_side) * sstep(0.40, 0.78, hv) * 0.35) * head_toast
    chin_shade = (1.0 - sstep(0.05, 0.20, hv + wob * 0.3)) * 0.38
    cheek_dist = np.sqrt(((h_side - 0.42) / 0.19) ** 2 + ((hv - 0.37) / 0.13) ** 2)
    cheek_w = (1.0 - sstep(0.25, 1.0, cheek_dist)) * 0.18

    head_col = np.broadcast_to(urajiro_white, (size, size, 3)).copy()
    head_col = mix_col(head_col, toasted, head_toast * 0.92)
    head_col = mix_col(head_col, biscuit, np.clip(head_biscuit, 0.0, 0.62))
    head_col = mix_col(head_col, cheek_blush, cheek_w)
    head_col = mix_col(head_col, warm_shade, chin_shade)
    img = np.where(m_head[..., None], head_col, img)

    # --- Region 2: Torso [0.5..1.0, 0.5..1.0] ---
    # Crisp clean white chest ruff & belly (front half), warm toasted-apricot saddle across upper back & shoulders!
    m_torso = (u >= 0.50) & (v >= 0.50)
    tu = np.clip((u - 0.52) / 0.46, 0.0, 1.0)
    tv = np.clip((v - 0.52) / 0.46, 0.0, 1.0)
    t_back = np.abs(tu - 0.5) * 2.0  # 0 = chest ruff front, 1 = spine/back
    back_wash = sstep(0.38, 0.74, t_back + wob) * sstep(0.16, 0.82, tv + 0.14)
    back_deep = sstep(0.62, 0.95, t_back) * sstep(0.35, 0.85, tv) * 0.38
    belly_base = (1.0 - sstep(0.04, 0.18, tv)) * 0.30
    torso_col = np.broadcast_to(urajiro_white, (size, size, 3)).copy()
    torso_col = mix_col(torso_col, toasted, back_wash * 0.90)
    torso_col = mix_col(torso_col, biscuit, back_deep)
    torso_col = mix_col(torso_col, warm_shade, belly_base)
    img = np.where(m_torso[..., None], torso_col, img)

    # --- Region 3: Tail [0..0.5, 0..0.5] ---
    # Clear toasted-cream outer curl gradient vs clean creamy-white inner fluff & tip!
    m_tail = (u < 0.50) & (v < 0.50)
    lu = np.clip((u - 0.02) / 0.46, 0.0, 1.0)
    lv = np.clip((v - 0.02) / 0.46, 0.0, 1.0)
    outer_curl = np.exp(-((lv - 0.5) / 0.38) ** 2)
    tail_toast = np.clip((0.46 + 0.54 * outer_curl) * (1.0 - 0.42 * sstep(0.68, 1.0, lu)) + wob * 0.7, 0.0, 1.0)
    tail_biscuit = outer_curl * sstep(0.12, 0.68, lu) * (1.0 - sstep(0.75, 0.98, lu)) * 0.50
    tail_col = np.broadcast_to(urajiro_white, (size, size, 3)).copy()
    tail_col = mix_col(tail_col, toasted, tail_toast * 0.92)
    tail_col = mix_col(tail_col, biscuit, tail_biscuit)
    img = np.where(m_tail[..., None], tail_col, img)

    # --- Region 4: Ears [0.5..0.75, 0.25..0.5] ---
    # Rich toasted-cream / warm biscuit apricot (#E5BA8E -> #D9A472) across ear backs & pointed tips,
    # clean creamy-white inner rim fluff around the peach inner ear!
    m_ear = (u >= 0.50) & (u < 0.75) & (v >= 0.25) & (v < 0.50)
    eu = np.clip((u - 0.51) / 0.23, 0.0, 1.0)
    ev = np.clip((v - 0.26) / 0.23, 0.0, 1.0)
    e_back = np.abs(eu - 0.5) * 2.0  # 0 = front inner rim, 1 = back of ear
    ear_toast = np.clip(sstep(0.06, 0.62, ev + wob * 0.5) * (0.45 + 0.55 * sstep(0.18, 0.65, e_back)), 0.0, 1.0)
    ear_biscuit = np.clip(sstep(0.45, 0.94, ev) * 0.68 + sstep(0.42, 0.85, e_back) * sstep(0.18, 0.65, ev) * 0.52, 0.0, 0.85)
    ear_col = np.broadcast_to(urajiro_white, (size, size, 3)).copy()
    ear_col = mix_col(ear_col, toasted, ear_toast * 0.95)
    ear_col = mix_col(ear_col, biscuit, ear_biscuit)
    img = np.where(m_ear[..., None], ear_col, img)

    # --- Region 5: Forelegs [0.75..1.0, 0.25..0.5] ---
    # Crisp clean white paws & inner legs, subtle toasted-apricot tint on outer upper shoulder
    m_arm = (u >= 0.75) & (v >= 0.25) & (v < 0.50)
    au = np.clip((u - 0.76) / 0.23, 0.0, 1.0)
    av = np.clip((v - 0.26) / 0.23, 0.0, 1.0)
    arm_toast = sstep(0.54, 0.92, av + wob * 0.4) * (0.25 + 0.45 * np.abs(au - 0.5) * 2.0)
    paw_sole = (1.0 - sstep(0.02, 0.12, av)) * 0.24
    arm_col = np.broadcast_to(urajiro_white, (size, size, 3)).copy()
    arm_col = mix_col(arm_col, toasted, arm_toast * 0.52)
    arm_col = mix_col(arm_col, warm_shade, paw_sole)
    img = np.where(m_arm[..., None], arm_col, img)

    # --- Region 6: Hind Haunches & Hind Paws [0.5..1.0, 0.0..0.25] ---
    m_hind = (u >= 0.50) & (v < 0.25)
    nu = np.clip((u - 0.52) / 0.46, 0.0, 1.0)
    nv = np.clip((v - 0.02) / 0.21, 0.0, 1.0)
    hind_toast = sstep(0.34, 0.86, nv + wob * 0.5) * (0.35 + 0.55 * np.abs(nu - 0.5) * 2.0)
    hind_base = (1.0 - sstep(0.04, 0.18, nv)) * 0.26
    hind_col = np.broadcast_to(urajiro_white, (size, size, 3)).copy()
    hind_col = mix_col(hind_col, toasted, hind_toast * 0.78)
    hind_col = mix_col(hind_col, warm_shade, hind_base)
    img = np.where(m_hind[..., None], hind_col, img)

    # Global watercolor cold-press paper grain
    pigment_bloom = 1.0 + (brush_flow - 0.5) * 0.032 + (paper_grain - 0.5) * 0.024
    img = np.clip(img * pigment_bloom[..., None], 0.0, 1.0)

    rgba = np.ones((size, size, 4), dtype=np.float32)
    rgba[:, :, :3] = img

    bl_img = bpy.data.images.new("ShibaCoatWatercolor", width=size, height=size, alpha=False)
    bl_img.colorspace_settings.name = "sRGB"
    bl_img.pixels.foreach_set(rgba.ravel())
    with tempfile.NamedTemporaryFile(suffix=".png", delete=False) as tf:
        tmp_path = tf.name
    bl_img.filepath_raw = tmp_path
    bl_img.file_format = "PNG"
    bl_img.save()
    bl_img.pack()
    bl_img.name = "ShibaCoatWatercolor"
    if os.path.exists(tmp_path):
        os.remove(tmp_path)
    return bl_img


# ---------------------------------------------------------------------------
# Materials (exact contract names + Mat_Bell for Japanese gold collar bell)
# ---------------------------------------------------------------------------

def create_materials(coat_image):
    mats = {}

    def make_mat(name, base_rgba, roughness=0.95, image=None):
        mat = bpy.data.materials.new(name=name)
        nodes = mat.node_tree.nodes
        links = mat.node_tree.links
        bsdf = nodes.get("Principled BSDF")
        if bsdf is None:
            bsdf = nodes.new("ShaderNodeBsdfPrincipled")
        bsdf.inputs["Base Color"].default_value = base_rgba
        bsdf.inputs["Roughness"].default_value = roughness
        if "Specular IOR Level" in bsdf.inputs:
            bsdf.inputs["Specular IOR Level"].default_value = 0.0
        if image is not None:
            tex = nodes.new("ShaderNodeTexImage")
            tex.image = image
            links.new(tex.outputs["Color"], bsdf.inputs["Base Color"])
        mats[name] = mat
        return mat

    make_mat("Mat_Coat",       (0.992, 0.973, 0.933, 1.0), roughness=0.96, image=coat_image)
    make_mat("Mat_InnerEar",   (0.898, 0.710, 0.608, 1.0), roughness=0.96)  # #E5B59B warm peach-pink inner ear
    make_mat("Mat_Collar",     (0.784, 0.294, 0.259, 1.0), roughness=0.90)  # #C84B42 cozy Shiba red
    make_mat("Mat_Bell",       (0.949, 0.773, 0.353, 1.0), roughness=0.60)  # #F2C55A Japanese Shiba gold bell
    make_mat("Mat_Ink",        (0.290, 0.208, 0.157, 1.0), roughness=0.95)  # #4A3528
    make_mat("Mat_MouthInner", (0.420, 0.184, 0.204, 1.0), roughness=0.95)  # #6B2F34 warm dark-rose open mouth
    make_mat("Mat_Tongue",     (0.949, 0.588, 0.624, 1.0), roughness=0.95)  # #F2969F cute pink tongue
    make_mat("Mat_Sweat",      (0.561, 0.816, 0.949, 1.0), roughness=0.60)  # #8FD0F2 sky-blue comic sweat drop
    return mats


# ---------------------------------------------------------------------------
# Mesh construction helpers (clean quad topology, UVs, outline vertex colors)
# ---------------------------------------------------------------------------

def create_mesh_object(name, verts_three, faces, uvs=None, outline_weights=None, material=None):
    mesh = bpy.data.meshes.new(name)
    bl_verts = [tuple(to_bl(*v)) for v in verts_three]
    mesh.from_pydata(bl_verts, [], faces)

    bm = bmesh.new()
    bm.from_mesh(mesh)
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    bm.to_mesh(mesh)
    bm.free()

    for poly in mesh.polygons:
        poly.use_smooth = True

    if uvs is not None:
        uv_layer = mesh.uv_layers.new(name="UVMap")
        for poly in mesh.polygons:
            for loop_idx in poly.loop_indices:
                v_idx = mesh.loops[loop_idx].vertex_index
                uv_layer.data[loop_idx].uv = uvs[v_idx]

    if outline_weights is not None:
        col_attr = mesh.color_attributes.new(name="Color", type="BYTE_COLOR", domain="CORNER")
        for poly in mesh.polygons:
            for loop_idx in poly.loop_indices:
                v_idx = mesh.loops[loop_idx].vertex_index
                val = outline_weights[v_idx]
                if isinstance(val, (tuple, list)):
                    r = clamp(val[0], 0.0, 1.0)
                    g = clamp(val[1], 0.0, 1.0)
                    b = clamp(val[2], 0.0, 1.0)
                    col_attr.data[loop_idx].color = (r, g, b, 1.0)
                else:
                    w = clamp(val, 0.0, 1.0)
                    # Default: R=outerOutlineWeight, G=innerDetailWeight, B=rootPush
                    col_attr.data[loop_idx].color = (w, 0.0, 0.0, 1.0)

    obj = bpy.data.objects.new(name, mesh)
    bpy.context.collection.objects.link(obj)
    if material is not None:
        obj.data.materials.append(material)
    return obj


def build_closed_loft(name, ring_fn, n_rings, n_seg, uv_fn, outline_fn, material):
    verts = []
    uvs = []
    ow = []

    verts.append(ring_fn(0.0, 0.0))
    uvs.append(uv_fn(0.0, 0.5))
    ow.append(outline_fn(0.0, 0.0))

    n_inner = n_rings - 2
    for r in range(n_inner):
        t = (r + 1) / (n_rings - 1)
        for s in range(n_seg):
            frac = s / n_seg
            ang = 2.0 * math.pi * frac
            verts.append(ring_fn(t, ang))
            uvs.append(uv_fn(t, frac))
            ow.append(outline_fn(t, ang))

    end_idx = len(verts)
    verts.append(ring_fn(1.0, 0.0))
    uvs.append(uv_fn(1.0, 0.5))
    ow.append(outline_fn(1.0, 0.0))

    faces = []
    for s in range(n_seg):
        s_next = (s + 1) % n_seg
        faces.append((0, 1 + s_next, 1 + s))

    for r in range(n_inner - 1):
        row0 = 1 + r * n_seg
        row1 = 1 + (r + 1) * n_seg
        for s in range(n_seg):
            s_next = (s + 1) % n_seg
            faces.append((row0 + s, row0 + s_next, row1 + s_next, row1 + s))

    last_row = 1 + (n_inner - 1) * n_seg
    for s in range(n_seg):
        s_next = (s + 1) % n_seg
        faces.append((last_row + s, last_row + s_next, end_idx))

    return create_mesh_object(name, verts, faces, uvs=uvs, outline_weights=ow, material=material)


def build_tube_mesh(name, spine_pts, radii, n_rings, n_seg, uv_fn=None, outline_fn=None, material=None,
                    aspect_fn=None, closed_caps=True, return_t=False):
    ts = [i / (n_rings - 1) for i in range(n_rings)]
    centers = [eval_catmull_rom(spine_pts, t) for t in ts]
    tangents = []
    for i in range(n_rings):
        if i == 0:
            d = centers[1] - centers[0]
        elif i == n_rings - 1:
            d = centers[-1] - centers[-2]
        else:
            d = centers[i + 1] - centers[i - 1]
        if d.length < 1e-6:
            d = Vector((0.0, 1.0, 0.0))
        tangents.append(d.normalized())

    t0 = tangents[0]
    ref = Vector((0.0, 0.0, 1.0)) if abs(t0.z) < 0.85 else Vector((1.0, 0.0, 0.0))
    n0 = (ref - t0 * ref.dot(t0)).normalized()
    b0 = t0.cross(n0).normalized()

    normals = [n0]
    binormals = [b0]
    for i in range(1, n_rings):
        prev_t = tangents[i - 1]
        cur_t = tangents[i]
        axis = prev_t.cross(cur_t)
        if axis.length > 1e-6:
            angle = math.acos(clamp(prev_t.dot(cur_t), -1.0, 1.0))
            rot = Matrix.Rotation(angle, 3, axis.normalized())
            ni = (rot @ normals[-1]).normalized()
        else:
            ni = normals[-1].copy()
        ni = (ni - cur_t * ni.dot(cur_t)).normalized()
        bi = cur_t.cross(ni).normalized()
        normals.append(ni)
        binormals.append(bi)

    verts = []
    uvs = []
    ow = []
    vert_ts = []

    if closed_caps:
        verts.append(tuple(centers[0]))
        uvs.append(uv_fn(0.0, 0.5) if uv_fn else (0.5, 0.5))
        ow.append(outline_fn(0.0, 0.0) if outline_fn else 1.0)
        vert_ts.append(0.0)

    ring_start = 1 if closed_caps else 0
    for i in range(n_rings):
        t = ts[i]
        r_base = eval_scalar_spline(radii, t)
        sx, sy = aspect_fn(t) if aspect_fn else (1.0, 1.0)
        c = centers[i]
        ni = normals[i]
        bi = binormals[i]
        for s in range(n_seg):
            frac = s / n_seg
            ang = 2.0 * math.pi * frac
            ca = math.cos(ang) * sx
            sa = math.sin(ang) * sy
            pt = c + (ni * ca + bi * sa) * r_base
            verts.append(tuple(pt))
            uvs.append(uv_fn(t, frac) if uv_fn else (t, frac))
            ow.append(outline_fn(t, ang) if outline_fn else 1.0)
            vert_ts.append(t)

    if closed_caps:
        end_idx = len(verts)
        verts.append(tuple(centers[-1]))
        uvs.append(uv_fn(1.0, 0.5) if uv_fn else (0.5, 0.5))
        ow.append(outline_fn(1.0, 0.0) if outline_fn else 1.0)
        vert_ts.append(1.0)

    faces = []
    if closed_caps:
        for s in range(n_seg):
            s_next = (s + 1) % n_seg
            faces.append((0, ring_start + s_next, ring_start + s))

    for r in range(n_rings - 1):
        row0 = ring_start + r * n_seg
        row1 = ring_start + (r + 1) * n_seg
        for s in range(n_seg):
            s_next = (s + 1) % n_seg
            faces.append((row0 + s, row0 + s_next, row1 + s_next, row1 + s))

    if closed_caps:
        last_row = ring_start + (n_rings - 1) * n_seg
        for s in range(n_seg):
            s_next = (s + 1) % n_seg
            faces.append((last_row + s, last_row + s_next, end_idx))

    obj = create_mesh_object(name, verts, faces, uvs=uvs, outline_weights=ow, material=material)
    if return_t:
        return obj, vert_ts
    return obj


# ---------------------------------------------------------------------------
# Anatomical Part Builders (Round 6: Unmistakable White Shiba Identity!)
# ---------------------------------------------------------------------------

HEAD_CENTER = Vector((0.0, 1.325, 0.165))


def build_head(mat_coat):
    """Iconic White Shiba 'Rice-Ball / Soft-Diamond' head:
    - Narrower crown tapering gently between the larger triangular ears (zero round bear egg!)
    - Full, plush lower Shiba cheek ruffs puffing horizontally below the eyes
    - Distinct, forward-tapering white short Shiba snout
    - COLOR_0: R=1.0 (unified comic outer silhouette), G=chin separation line weight (lower jaw/cheeks only!)
    """
    rx_base = 0.485
    ry_base = 0.415
    rz_base = 0.415

    def head_point(t, ang):
        phi = (t - 0.5) * math.pi  # -pi/2 .. +pi/2
        ny = math.sin(phi)
        ring_r = math.cos(phi)

        sx = math.sin(ang) * ring_r
        sz = math.cos(ang) * ring_r

        # Iconic Shiba rice-ball / soft-diamond profile:
        #   - Narrower upper crown between the ears (-12% width above eye line)
        #   - Plush, wide, horizontally puffed lower cheek ruffs below the eyes (+14.5% smooth curve)
        crown_narrow = 1.0 - 0.125 * smoothstep(0.10, 0.88, ny)
        cheek_fluff = 1.0 + 0.145 * math.exp(-((ny + 0.24) / 0.44) ** 2) - 0.055 * smoothstep(-0.56, -0.98, ny)
        x = sx * rx_base * cheek_fluff * crown_narrow

        # Soft rounded chin & slightly sleeker Shiba crown
        y = ny * ry_base * (0.95 if ny < 0 else 0.985)
        z = sz * rz_base

        # Distinct forward-tapering short white Shiba snout (clearly canine, zero bear/cat flatness!)
        front_mask = smoothstep(0.06, 0.68, sz)
        if front_mask > 0.0:
            snout_main = math.exp(-((sx / 0.41) ** 2 + ((ny + 0.10) / 0.35) ** 2))
            snout_tip = math.exp(-((sx / 0.23) ** 2 + ((ny + 0.06) / 0.22) ** 2))
            muzzle_cheeks = math.exp(-((sx / 0.36) ** 2 + ((ny + 0.24) / 0.25) ** 2))
            stop_dip = -0.025 * math.exp(-((sx / 0.22) ** 2 + ((ny - 0.16) / 0.15) ** 2))
            z += front_mask * (0.150 * snout_main + 0.058 * snout_tip + 0.048 * muzzle_cheeks + stop_dip)

            # Distinct canine taper on the snout so it projects cleanly out from the wide plush cheeks
            snout_taper = 1.0 - 0.145 * snout_main * front_mask
            x *= snout_taper
            y += front_mask * (0.012 * snout_tip - 0.012 * muzzle_cheeks)

        return (HEAD_CENTER.x + x, HEAD_CENTER.y + y, HEAD_CENTER.z + z)

    def head_uv(t, frac):
        u_local = (frac + 0.5) % 1.0
        return (0.02 + 0.46 * u_local, 0.52 + 0.46 * t)

    def head_outline(t, ang):
        # R = 1.0: full crisp outer silhouette in unified background pass
        # G = chin & lower-cheek separation line (smoothly fades to 0 above eye line so zero seam across ears!)
        phi = (t - 0.5) * math.pi
        ny = math.sin(phi)
        chin_w = 1.0 - smoothstep(-0.34, 0.04, ny)
        return (1.0, chin_w, 0.0)

    # 18 rings x 30 segs -> silky smooth rice-ball cheeks + crisp snout silhouette
    return build_closed_loft("Shiba_Head", head_point, n_rings=18, n_seg=30,
                             uv_fn=head_uv, outline_fn=head_outline, material=mat_coat)


def build_ear(side, mat_coat, mat_inner):
    """Stout, thick, cuddly rounded-triangle Shiba ears (~22% shorter, softer apex, ~15 deg tilt)
    with toasted-cream backs/tips and warm peach-pink inner ear fluff (less fox, more Shiba!).
    """
    base_pos = Vector((side * 0.275, 1.520, 0.115))
    tilt_z = -side * math.radians(15.0)  # gentler cuddly Shiba ear tilt
    turn_y = side * math.radians(14.0)
    pitch_x = math.radians(-4.0)
    ear_rot = Matrix.Rotation(turn_y, 3, 'Y') @ Matrix.Rotation(tilt_z, 3, 'Z') @ Matrix.Rotation(pitch_x, 3, 'X')

    def ear_point(t, ang):
        # ~22% shorter above skull (0.330 vs 0.435) with noticeably softer, plumper rounded-triangle tip!
        h = lerp(-0.080, 0.330, t)
        width_env = math.sin(clamp(t, 0.0, 1.0) * math.pi * 0.48 + 0.36) * ((1.0 - t) ** 0.58)
        rx = 0.242 * width_env
        rz = 0.132 * width_env * (0.72 + 0.28 * (1.0 - smoothstep(0.0, 0.25, t)))

        ca = math.cos(ang)
        sa = math.sin(ang)

        lx = sa * rx
        lz = ca * rz
        if ca > 0.0:
            cup = smoothstep(0.16, 0.52, t) * (1.0 - smoothstep(0.72, 0.96, t)) * (ca ** 1.5)
            lz -= 0.032 * cup
        if ca < 0.0:
            lz *= 1.16

        world = base_pos + (ear_rot @ Vector((lx, h, lz)))
        return (world.x, world.y, world.z)

    def ear_uv(t, frac):
        u_local = (frac + 0.5) % 1.0
        return (0.51 + 0.23 * u_local, 0.26 + 0.23 * t)

    def ear_outline(t, ang):
        return (1.0, 0.0, 0.0)

    suffix = "R" if side < 0 else "L"
    ear_obj = build_closed_loft(f"Shiba_Ear{suffix}", ear_point, n_rings=10, n_seg=14,
                                uv_fn=ear_uv, outline_fn=ear_outline, material=mat_coat)

    # Warm peach-pink inner ear dish fitted to the shorter rounded-triangle Shiba ear
    rows = [
        (0.22, 0.092),
        (0.38, 0.104),
        (0.54, 0.088),
        (0.70, 0.062),
        (0.84, 0.030),
    ]
    n_u = 5
    in_verts = []
    in_uvs = []
    in_ow = []
    for r_idx, (t_row, half_w) in enumerate(rows):
        h = lerp(-0.080, 0.330, t_row)
        width_env = math.sin(t_row * math.pi * 0.48 + 0.36) * ((1.0 - t_row) ** 0.58)
        rz = 0.132 * width_env
        cup_depth = 0.032 * smoothstep(0.16, 0.52, t_row) * (1.0 - smoothstep(0.72, 0.96, t_row))
        for i in range(n_u):
            u_f = i / (n_u - 1)
            s_u = u_f * 2.0 - 1.0
            lx = s_u * half_w
            ca = math.sqrt(max(0.05, 1.0 - (s_u * 0.62) ** 2))
            lz = ca * rz - cup_depth * (ca ** 1.5) + 0.009
            world = base_pos + (ear_rot @ Vector((lx, h, lz)))
            in_verts.append((world.x, world.y, world.z))
            in_uvs.append((u_f, r_idx / (len(rows) - 1)))
            in_ow.append((0.0, 0.0, 0.0))

    in_faces = []
    for r in range(len(rows) - 1):
        for i in range(n_u - 1):
            a = r * n_u + i
            in_faces.append((a, a + 1, a + n_u + 1, a + n_u))

    inner_obj = create_mesh_object(f"Shiba_InnerEar{suffix}", in_verts, in_faces,
                                   uvs=in_uvs, outline_weights=in_ow, material=mat_inner)
    return ear_obj, inner_obj


def build_torso(mat_coat):
    """Proud, plush seated White Shiba torso with a cozy puffed white chest ruff under collar & gold bell."""
    TORSO_SECTIONS = [
        (0.000, -0.045, 0.000, 0.000),
        (0.015, -0.045, 0.330, 0.310),
        (0.095, -0.055, 0.420, 0.400),
        (0.240, -0.055, 0.435, 0.415),
        (0.410, -0.030, 0.410, 0.385),
        (0.575,  0.020, 0.382, 0.352),
        (0.720,  0.075, 0.348, 0.315),  # proud plush white chest ruff
        (0.845,  0.108, 0.275, 0.260),
        (0.945,  0.125, 0.225, 0.215),
        (1.035,  0.135, 0.185, 0.180),
        (1.100,  0.140, 0.000, 0.000),
    ]
    ys = [s[0] for s in TORSO_SECTIONS]
    zs = [s[1] for s in TORSO_SECTIONS]
    rxs = [s[2] for s in TORSO_SECTIONS]
    rzs = [s[3] for s in TORSO_SECTIONS]

    def torso_point(t, ang):
        y = eval_scalar_spline(ys, t)
        zc = eval_scalar_spline(zs, t)
        rx = eval_scalar_spline(rxs, t)
        rz = eval_scalar_spline(rzs, t)
        ca = math.cos(ang)
        sa = math.sin(ang)
        # Proud fluffy white Shiba chest ruff right below the red collar & gold bell!
        chest_ruff = 0.062 * (max(0.0, ca) ** 1.3) * math.exp(-((t - 0.62) / 0.17) ** 2)
        return (sa * rx, y, zc + ca * rz + chest_ruff)

    def torso_uv(t, frac):
        u_local = (frac + 0.5) % 1.0
        return (0.52 + 0.46 * u_local, 0.52 + 0.46 * t)

    def torso_outline(t, ang):
        return (1.0 - smoothstep(0.86, 0.95, t), 0.0, 0.0)

    return build_closed_loft("Shiba_Torso", torso_point, n_rings=13, n_seg=20,
                             uv_fn=torso_uv, outline_fn=torso_outline, material=mat_coat)


def build_foreleg(side, mat_coat, mat_ink):
    """Plush Shiba foreleg with unified comic outer silhouette (NO fade-out on outer edge!)
    + deep ribcage shoulder ball (zero detachment) + preserved Round 5 paw contact geometry.

    COLOR_0 channels:
      - R = 1.0 everywhere along exposed shoulder/upperArm/foreArm/paw (100% opaque uniform
            #4F3A2D outer comic silhouette in unified background pass; chest fill cleanly masks
            whatever sits inside the torso — ZERO shoulder seam & ZERO faded arm on light wallpaper!)
      - G = paw/wrist inner separation detail (0 on upper arm & shoulder -> 1.0 on plump paw bun,
            so planted paws separate cleanly from the chest in seated pose with zero shoulder seam!)
      - B = subtle ARM_ROOT_PUSH (1.0 at deepest ribcage root -> 0.0 by mid-upper-arm)
    """
    suffix = "R" if side < 0 else "L"
    s = float(side)

    pts = [
        Vector((s * 0.060, 0.675, 0.020)),  # t=0.00: deep inside chest core
        Vector((s * 0.140, 0.725, 0.095)),  # t=0.125: wide plush shoulder ball inside ribcage
        Vector((s * 0.210, 0.742, 0.175)),  # t=0.250: shoulder socket exit
        Vector((s * 0.236, 0.585, 0.175)),  # t=0.375: mid upperArm
        Vector((s * 0.238, 0.412, 0.140)),  # t=0.500: elbow
        Vector((s * 0.226, 0.240, 0.258)),  # t=0.625: mid foreArm
        Vector((s * 0.212, 0.102, 0.365)),  # t=0.750: wrist
        Vector((s * 0.210, 0.068, 0.430)),  # t=0.875: plump paw bun
        Vector((s * 0.210, 0.056, 0.500)),  # t=1.000: paw front toes
    ]
    radii = [0.065, 0.168, 0.165, 0.136, 0.122, 0.114, 0.108, 0.124, 0.088]

    def aspect(t):
        paw_w = smoothstep(0.72, 0.92, t)
        return (lerp(1.02, 1.15, paw_w), lerp(1.0, 0.72, paw_w))

    def arm_uv(t, frac):
        return (0.76 + 0.23 * frac, 0.26 + 0.23 * (1.0 - t))

    def arm_outline(t, ang):
        # R: 1.0 along ENTIRE shoulder, upperArm, foreArm, paw (only fades right at innermost core pole t<0.06)
        r_outer = smoothstep(0.02, 0.09, t)
        # G: subtle inner paw/lower-wrist separation line ONLY on paw bun (ZERO line on shoulder/upperArm!)
        g_paw_inner = smoothstep(0.68, 0.84, t)
        # B: subtle ARM_ROOT_PUSH on embedded shoulder core only
        b_root_push = 1.0 - smoothstep(0.10, 0.36, t)
        return (r_outer, g_paw_inner, b_root_push)

    arm_obj, vert_ts = build_tube_mesh(
        f"Shiba_Arm{suffix}", pts, radii, n_rings=22, n_seg=12,
        uv_fn=arm_uv, outline_fn=arm_outline, material=mat_coat, aspect_fn=aspect,
        closed_caps=True, return_t=True
    )

    for v in arm_obj.data.vertices:
        p = from_bl(v.co)
        if p.y < 0.048 and p.z > 0.29:
            p.y = max(0.002, p.y * 0.42 + 0.002)
            v.co = to_bl(p.x, p.y, p.z)
    arm_obj.data.update()

    # 2 crisp short toe crease strokes on front tip of rounded paw
    toe_objs = []
    arm_bvh = BVHTree.FromPolygons(
        [from_bl(v.co) for v in arm_obj.data.vertices],
        [p.vertices for p in arm_obj.data.polygons],
    )
    for t_idx, x_off in enumerate((-0.036, 0.036)):
        stroke_pts = []
        for k in range(4):
            f = k / 3.0
            px = s * 0.210 + x_off
            pz = lerp(0.485, 0.534, f)
            py = lerp(0.056, 0.016, f)
            hit, normal, _, _ = arm_bvh.ray_cast(
                Vector((px, py + 0.06, pz + 0.12)),
                Vector((0.0, -0.45, -0.89)).normalized(),
            )
            if hit is not None:
                stroke_pts.append(hit + normal * 0.005)
            else:
                stroke_pts.append(Vector((px, py, pz)))
        toe_r = [0.003, 0.0068, 0.0072, 0.003]
        toe_objs.append(build_tube_mesh(
            f"Shiba_PawToe{suffix}_{t_idx}", stroke_pts, toe_r,
            n_rings=4, n_seg=5, material=mat_ink, closed_caps=True
        ))

    return arm_obj, toe_objs, vert_ts


def build_hind(side, mat_coat, mat_ink):
    """Plump seated Shiba haunch + rounded tucked hind paw."""
    suffix = "R" if side < 0 else "L"
    s = float(side)

    pts = [
        Vector((s * 0.210, 0.385, -0.095)),
        Vector((s * 0.375, 0.285, -0.035)),
        Vector((s * 0.425, 0.165,  0.055)),
        Vector((s * 0.422, 0.072,  0.165)),
        Vector((s * 0.415, 0.054,  0.265)),
    ]
    radii = [0.165, 0.218, 0.172, 0.122, 0.092]

    def aspect(t):
        foot = smoothstep(0.55, 0.95, t)
        return (lerp(0.98, 1.12, foot), lerp(1.06, 0.72, foot))

    def hind_uv(t, frac):
        return (0.52 + 0.46 * frac, 0.02 + 0.21 * (1.0 - t))

    def hind_outline(t, ang):
        return (1.0, smoothstep(0.65, 0.85, t), 0.0)

    hind_obj = build_tube_mesh(
        f"Shiba_Hind{suffix}", pts, radii, n_rings=12, n_seg=12,
        uv_fn=hind_uv, outline_fn=hind_outline, material=mat_coat, aspect_fn=aspect, closed_caps=True
    )

    for v in hind_obj.data.vertices:
        p = from_bl(v.co)
        if p.y < 0.048:
            p.y = max(0.002, p.y * 0.42 + 0.002)
            v.co = to_bl(p.x, p.y, p.z)
    hind_obj.data.update()

    hind_bvh = BVHTree.FromPolygons(
        [from_bl(v.co) for v in hind_obj.data.vertices],
        [p.vertices for p in hind_obj.data.polygons],
    )
    toe_objs = []
    for t_idx, x_off in enumerate((-0.028, 0.028)):
        stroke_pts = []
        for k in range(4):
            f = k / 3.0
            px = s * 0.415 + x_off
            pz = lerp(0.260, 0.308, f)
            py = lerp(0.052, 0.016, f)
            hit, normal, _, _ = hind_bvh.ray_cast(
                Vector((px, py + 0.05, pz + 0.12)),
                Vector((0.0, -0.45, -0.89)).normalized(),
            )
            if hit is not None:
                stroke_pts.append(hit + normal * 0.0045)
            else:
                stroke_pts.append(Vector((px, py, pz)))
        toe_r = [0.0028, 0.006, 0.0062, 0.0028]
        toe_objs.append(build_tube_mesh(
            f"Shiba_HindToe{suffix}_{t_idx}", stroke_pts, toe_r,
            n_rings=4, n_seg=5, material=mat_ink, closed_caps=True
        ))

    return hind_obj, toe_objs


def build_tail(mat_coat):
    """~18% fluffier, fuller curled Shiba tail with bold toasted-cream outer curl & clean comic silhouette."""
    pts = [
        Vector((0.155, 0.215, -0.295)),
        Vector((0.340, 0.240, -0.340)),
        Vector((0.525, 0.320, -0.335)),
        Vector((0.640, 0.470, -0.295)),  # fuller proud outer Shiba tail curl!
        Vector((0.590, 0.635, -0.250)),  # top fluffy curl (still below collar)
        Vector((0.450, 0.670, -0.230)),
        Vector((0.355, 0.570, -0.235)),
        Vector((0.365, 0.495, -0.250)),  # soft hidden tip
    ]
    # ~18% plumper than Round 5 so the iconic curled Shiba tail pops proudly on screen-right!
    radii = [0.098, 0.135, 0.158, 0.165, 0.150, 0.122, 0.084, 0.036]

    def tail_uv(t, frac):
        return (0.02 + 0.46 * t, 0.02 + 0.46 * frac)

    def tail_outline(t, ang):
        # Full bold silhouette in unified background pass; tucked inner tip covered cleanly by tail fill
        return (1.0 - smoothstep(0.76, 0.94, t), 0.0, 0.0)

    return build_tube_mesh(
        "Shiba_Tail", pts, radii, n_rings=15, n_seg=12,
        uv_fn=tail_uv, outline_fn=tail_outline, material=mat_coat, closed_caps=True
    )


def build_collar(mat_collar):
    """Cozy Japanese Shiba red collar nestled snugly right under the chin."""
    n_major = 26
    n_minor = 8
    center_y = 0.928
    center_z = 0.132
    rx = 0.258
    rz = 0.250
    tube_rx = 0.038
    tube_ry = 0.048

    verts = []
    uvs = []
    ow = []
    for i in range(n_major):
        u_f = i / n_major
        a = 2.0 * math.pi * u_f
        ca = math.cos(a)
        sa = math.sin(a)
        cx = sa * rx
        cy = center_y - 0.024 * ca
        cz = center_z + ca * rz

        rad_dir = Vector((sa, 0.0, ca)).normalized()
        up_dir = Vector((0.0, 1.0, 0.0))

        for j in range(n_minor):
            v_f = j / n_minor
            b = 2.0 * math.pi * v_f
            pt = Vector((cx, cy, cz)) + rad_dir * (math.cos(b) * tube_rx) + up_dir * (math.sin(b) * tube_ry)
            verts.append((pt.x, pt.y, pt.z))
            uvs.append((u_f, v_f))
            ow.append((1.0, 1.0, 0.0))

    faces = []
    for i in range(n_major):
        i_next = (i + 1) % n_major
        for j in range(n_minor):
            j_next = (j + 1) % n_minor
            a0 = i * n_minor + j
            a1 = i_next * n_minor + j
            b1 = i_next * n_minor + j_next
            b0 = i * n_minor + j_next
            faces.append((a0, a1, b1, b0))

    return create_mesh_object("collar", verts, faces, uvs=uvs, outline_weights=ow, material=mat_collar)


def build_gold_bell(mats):
    """Cute plump Japanese golden Shiba bell (`Shiba_Bell`) hanging right under the front-center
    of the red collar! Pivoted cleanly at its top ring so motion.js can swing it like a pendulum.
    """
    mat_bell = mats["Mat_Bell"]
    mat_ink = mats["Mat_Ink"]

    # Front-bottom edge of red collar is at (0, 0.928 - 0.024 - 0.044 = 0.860, 0.132 + 0.250 + 0.036 = 0.418)
    bell_pivot = Vector((0.0, 0.870, 0.422))
    bell_center_local = Vector((0.0, -0.068, 0.032))
    bell_r = 0.068

    # 1. Plump golden bell sphere with subtle embossed equatorial ridge
    def bell_ring(t, ang):
        phi = (t - 0.5) * math.pi
        sp = math.sin(phi)
        cp = math.cos(phi)
        # Subtle raised belt around the middle of the traditional Japanese suzu bell
        belt = 1.0 + 0.085 * math.exp(-((sp) / 0.16) ** 2)
        r = bell_r * belt
        lx = math.sin(ang) * cp * r
        ly = sp * bell_r * 0.96
        lz = math.cos(ang) * cp * r
        return (bell_center_local.x + lx, bell_center_local.y + ly, bell_center_local.z + lz)

    bell_body = build_closed_loft(
        "_bell_body", bell_ring, n_rings=10, n_seg=16,
        uv_fn=lambda t, frac: (frac, t),
        outline_fn=lambda t, ang: (1.0, 1.0, 0.0),
        material=mat_bell,
    )

    # 2. Small top mounting loop ring centered right at local origin (0, 0, 0)
    ring_pts = []
    n_maj, n_min = 12, 6
    r_loop, r_tube = 0.022, 0.009
    r_verts, r_uvs, r_ow = [], [], []
    for i in range(n_maj):
        a = 2.0 * math.pi * i / n_maj
        ca, sa = math.cos(a), math.sin(a)
        cx, cy = sa * r_loop, ca * r_loop - 0.008
        for j in range(n_min):
            b = 2.0 * math.pi * j / n_min
            cb, sb = math.cos(b), math.sin(b)
            px = cx + sa * cb * r_tube
            py = cy + ca * cb * r_tube
            pz = sb * r_tube + 0.006
            r_verts.append((px, py, pz))
            r_uvs.append((i / n_maj, j / n_min))
            r_ow.append((0.6, 0.6, 0.0))
    r_faces = []
    for i in range(n_maj):
        inext = (i + 1) % n_maj
        for j in range(n_min):
            jnext = (j + 1) % n_min
            r_faces.append((i * n_min + j, inext * n_min + j, inext * n_min + jnext, i * n_min + jnext))
    bell_ring_obj = create_mesh_object("_bell_ring", r_verts, r_faces, uvs=r_uvs, outline_weights=r_ow, material=mat_bell)

    # 3. Classic dark-brown bell keyhole slit on the front-lower face (center dot + thin horizontal slit)
    slit_origin = bell_center_local + Vector((0.0, -0.020, bell_r * 0.96))
    # Horizontal slit curve hugging the bell sphere
    slit_pts = []
    for k in range(7):
        f = k / 6.0
        ang = lerp(-0.56, 0.56, f)
        lx = math.sin(ang) * (bell_r + 0.005)
        lz = math.cos(ang) * (bell_r + 0.005)
        ly = -0.022 - 0.005 * abs(f - 0.5)
        slit_pts.append(bell_center_local + Vector((lx, ly, lz)))
    bell_slit = build_tube_mesh(
        "_bell_slit", slit_pts, [0.004, 0.007, 0.008, 0.011, 0.008, 0.007, 0.004],
        n_rings=7, n_seg=5, outline_fn=lambda t, a: (0.0, 0.0, 0.0),
        material=mat_ink, closed_caps=True
    )

    # Center keyhole dot
    hole_verts = []
    h_segs = 10
    hc = bell_center_local + Vector((0.0, -0.022, bell_r + 0.007))
    hole_verts.append(tuple(hc))
    for s in range(h_segs):
        a = 2.0 * math.pi * s / h_segs
        hole_verts.append((hc.x + math.cos(a) * 0.015, hc.y + math.sin(a) * 0.015, hc.z - 0.002))
    hole_faces = [(0, 1 + s, 1 + (s + 1) % h_segs) for s in range(h_segs)]
    bell_hole = create_mesh_object(
        "_bell_hole", hole_verts, hole_faces,
        uvs=[(0.5, 0.5)] * len(hole_verts),
        outline_weights=[(0.0, 0.0, 0.0)] * len(hole_verts),
        material=mat_ink,
    )

    # Join all bell parts into one clean multi-material mesh `Shiba_Bell` with pivot at top ring!
    bpy.ops.object.select_all(action="DESELECT")
    for part in (bell_body, bell_ring_obj, bell_slit, bell_hole):
        part.select_set(True)
    bpy.context.view_layer.objects.active = bell_body
    bpy.ops.object.join()
    bell_obj = bpy.context.object
    bell_obj.name = "Shiba_Bell"
    bell_obj.data.name = "Shiba_Bell"
    bell_obj.location = to_bl(bell_pivot.x, bell_pivot.y, bell_pivot.z)
    return bell_obj


# ---------------------------------------------------------------------------
# Face Feature Builders (Round 6: Authentic Shiba Bean Brows, Tilted Bean Eyes, :3 Smirk)
# ---------------------------------------------------------------------------

def make_head_surface_sampler(head_obj, verts=None, elevation=0.0):
    if verts is None:
        verts = [from_bl(v.co) for v in head_obj.data.vertices]
    polys = [p.vertices for p in head_obj.data.polygons]
    bvh = BVHTree.FromPolygons(verts, polys)
    forward = Vector((0.0, math.sin(elevation), math.cos(elevation)))
    up = Vector((0.0, math.cos(elevation), -math.sin(elevation)))

    def sample(x, y, offset=0.008):
        ax = abs(x)
        sign = -1.0 if x < 0.0 else 1.0
        origin = Vector((ax, 0.0, 0.0)) + up * y + forward * 2.0
        direction = -forward
        hit, normal, _, _ = bvh.ray_cast(origin, direction)
        if hit is None:
            origin = Vector((ax * 1.4, y, HEAD_CENTER.z + 1.5))
            direction = (HEAD_CENTER - origin).normalized()
            hit, normal, _, _ = bvh.ray_cast(origin, direction)
        if hit is None:
            return Vector((x, y, HEAD_CENTER.z + 0.43 + offset)), Vector((0.0, 0.0, 1.0))
        if abs(x) < 1e-6:
            hit = Vector((0.0, hit.y, hit.z))
            normal = Vector((0.0, normal.y, normal.z)).normalized()
        else:
            hit = Vector((sign * abs(hit.x), hit.y, hit.z))
            normal = Vector((sign * abs(normal.x), normal.y, normal.z)).normalized()
        return hit + normal * offset, normal

    return sample


def create_local_mesh_at(name, origin_three, verts_three, faces, material, outline_w=0.0):
    local_verts = [(v[0] - origin_three.x, v[1] - origin_three.y, v[2] - origin_three.z) for v in verts_three]
    ow = [outline_w] * len(local_verts)
    obj = create_mesh_object(name, local_verts, faces, uvs=[(0.5, 0.5)] * len(local_verts),
                             outline_weights=ow, material=material)
    obj.location = to_bl(origin_three.x, origin_three.y, origin_three.z)
    return obj


def build_local_tube(name, origin_three, world_pts, radii, n_rings, n_seg, material):
    local_pts = [p - origin_three for p in world_pts]
    obj = build_tube_mesh(name, local_pts, radii, n_rings=n_rings, n_seg=n_seg,
                          outline_fn=lambda t, a: (0.0, 0.0, 0.0), material=material, closed_caps=True)
    obj.location = to_bl(origin_three.x, origin_three.y, origin_three.z)
    return obj


def build_face_features(head_obj, mats):
    """Create named face drivers parented to head bone:
    eyeR, eyeL, lidR, lidL, browR, browL, nose, mouth, Shiba_Yawn, Shiba_Tongue.
    Round 6 White Shiba Expression:
      - Soft, slightly tapered brown eyes fitted to the slope of each cheek
      - Compact short-round Shiba bean brows (まろ眉 style) sitting over cream urajiro brow spots
      - Crisp inverted-triangle dark-brown nose on tapered white snout
      - Classic slightly upturned cheerful Shiba `:3` smirk/smile + ultra-subtle cheek whisker dots
    """
    mat_ink = mats["Mat_Ink"]
    mat_mouth_inner = mats["Mat_MouthInner"]
    mat_tongue = mats["Mat_Tongue"]
    mat_sweat = mats["Mat_Sweat"]
    sample = make_head_surface_sampler(head_obj)
    # Judge the lids from the desk camera. Its line of sight is about 15°
    # above the eyes; the muzzle slope otherwise makes the outer tips look raised.
    eye_elevation = math.radians(15.0)
    camera_up = Vector((0.0, math.cos(eye_elevation), -math.sin(eye_elevation)))
    camera_forward = Vector((0.0, math.sin(eye_elevation), math.cos(eye_elevation)))
    eye_surface = make_head_surface_sampler(head_obj, elevation=eye_elevation)
    face_objs = {}

    for side, suffix in [(-1, "R"), (1, "L")]:
        ex, ey = side * 0.166, 1.351
        e_pos, normal = sample(ex, ey, offset=0.010)
        center_height = e_pos.dot(camera_up)
        contour = []
        for i in range(32):
            angle = i * 2.0 * math.pi / 32
            u, v = math.cos(angle), math.sin(angle)
            # A full lower lid and a round outer canthus. The slight taper
            # and two-degree rise keep the characteristic Shiba eye opening.
            height = 0.033 if v > 0.0 else 0.037
            contour.append((0.046 * u, height * v * (1.0 - 0.13 * u) + 0.0017 * u))
        eye_verts = [e_pos + normal * 0.010]
        eye_faces = []
        for ring in range(1, 4):
            r = ring / 3
            for dx, dy in contour:
                surface, _ = eye_surface(e_pos.x + side * dx * r, center_height + dy * r, offset=0)
                eye_verts.append(surface + camera_forward * (0.011 + 0.010 * (1.0 - r * r)))
            start = 1 + (ring - 1) * len(contour)
            for i in range(len(contour)):
                j = (i + 1) % len(contour)
                face = ((0, start + i, start + j) if ring == 1 else
                        (start + i - len(contour), start + i, start + j, start + j - len(contour)))
                eye_faces.append(face if side > 0 else tuple(reversed(face)))
        eye = create_local_mesh_at(f"eye{suffix}", e_pos, eye_verts, eye_faces, mat_ink)
        eye["gazeSlope"] = [-normal.x / normal.z, -normal.y / normal.z]
        face_objs[eye.name] = eye
        up_ref = Vector((0.0, 1.0, 0.0))

        # --- Closed Blink Lid Arc (lidR / lidL) ---
        lid_origin = e_pos
        lid_pts = []
        for k in range(9):
            f = k / 8.0
            dx = side * lerp(-0.049, 0.049, f)
            dy = -0.012 * math.sin(math.pi * f) + 0.0034 * (f - 0.5)
            p, _ = eye_surface(e_pos.x + dx, center_height + dy, offset=0)
            lid_pts.append(p + camera_forward * 0.012)
        lid_r = [0.003, 0.007, 0.009, 0.010, 0.010, 0.010, 0.009, 0.007, 0.003]
        face_objs[f"lid{suffix}"] = build_local_tube(
            f"lid{suffix}", lid_origin, lid_pts, lid_r, n_rings=8, n_seg=5, material=mat_ink
        )

        # --- Compact Short-Round Shiba Bean Brows (まろ眉 style, ZERO human thin arch!) ---
        bx = side * 0.166
        by = 1.436
        b_origin, b_nrm = sample(bx, by, offset=0.011)
        b_right = up_ref.cross(b_nrm).normalized()
        b_up = b_nrm.cross(b_right).normalized()
        # Plump short rounded dark-brown bean tilted very gently outward/upward
        b_tilt = side * math.radians(-10.0)
        b_ct, b_st = math.cos(b_tilt), math.sin(b_tilt)
        br_t = b_right * b_ct + b_up * b_st
        bu_t = -b_right * b_st + b_up * b_ct

        rx_b, ry_b, rz_b = 0.032, 0.020, 0.014
        brow_verts = []
        b_lat, b_lon = 5, 10
        brow_verts.append(tuple(b_origin - bu_t * ry_b))
        for r in range(1, b_lat - 1):
            phi = (r / (b_lat - 1) - 0.5) * math.pi
            sp, cp = math.sin(phi), math.cos(phi)
            for s in range(b_lon):
                ang = 2.0 * math.pi * s / b_lon
                p = b_origin + br_t * (math.sin(ang) * cp * rx_b) + bu_t * (sp * ry_b) + b_nrm * (math.cos(ang) * cp * rz_b)
                brow_verts.append(tuple(p))
        brow_verts.append(tuple(b_origin + bu_t * ry_b))

        brow_faces = []
        b_end = len(brow_verts) - 1
        for s in range(b_lon):
            sn = (s + 1) % b_lon
            brow_faces.append((0, 1 + sn, 1 + s))
        for r in range(b_lat - 3):
            r0 = 1 + r * b_lon
            r1 = 1 + (r + 1) * b_lon
            for s in range(b_lon):
                sn = (s + 1) % b_lon
                brow_faces.append((r0 + s, r0 + sn, r1 + sn, r1 + s))
        last_br = 1 + (b_lat - 3) * b_lon
        for s in range(b_lon):
            sn = (s + 1) % b_lon
            brow_faces.append((last_br + s, last_br + sn, b_end))

        face_objs[f"brow{suffix}"] = create_local_mesh_at(
            f"brow{suffix}", b_origin, brow_verts, brow_faces, mat_ink, outline_w=0.0
        )

    # --- Crisp Inverted-Triangle Dark-Brown Shiba Nose (`nose`) ---
    nose_height, lip_height = 1.314, 1.264
    n_pos, _ = sample(0.0, nose_height, offset=0.013)
    nose_verts = []
    n_lat, n_lon = 6, 12
    rx_n, ry_n, rz_n = 0.062, 0.039, 0.038
    nose_verts.append(tuple(n_pos + Vector((0.0, -ry_n, 0.0))))
    for r in range(1, n_lat - 1):
        phi = (r / (n_lat - 1) - 0.5) * math.pi
        sp = math.sin(phi)
        cp = math.cos(phi)
        # Clearer Shiba inverted-triangle shape: crisp broader top ridge, neat tapered bottom tip
        tri_w = 0.62 + 0.48 * smoothstep(-0.75, 0.55, sp)
        for s in range(n_lon):
            ang = 2.0 * math.pi * s / n_lon
            lx = math.sin(ang) * cp * rx_n * tri_w
            ly = sp * ry_n
            lz = math.cos(ang) * cp * rz_n
            nose_verts.append(tuple(n_pos + Vector((lx, ly, lz))))
    nose_verts.append(tuple(n_pos + Vector((0.0, ry_n, 0.0))))

    nose_faces = []
    end_i = len(nose_verts) - 1
    for s in range(n_lon):
        sn = (s + 1) % n_lon
        nose_faces.append((0, 1 + sn, 1 + s))
    for r in range(n_lat - 3):
        r0 = 1 + r * n_lon
        r1 = 1 + (r + 1) * n_lon
        for s in range(n_lon):
            sn = (s + 1) % n_lon
            nose_faces.append((r0 + s, r0 + sn, r1 + sn, r1 + s))
    last_r = 1 + (n_lat - 3) * n_lon
    for s in range(n_lon):
        sn = (s + 1) % n_lon
        nose_faces.append((last_r + s, last_r + sn, end_i))

    face_objs["nose"] = create_local_mesh_at("nose", n_pos, nose_verts, nose_faces, mat_ink, outline_w=0.0)

    # --- Cheerful Upturned Shiba `:3` Smirk/Smile + Ultra-Subtle Cheek Whisker Dots (`mouth`) ---
    def lip_y(x):
        f = min(1.0, abs(x) / 0.128)
        return lip_height - 0.018 * math.sin(math.pi * f) + 0.029 * (f ** 1.85)

    m_origin, _ = sample(0.0, lip_height, offset=0.011)
    mouth_parts = []
    phil_pts = [sample(0.0, lerp(nose_height - 0.020, lip_height, k / 3.0), offset=0.011)[0] for k in range(4)]
    mouth_parts.append(build_local_tube("_phil", m_origin, phil_pts, [0.008, 0.009, 0.009, 0.008], 4, 5, mat_ink))

    for side in (-1, 1):
        lip_pts = []
        for k in range(7):
            f = k / 6.0
            lx = side * lerp(0.0, 0.128, f)
            # Playful upturned cheerful Shiba `:3` smirk: soft belly dip then joyful upward corner curl!
            ly = lip_y(lx)
            p, _ = sample(lx, ly, offset=0.012)
            lip_pts.append(p)
        lip_r = [0.009, 0.010, 0.0105, 0.010, 0.009, 0.007, 0.0038]
        mouth_parts.append(build_local_tube(f"_lip{side}", m_origin, lip_pts, lip_r, 6, 5, mat_ink))

        # 2 ultra-subtle tiny whisker dots on each white muzzle cheek (classic comic Shiba accent!)
        for w_idx, (wx, wy) in enumerate([(side * 0.142, lip_height + 0.038), (side * 0.168, lip_height + 0.024)]):
            wp, wn = sample(wx, wy, offset=0.009)
            w_r = 0.0065
            wv = [tuple(wp - Vector((0, w_r, 0)))]
            for s in range(6):
                a = 2.0 * math.pi * s / 6
                wv.append((wp.x + math.cos(a) * w_r, wp.y + math.sin(a) * w_r, wp.z))
            wv.append(tuple(wp + Vector((0, 0, w_r * 0.5))))
            wf = [(0, 1 + s, 1 + (s + 1) % 6) for s in range(6)] + [(1 + s, 1 + (s + 1) % 6, 7) for s in range(6)]
            dot_obj = create_local_mesh_at(f"_wdot_{side}_{w_idx}", m_origin, wv, wf, mat_ink, outline_w=0.0)
            mouth_parts.append(dot_obj)

    bpy.ops.object.select_all(action="DESELECT")
    for part in mouth_parts:
        part.select_set(True)
    bpy.context.view_layer.objects.active = mouth_parts[0]
    bpy.ops.object.join()
    mouth_obj = bpy.context.object
    mouth_obj.name = "mouth"
    mouth_obj.data.name = "mouth"
    face_objs["mouth"] = mouth_obj

    # All opened expressions share the resting smile as their upper lip. The lower
    # jaw moves with the head mesh, and expression targets are sampled against
    # its *deformed* surface. A flat cutout at the nose depth floats in profile.
    def lower_jaw(p):
        below_lip = smoothstep(0.015, 0.14, lip_y(p.x) - p.y)
        front_chin = smoothstep(0.37, 0.63, p.z) * (1.0 - smoothstep(0.14, 0.32, abs(p.x)))
        w = below_lip * front_chin
        return p + Vector((0.0, -0.045 * w, 0.047 * w))

    def add_shape(obj, name, points, origin):
        key = obj.shape_key_add(name=name, from_mix=False)
        for vertex, point in zip(key.data, points, strict=True):
            vertex.co = to_bl(*(point - origin))

    head_points = [from_bl(v.co) for v in head_obj.data.vertices]
    jaw_points = [lower_jaw(v) for v in head_points]
    head_obj.shape_key_add(name="Basis")
    add_shape(head_obj, "jawOpen", jaw_points, Vector((0.0, 0.0, 0.0)))

    def expression_surface(jaw):
        points = [a.lerp(b, jaw) for a, b in zip(head_points, jaw_points)]
        return make_head_surface_sampler(head_obj, points)

    # Blend through the half-open drawing as well: the front of the muzzle
    # curves sharply under the nose, particularly during a yawn.
    stages = [("Basis", 0.0, 0.0), ("pantHalf", 0.5, 0.0), ("pantFull", 1.0, 0.0),
              ("yawnHalf", 0.0, 0.5), ("yawnFull", 0.0, 1.0)]
    jaw_surfaces = [(name, pant, yawn, expression_surface(0.62 * pant + yawn))
                    for name, pant, yawn in stages]
    columns, rows = 22, 6
    mouth_faces = [(r * (columns + 1) + c, (r + 1) * (columns + 1) + c,
                    (r + 1) * (columns + 1) + c + 1, r * (columns + 1) + c + 1)
                   for r in range(rows) for c in range(columns)]
    mouth_shapes = []
    for name, pant, yawn, surface in jaw_surfaces:
        points = []
        for r in range(rows + 1):
            for c in range(columns + 1):
                u = 2.0 * c / columns - 1.0
                x = u * (0.126 - 0.018 * yawn)
                depth = (0.0015 + pant * 0.079 + yawn * 0.105) * (1.0 - u * u) ** 0.70
                # Slightly overlap the smile stroke, taper to zero at each corner.
                points.append(surface(x, lip_y(x) - depth * r / rows, offset=0.010)[0])
        mouth_shapes.append((name, points))
    opening = create_local_mesh_at("Shiba_Pant", m_origin, mouth_shapes[0][1], mouth_faces, mat_mouth_inner)
    opening.shape_key_add(name="Basis")
    for name, points in mouth_shapes[1:]:
        add_shape(opening, name, points, m_origin)
    face_objs[opening.name] = opening

    # Explicit transverse sections give the dog a broad, slightly cupped tongue.
    # Its narrow root remains at the lip while the rounded tip extends / curls.
    # The old transported tube put the broad axis into the depth of the muzzle.
    tongue_root = sample(0.008, lip_y(0.008) - 0.004, offset=0.013)[0]
    nose_surface = BVHTree.FromPolygons(nose_verts, nose_faces)

    def tongue_shape(kind, amount):
        points = []
        for i in range(15):
            t = i / 14
            reach = amount * t
            if kind == "lick":
                x = tongue_root.x + 0.014 * reach
                y = lerp(tongue_root.y, n_pos.y + 0.015, reach)
                snout = sample(x, y, offset=0.0)[0].z
                nose_hit, _, _, _ = nose_surface.ray_cast(Vector((x, y, 2.0)), Vector((0, 0, -1)))
                # Roll over the actual front surface of the nose; leave just
                # enough clearance for the rounded underside to touch it.
                z = max(snout + 0.012, nose_hit.z + 0.008 if nose_hit else snout)
                z += math.sin(math.pi * reach) * 0.006
                half_width = 0.052
            elif kind == "yawn":
                x = tongue_root.x * (1.0 - reach)
                y = tongue_root.y - amount * (0.047 + 0.035 * t)
                z = sample(x, y, 0.0)[0].z + 0.016 + 0.018 * amount
                half_width = 0.040
            else:
                x = tongue_root.x + 0.016 * reach
                y = tongue_root.y - 0.020 * amount - 0.074 * reach
                z = tongue_root.z + 0.013 * math.sin(math.pi * reach) - 0.026 * reach
                half_width = 0.063
            # Elliptic end cap in plan view; the root tucks into the mouth.
            tip = math.sqrt(max(0.0004, 1.0 - max(0.0, (t - 0.64) / 0.36) ** 2))
            width = half_width * (0.52 + 0.48 * smoothstep(0.0, 0.40, t)) * tip
            width *= 0.20 + 0.80 * amount
            for j in range(16):
                angle = j * 2.0 * math.pi / 16
                u, v = math.cos(angle), math.sin(angle)
                # A shallow central fold catches the light without a black dividing stripe.
                thickness = 0.016 * (1.0 - 0.30 * math.exp(-(u / 0.24) ** 2))
                points.append(Vector((x + u * width, y, z + v * thickness * tip * amount)))
        return points

    rings, sectors = 15, 16
    tongue_faces = [(i * sectors + j, i * sectors + (j + 1) % sectors,
                     (i + 1) * sectors + (j + 1) % sectors, (i + 1) * sectors + j)
                    for i in range(rings - 1) for j in range(sectors)]
    tongue_faces.extend([tuple(reversed(range(sectors))), tuple(range((rings - 1) * sectors, rings * sectors))])
    for obj_name, shapes in [("Shiba_PantTongue", ("pant", "yawn")), ("Shiba_Tongue", ("lick",))]:
        # Full extension as Basis preserves correctly oriented normals for export.
        base = tongue_shape(shapes[0], 1.0)
        tongue = create_local_mesh_at(obj_name, tongue_root, base, tongue_faces, mat_tongue, outline_w=0.40)
        tongue.shape_key_add(name="Basis")
        add_shape(tongue, "tucked", tongue_shape(shapes[0], 0.01), tongue_root)
        for kind in shapes:
            for label, amount in [("Half", 0.5), ("Full", 1.0)]:
                if kind == shapes[0] and amount == 1.0:
                    continue
                add_shape(tongue, kind + label, tongue_shape(kind, amount), tongue_root)
        face_objs[tongue.name] = tongue

    # --- Cute Sky-Blue Anime Sweat Drop (`Shiba_Sweat`) ---
    # Positioned neatly near upper-right temple (screen-right +X forehead, clearing cheek & earL!)
    sweat_pos, _ = sample(0.325, 1.475, offset=0.052)
    sweat_tilt = Matrix.Rotation(math.radians(-14.0), 3, 'Z')

    def sweat_ring(t, ang):
        # Classic plump teardrop: round bottom (t=0..0.5), smoothly pointed top (t=0.5..1.0)
        ly = lerp(-0.056, 0.072, t)
        r_env = (math.sin(clamp(t, 0.0, 1.0) * math.pi) ** 0.72) * (1.0 - 0.55 * smoothstep(0.35, 1.0, t))
        rx = 0.044 * r_env
        rz = 0.028 * r_env
        local = sweat_tilt @ Vector((math.sin(ang) * rx, ly, math.cos(ang) * rz))
        return (local.x, local.y, local.z)

    sweat_obj = build_closed_loft(
        "Shiba_Sweat", sweat_ring, n_rings=10, n_seg=12,
        uv_fn=lambda t, frac: (frac, t),
        outline_fn=lambda t, ang: (1.0, 1.0, 0.0),
        material=mat_sweat,
    )
    sweat_obj.location = to_bl(sweat_pos.x, sweat_pos.y, sweat_pos.z)
    face_objs["Shiba_Sweat"] = sweat_obj

    return face_objs


# ---------------------------------------------------------------------------
# Armature & Clean Skin Weighting
# ---------------------------------------------------------------------------

def build_armature():
    arm_data = bpy.data.armatures.new("ShibaArmature")
    rig = bpy.data.objects.new("ShibaRig", arm_data)
    bpy.context.collection.objects.link(rig)
    bpy.context.view_layer.objects.active = rig
    bpy.ops.object.mode_set(mode="EDIT")

    edit_bones = {}
    for name, parent_name, head_three, tail_three in BONE_DEFS:
        b = arm_data.edit_bones.new(name)
        b.head = to_bl(*head_three)
        b.tail = to_bl(*tail_three)
        b.roll = 0.0
        b.use_connect = False
        edit_bones[name] = b

    for name, parent_name, _, _ in BONE_DEFS:
        if parent_name is not None:
            edit_bones[name].parent = edit_bones[parent_name]

    bpy.ops.object.mode_set(mode="OBJECT")
    return rig


def assign_skin_weights(obj, rig, weight_fn, use_index=False):
    obj.parent = rig
    mod = obj.modifiers.new(name="Armature", type="ARMATURE")
    mod.object = rig

    vgroups = {}
    for b_name, _, _, _ in BONE_DEFS:
        vgroups[b_name] = obj.vertex_groups.new(name=b_name)

    for v in obj.data.vertices:
        p = from_bl(v.co)
        raw = weight_fn(v.index, p) if use_index else weight_fn(p)
        items = [(k, float(w)) for k, w in raw.items() if w > 1e-5]
        items.sort(key=lambda kv: kv[1], reverse=True)
        items = items[:4]
        total = sum(w for _, w in items)
        if total <= 1e-6:
            items = [("pelvis", 1.0)]
            total = 1.0
        for b_name, w in items:
            vgroups[b_name].add([v.index], w / total, "REPLACE")


def parent_to_bone(obj, rig, bone_name):
    world_mat = obj.matrix_world.copy()
    obj.parent = rig
    obj.parent_type = "BONE"
    obj.parent_bone = bone_name
    bpy.context.view_layer.update()
    obj.matrix_world = world_mat
    bpy.context.view_layer.update()


def make_chain_weight_fn(stops):
    def eval_chain(val):
        if val <= stops[0][1]:
            return {stops[0][0]: 1.0}
        if val >= stops[-1][1]:
            return {stops[-1][0]: 1.0}
        for i in range(len(stops) - 1):
            n0, v0 = stops[i]
            n1, v1 = stops[i + 1]
            if v0 <= val <= v1:
                t = smoothstep(v0, v1, val)
                return {n0: 1.0 - t, n1: t}
        return {stops[-1][0]: 1.0}
    return eval_chain


def build_shiba_scene(output_path):
    bpy.ops.wm.read_factory_settings(use_empty=True)

    coat_img = generate_watercolor_texture(size=512)
    mats = create_materials(coat_img)

    head_obj = build_head(mats["Mat_Coat"])
    earR_obj, innerR_obj = build_ear(-1, mats["Mat_Coat"], mats["Mat_InnerEar"])
    earL_obj, innerL_obj = build_ear(1, mats["Mat_Coat"], mats["Mat_InnerEar"])
    torso_obj = build_torso(mats["Mat_Coat"])
    armR_obj, toes_armR, ts_armR = build_foreleg(-1, mats["Mat_Coat"], mats["Mat_Ink"])
    armL_obj, toes_armL, ts_armL = build_foreleg(1, mats["Mat_Coat"], mats["Mat_Ink"])
    hindR_obj, toes_hindR = build_hind(-1, mats["Mat_Coat"], mats["Mat_Ink"])
    hindL_obj, toes_hindL = build_hind(1, mats["Mat_Coat"], mats["Mat_Ink"])
    tail_obj = build_tail(mats["Mat_Coat"])
    collar_obj = build_collar(mats["Mat_Collar"])
    bell_obj = build_gold_bell(mats)

    face_objs = build_face_features(head_obj, mats)
    rig = build_armature()

    # Head: 100% rigid to head bone
    assign_skin_weights(head_obj, rig, lambda p: {"head": 1.0})

    # Ears: smooth blend at skull attach
    for side, ear_o, inn_o in [(-1, earR_obj, innerR_obj), (1, earL_obj, innerL_obj)]:
        bname = "earR" if side < 0 else "earL"
        assign_skin_weights(ear_o, rig, lambda p, bn=bname: (
            lambda w: {"head": 1.0 - w, bn: w}
        )(smoothstep(1.48, 1.60, p.y)))
        assign_skin_weights(inn_o, rig, lambda p, bn=bname: (
            lambda w: {"head": 1.0 - w, bn: w}
        )(smoothstep(1.48, 1.60, p.y)))

    # Torso: smooth spine chain
    torso_chain = make_chain_weight_fn([
        ("pelvis", 0.315),
        ("spine",  0.500),
        ("chest",  0.705),
        ("neck",   0.900),
        ("head",   1.055),
    ])
    assign_skin_weights(torso_obj, rig, lambda p: torso_chain(p.y))

    # Collar: rides cleanly on neck with gentle chest blend at bottom
    assign_skin_weights(collar_obj, rig, lambda p: (
        lambda w: {"chest": 1.0 - w, "neck": w}
    )(smoothstep(0.84, 0.93, p.y)))

    # Forelegs: 100% continuous monotonic parametric-t weight falloff
    for side, arm_o, toes, v_ts in [(-1, armR_obj, toes_armR, ts_armR), (1, armL_obj, toes_armL, ts_armL)]:
        sfx = "R" if side < 0 else "L"
        arm_chain = make_chain_weight_fn([
            ("chest",           0.04),
            (f"shoulder{sfx}",  0.19),
            (f"upperArm{sfx}",  0.34),
            (f"foreArm{sfx}",   0.56),
            (f"paw{sfx}",       0.78),
        ])

        def make_arm_weights(chain=arm_chain, v_ts=v_ts):
            def wfn(v_idx, p):
                return chain(v_ts[v_idx])
            return wfn

        assign_skin_weights(arm_o, rig, make_arm_weights(), use_index=True)
        for toe in toes:
            assign_skin_weights(toe, rig, lambda p, b=f"paw{sfx}": {b: 1.0})

    # Hind haunches + tucked hind paws
    for side, hind_o, toes in [(-1, hindR_obj, toes_hindR), (1, hindL_obj, toes_hindL)]:
        sfx = "R" if side < 0 else "L"
        assign_skin_weights(hind_o, rig, lambda p, b=f"hind{sfx}": (
            lambda w: {"pelvis": 1.0 - w, b: w}
        )(smoothstep(0.22, 0.34, abs(p.x))))
        for toe in toes:
            assign_skin_weights(toe, rig, lambda p, b=f"hind{sfx}": {b: 1.0})

    # Fluffier curled tail
    t_b1 = Vector((0.160, 0.220, -0.295))

    def tail_weights(p):
        d1 = (p - t_b1).length
        w_root = smoothstep(0.03, 0.16, d1)
        if p.y < 0.40 and p.x < 0.54:
            w2 = smoothstep(0.28, 0.50, p.x) * smoothstep(0.22, 0.40, p.y)
            return {"pelvis": 1.0 - w_root, "tail1": w_root * (1.0 - w2), "tail2": w_root * w2}
        else:
            w3 = smoothstep(0.48, 0.63, p.y) * smoothstep(0.60, 0.41, p.x)
            w1 = (1.0 - smoothstep(0.34, 0.50, p.y)) * 0.45
            return {"tail1": w1 * (1.0 - w3), "tail2": (1.0 - w1) * (1.0 - w3), "tail3": w3}

    assign_skin_weights(tail_obj, rig, tail_weights)

    # Parent face drivers rigidly to head bone; parent Shiba_Bell to neck bone at its top ring pivot!
    bpy.context.view_layer.update()
    for fname, fobj in face_objs.items():
        parent_to_bone(fobj, rig, "head")
    parent_to_bone(bell_obj, rig, "neck")

    total_tris = 0
    for obj in bpy.data.objects:
        if obj.type == "MESH":
            total_tris += sum(len(p.vertices) - 2 for p in obj.data.polygons)
    print(f"[build_shiba_glb] Total mesh triangles: {total_tris}")

    os.makedirs(os.path.dirname(os.path.abspath(output_path)), exist_ok=True)
    export_kwargs = dict(
        filepath=output_path,
        export_format="GLB",
        export_yup=True,
        export_apply=False,
        export_texcoords=True,
        export_normals=True,
        export_materials="EXPORT",
        export_extras=True,
        export_image_format="AUTO",
        export_skins=True,
        export_all_influences=False,
        export_def_bones=False,
        export_animations=False,
    )
    op_props = bpy.ops.export_scene.gltf.get_rna_type().properties
    if "export_vertex_color" in op_props:
        export_kwargs["export_vertex_color"] = "ACTIVE"
    if "export_all_vertex_colors" in op_props:
        export_kwargs["export_all_vertex_colors"] = True
    bpy.ops.export_scene.gltf(**export_kwargs)
    print(f"[build_shiba_glb] Exported {output_path} ({os.path.getsize(output_path)} bytes)")


def main():
    argv = sys.argv
    if "--" in argv:
        argv = argv[argv.index("--") + 1:]
    else:
        argv = ["RuaKey/Resources/BuddyScene/shiba.glb"]
    parser = argparse.ArgumentParser()
    parser.add_argument("output")
    args = parser.parse_args(argv)
    build_shiba_scene(args.output)


if __name__ == "__main__":
    main()
