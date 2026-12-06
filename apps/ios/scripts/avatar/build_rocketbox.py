"""A Microsoft Rocketbox avatar (MIT) → AvatarHead.usdz: head and shoulders,
textured, with ARKit's 52 blend shapes.

Rocketbox's `*_facial.fbx` files carry ARKit-compatible shapes (AK_01_BrowDownLeft
… AK_52_TongueOut, by Fang Ma and Matias Volonte, 2022) next to visemes and
FACS. This keeps the mesh above the chest in its bind pose (A-pose: the arms
go down out of the picture), drops the skeleton, and writes the AK shapes as
UsdSkel blend shapes named the ARKit way (AK_25_JawOpen → jawOpen). Three
materials: head (skin, eyes, teeth), body (clothes), and opacity (hair,
brows, lashes: cards with an opacity mask, blended; the app takes their
highlights off, see AvatarView's dullHair).

Usage: build_rocketbox.py <facial.fbx> <textures dir> <prefix e.g. f007> <out.usdz>
"""
import os
import re
import sys
import tempfile

import numpy as np
from PIL import Image
from pxr import Gf, Sdf, Usd, UsdGeom, UsdShade, UsdSkel, UsdUtils, Vt

sys.path.insert(0, os.path.dirname(__file__))
import fbx  # noqa: E402

source, textures, prefix, out = sys.argv[1:5]
KEEP_BELOW_CHIN = 26.0  # cm of chest kept under the chin
ROUGHNESS = {"body": 0.85, "opacity": 0.6}  # the head reads its own from the specular map

root = fbx.read(source)
objects = root.find("Objects")
by_id = {o.props[0]: o for o in objects.children}
children = {}
for c in root.find("Connections").all("C"):
    children.setdefault(c.props[2], []).append((c.props[1], c.props[3] if len(c.props) > 3 else None))

geometry = next(o for o in objects.all("Geometry") if o.props[2] == "Mesh")
points = geometry.find("Vertices").props[0].reshape(-1, 3)
corners = geometry.find("PolygonVertexIndex").props[0]
uv_layer = geometry.find("LayerElementUV")
uvs = uv_layer.find("UV").props[0].reshape(-1, 2)
uv_index = uv_layer.find("UVIndex").props[0]
material_of = geometry.find("LayerElementMaterial").find("Materials").props[0]

# Polygons: FBX ends each one with a negative (bitwise-not) index.
faces, face_corners, start = [], [], 0
for i, index in enumerate(corners):
    if index < 0:
        faces.append([int(v) if v >= 0 else int(~v) for v in corners[start:i + 1]])
        face_corners.append(list(range(start, i + 1)))
        start = i + 1

# The model's material slots, in connection order.
model = next(o for o in objects.all("Model") if o.props[2] == "Mesh")
slots = [by_id[c] for c, _ in children.get(model.props[0], []) if c in by_id and by_id[c].name == "Material"]
slot_names = [fbx.object_name(m).split("_")[-1] for m in slots]  # m002_head → head

# Z-up centimetres → Y-up (the model is turned -90° about X); face toward +Z.
def y_up(v):
    return np.stack([v[:, 0], v[:, 2], -v[:, 1]], axis=1)

def moved_by(ark_name):
    """Vertices an ARKit shape moves (AK_09_EyeBlinkLeft → its indices)."""
    for channel in objects.all("Deformer"):
        if channel.props[2] == "BlendShapeChannel" and fbx.object_name(channel).endswith("_" + ark_name):
            shape = next(by_id[c] for c, _ in children[channel.props[0]] if c in by_id)
            offsets = shape.find("Vertices").props[0].reshape(-1, 3)
            # Some files list vertices the shape leaves in place.
            return shape.find("Indexes").props[0][np.linalg.norm(offsets, axis=1) > 0.05]
    sys.exit(f"{source}: no {ark_name} shape")


base = y_up(points)
head_top = base[:, 1].max()
# The eyelids are in front of the head (a ponytail may reach further back
# than the nose does forward).
lids = base[moved_by("EyeBlinkLeft")]
head = base[base[:, 1] > lids[:, 1].mean() - 15]
flip = lids[:, 2].mean() < (head[:, 2].min() + head[:, 2].max()) / 2
if flip:  # Rotate 180° about Y so the face looks at the camera.
    base = base * np.array([-1, 1, -1])
# The chin: the lowest point the jaw moves.
chin = base[moved_by("JawOpen"), 1].min()
cut = chin - KEEP_BELOW_CHIN
kept = [i for i, f in enumerate(faces) if base[f, 1].min() > cut]
used = sorted({v for i in kept for v in faces[i]})
remap = {old: new for new, old in enumerate(used)}
mesh_faces = [[remap[v] for v in faces[i]] for i in kept]
mesh_corners = [c for i in kept for c in face_corners[i]]
mesh_materials = [int(material_of[i]) for i in kept]
used = np.array(used)
points_kept = base[used]
print(f"{len(used)} vertices, {len(mesh_faces)} faces; head top {head_top:.0f} cm, chin {chin:.0f}, cut {cut:.0f}")


def normals(p, polygons):
    result = np.zeros_like(p)
    for f in polygons:
        a = p[f[0]]
        for i in range(1, len(f) - 1):
            n = np.cross(p[f[i]] - a, p[f[i + 1]] - a)
            for index in (f[0], f[i], f[i + 1]):
                result[index] += n
    return result / np.maximum(np.linalg.norm(result, axis=1, keepdims=True), 1e-12)


base_normals = normals(points_kept, mesh_faces)

# ARKit shapes: channel "blendShape1.AK_25_JawOpen" → shape geometry with offsets.
shapes = []
for channel in objects.all("Deformer"):
    if channel.props[2] != "BlendShapeChannel":
        continue
    match = re.search(r"AK_\d+_(\w+)$", fbx.object_name(channel))
    if not match:
        continue
    name = match.group(1)[0].lower() + match.group(1)[1:]
    shape = next(by_id[c] for c, _ in children[channel.props[0]] if c in by_id)
    offsets = np.zeros_like(points)
    offsets[shape.find("Indexes").props[0]] = shape.find("Vertices").props[0].reshape(-1, 3)
    offsets = y_up(offsets)[used]
    if flip:
        offsets = offsets * np.array([-1, 1, -1])
    moved = np.linalg.norm(offsets, axis=1)
    normal_offsets = normals(points_kept + offsets, mesh_faces) - base_normals
    indices = np.nonzero((moved > 1e-4) | (np.linalg.norm(normal_offsets, axis=1) > 1e-3))[0]
    if len(indices):
        shapes.append((name, indices, offsets[indices], normal_offsets[indices]))
print(f"{len(shapes)} ARKit blend shapes: {', '.join(n for n, *_ in shapes[:6])}…")


def texture(name, size, mode):
    path = os.path.join(textures, f"{prefix}_{name}.tga")
    if not os.path.exists(path):
        return None
    image = Image.open(path)
    image = image.convert(mode)
    if image.width > size:
        image = image.resize((size, size), Image.LANCZOS)
    return image


def box_blur(x, radius):
    for axis in (0, 1):
        pad = [(0, 0)] * x.ndim
        pad[axis] = (radius + 1, radius)
        summed = np.cumsum(np.pad(x, pad, mode="edge"), axis=axis)
        n = x.shape[axis]
        x = (np.take(summed, np.arange(2 * radius + 1, 2 * radius + 1 + n), axis=axis)
             - np.take(summed, np.arange(n), axis=axis)) / (2 * radius + 1)
    return x


def bled(rgba):
    """Hair cards: the colour of the strands spread into their transparent
    surroundings (black there), so filtering and the alpha cut leave no dark
    or grey fringe."""
    array = np.asarray(rgba).astype(np.float32) / 255
    rgb, alpha = array[..., :3], array[..., 3:]
    result, done = rgb.copy(), alpha[..., 0] >= 0.6
    for radius in (1, 2, 4, 8, 16, 32, 64):
        weight = box_blur(alpha, radius)
        colour = box_blur(rgb * alpha, radius) / np.maximum(weight, 1e-6)
        take = ~done & (weight[..., 0] > 0.02)
        result[take] = colour[take]
        done |= take
    array[..., :3] = result
    return Image.fromarray((array * 255 + 0.5).clip(0, 255).astype(np.uint8), "RGBA")


def roughness_from(specular):
    """Rocketbox's specular maps are dark on skin and bright on eyes, lips and
    teeth: shiny where bright."""
    s = np.asarray(specular.convert("L")).astype(np.float32) / 255
    return Image.fromarray(((0.72 - 0.9 * s).clip(0.18, 0.8) * 255).astype(np.uint8), "L")


with tempfile.TemporaryDirectory() as tmp:
    os.makedirs(os.path.join(tmp, "textures"))
    files = {}
    for name, size, mode, ext in [("head_color", 2048, "RGB", "jpg"), ("head_normal", 1024, "RGB", "png"),
                                  ("head_specular", 1024, "RGB", "png"),
                                  ("body_color", 1024, "RGB", "jpg"), ("body_normal", 1024, "RGB", "png"),
                                  ("opacity_color", 2048, "RGBA", "png")]:
        image = texture(name, size, mode)
        if image is None:
            continue
        if name == "opacity_color":
            image = bled(image).resize((1024, 1024), Image.LANCZOS)
            # The mask on its own, grey: RealityKit takes opacity from a
            # texture's first channel, not from a colour texture's alpha.
            mask = "textures/opacity_mask.png"
            image.getchannel("A").save(os.path.join(tmp, mask))
            files["opacity_mask"] = mask
            image = image.convert("RGB")
            ext = "jpg"
        if name == "head_specular":
            name, image = "head_roughness", roughness_from(image)
        relative = f"textures/{name}.{ext}"
        image.save(os.path.join(tmp, relative), quality=90) if ext == "jpg" else image.save(os.path.join(tmp, relative))
        files[name] = relative

    layer = os.path.join(tmp, "AvatarHead.usdc")
    stage = Usd.Stage.CreateNew(layer)
    UsdGeom.SetStageUpAxis(stage, UsdGeom.Tokens.y)
    UsdGeom.SetStageMetersPerUnit(stage, 0.01)
    avatar = UsdSkel.Root.Define(stage, "/Avatar")
    stage.SetDefaultPrim(avatar.GetPrim())

    skeleton = UsdSkel.Skeleton.Define(stage, "/Avatar/Skeleton")
    skeleton.CreateJointsAttr(["root"])
    skeleton.CreateBindTransformsAttr(Vt.Matrix4dArray([Gf.Matrix4d(1)]))
    skeleton.CreateRestTransformsAttr(Vt.Matrix4dArray([Gf.Matrix4d(1)]))
    animation = UsdSkel.Animation.Define(stage, "/Avatar/Skeleton/Face")
    animation.CreateBlendShapesAttr([n for n, *_ in shapes])
    animation.CreateBlendShapeWeightsAttr(Vt.FloatArray([0.0] * len(shapes)))
    UsdSkel.BindingAPI.Apply(skeleton.GetPrim()).CreateAnimationSourceRel().SetTargets([animation.GetPath()])

    mesh = UsdGeom.Mesh.Define(stage, "/Avatar/Head")
    mesh.CreatePointsAttr(Vt.Vec3fArray.FromNumpy(points_kept.astype(np.float32)))
    mesh.CreateFaceVertexCountsAttr([len(f) for f in mesh_faces])
    mesh.CreateFaceVertexIndicesAttr([v for f in mesh_faces for v in f])
    mesh.CreateNormalsAttr(Vt.Vec3fArray.FromNumpy(base_normals.astype(np.float32)))
    mesh.SetNormalsInterpolation(UsdGeom.Tokens.vertex)
    mesh.CreateSubdivisionSchemeAttr(UsdGeom.Tokens.none)
    mesh.CreateExtentAttr([Gf.Vec3f(*points_kept.min(0)), Gf.Vec3f(*points_kept.max(0))])
    st = UsdGeom.PrimvarsAPI(mesh).CreatePrimvar("st", Sdf.ValueTypeNames.TexCoord2fArray,
                                                    UsdGeom.Tokens.faceVarying)
    st.Set(Vt.Vec2fArray.FromNumpy(uvs.astype(np.float32)))
    st.SetIndices(Vt.IntArray.FromNumpy(uv_index[mesh_corners].astype(np.int32)))

    binding = UsdSkel.BindingAPI.Apply(mesh.GetPrim())
    binding.CreateSkeletonRel().SetTargets([skeleton.GetPath()])
    binding.CreateJointIndicesPrimvar(constant=True, elementSize=1).Set([0])
    binding.CreateJointWeightsPrimvar(constant=True, elementSize=1).Set([1.0])
    binding.CreateGeomBindTransformAttr(Gf.Matrix4d(1))
    targets = []
    for name, indices, offsets, normal_offsets in shapes:
        shape = UsdSkel.BlendShape.Define(stage, mesh.GetPath().AppendChild(name))
        shape.CreateOffsetsAttr(Vt.Vec3fArray.FromNumpy(offsets.astype(np.float32)))
        shape.CreateNormalOffsetsAttr(Vt.Vec3fArray.FromNumpy(normal_offsets.astype(np.float32)))
        shape.CreatePointIndicesAttr(Vt.IntArray.FromNumpy(indices.astype(np.int32)))
        targets.append(shape.GetPath())
    binding.CreateBlendShapesAttr([n for n, *_ in shapes])
    binding.CreateBlendShapeTargetsRel().SetTargets(targets)

    UsdGeom.Scope.Define(stage, "/Avatar/Materials")
    bindings = UsdShade.MaterialBindingAPI.Apply(mesh.GetPrim())

    def texture_node(material_path, label, file, colour_space, scale=None, bias=None):
        """One UsdUVTexture per file: its outputs feed the surface (RealityKit
        ignored opacity read from a second node on the same file)."""
        reader = UsdShade.Shader.Get(stage, f"{material_path}/st")
        if not reader:
            reader = UsdShade.Shader.Define(stage, f"{material_path}/st")
            reader.CreateIdAttr("UsdPrimvarReader_float2")
            reader.CreateInput("varname", Sdf.ValueTypeNames.String).Set("st")
            reader.CreateOutput("result", Sdf.ValueTypeNames.Float2)
        node = UsdShade.Shader.Define(stage, f"{material_path}/{label}")
        node.CreateIdAttr("UsdUVTexture")
        node.CreateInput("file", Sdf.ValueTypeNames.Asset).Set(file)
        node.CreateInput("st", Sdf.ValueTypeNames.Float2).ConnectToSource(reader.ConnectableAPI(), "result")
        node.CreateInput("sourceColorSpace", Sdf.ValueTypeNames.Token).Set(colour_space)
        if scale is not None:
            node.CreateInput("scale", Sdf.ValueTypeNames.Float4).Set(Gf.Vec4f(*scale))
            node.CreateInput("bias", Sdf.ValueTypeNames.Float4).Set(Gf.Vec4f(*bias))
        return node

    def connect(shader, input_name, node, output, kind):
        node.CreateOutput(output, kind)
        shader.CreateInput(input_name, kind).ConnectToSource(node.ConnectableAPI(), output)

    for slot, name in enumerate(slot_names):
        indices = [i for i, m in enumerate(mesh_materials) if m == slot]
        if not indices:
            continue
        path = f"/Avatar/Materials/{name}"
        material = UsdShade.Material.Define(stage, path)
        shader = UsdShade.Shader.Define(stage, f"{path}/Surface")
        shader.CreateIdAttr("UsdPreviewSurface")
        shader.CreateInput("metallic", Sdf.ValueTypeNames.Float).Set(0.0)
        rough = files.get(f"{name}_roughness")
        if rough:
            connect(shader, "roughness", texture_node(path, "roughnessTexture", rough, "raw"), "r",
                    Sdf.ValueTypeNames.Float)
        else:
            shader.CreateInput("roughness", Sdf.ValueTypeNames.Float).Set(ROUGHNESS.get(name, 0.6))
        colour = files.get(f"{name}_color")
        if colour:
            node = texture_node(path, "colorTexture", colour, "sRGB")
            connect(shader, "diffuseColor", node, "rgb", Sdf.ValueTypeNames.Float3)
        mask = files.get(f"{name}_mask")
        if mask:  # Hair, brows, lashes: cut out where the mask is dark.
            connect(shader, "opacity", texture_node(path, "opacityTexture", mask, "raw"), "r",
                    Sdf.ValueTypeNames.Float)
        normal = files.get(f"{name}_normal")
        if normal:
            connect(shader, "normal", texture_node(path, "normalTexture", normal, "raw", scale=(2, 2, 2, 1),
                                                   bias=(-1, -1, -1, 0)), "rgb", Sdf.ValueTypeNames.Normal3f)
        material.CreateSurfaceOutput().ConnectToSource(shader.ConnectableAPI(), "surface")
        subset = UsdShade.MaterialBindingAPI.CreateMaterialBindSubset(
            bindings, name, Vt.IntArray(indices), UsdGeom.Tokens.face)
        UsdShade.MaterialBindingAPI.Apply(subset.GetPrim()).Bind(material)
    bindings.SetMaterialBindSubsetsFamilyType(UsdGeom.Tokens.partition)
    stage.GetRootLayer().Save()

    if os.path.exists(out):
        os.remove(out)
    cwd = os.getcwd()
    os.chdir(tmp)  # Package paths relative to the layer.
    try:
        if not UsdUtils.CreateNewUsdzPackage(Sdf.AssetPath("AvatarHead.usdc"), os.path.abspath(os.path.join(cwd, out))
                                             if not os.path.isabs(out) else out):
            sys.exit("Could not write " + out)
    finally:
        os.chdir(cwd)
print(f"{out}: {os.path.getsize(out) / 1e6:.1f} MB, {len(shapes)} blend shapes, materials {slot_names}")
