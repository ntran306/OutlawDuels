"""OutlawDuels 3D models, built from scratch in Blender (docs/AIM_AND_VISUALS.md §7).

Run headless:  blender -b --factory-startup -P tools/blender/models.py -- <out_dir>

Writes into <out_dir>:
  target_outlaw.usdc   plywood outlaw cut-out with the scoring rings on its chest; origin at
                       the ring centre, front facing +Z, Y up (after the turn in `finish`)
  dummy.usdc           burlap training dummy's upper body, scoring rings on its chest; origin
                       at the ring centre
  dummy_base.usdc      its base and spring; origin on the floor (the app adds the post)
  hand_cocked.png      finger-gun hand outline, thumb up (calibration and briefing art)
  hand_fired.png       the same with the thumb dropped
tools/blender/package_models.py then sets the USD stage metadata and packs each .usdc as an
ARKit .usdz. Every shape is made here, so nothing is downloaded and everything is ours.

Hand proportions: U.S. Army hand anthropometry (Greiner 1991, NATICK/TR-92/011), male means:
index finger length 75.3 mm, index tip to wrist crease 185.2 mm, thumb length 69.7 mm,
index PIP joint breadth 23.0 mm, thumb IP joint breadth 24.0 mm. Segment split of the index
finger 40 / 23 / 17 mm (proximal / middle / distal).

Colours are the High Noon palette of docs/GUI.md.
"""

import math
import os
import sys

import bmesh
import bpy
from mathutils import Matrix, Vector


def hex_color(value):
    """sRGB hex -> linear RGBA, as Blender's colour inputs expect."""
    def lin(c):
        c = c / 255.0
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4
    return (lin((value >> 16) & 255), lin((value >> 8) & 255), lin(value & 255), 1.0)


PALETTE = {
    "night": 0x1A0F14, "cream": 0xFFF1D6, "sun": 0xF6B642, "ember": 0xE2572B,
    "plum": 0x5B1E3A, "dust": 0xC9A77C, "wood": 0xB07A45, "woodDark": 0x5B3A22,
    "hat": 0x6B3E26, "rope": 0x8A6A44, "metal": 0x6E6A66, "face": 0xD9B48A,
}

_materials = {}


def material(name):
    if name in _materials:
        return _materials[name]
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    bsdf = mat.node_tree.nodes.get("Principled BSDF")
    bsdf.inputs["Base Color"].default_value = hex_color(PALETTE[name])
    bsdf.inputs["Roughness"].default_value = 0.85
    bsdf.inputs["Metallic"].default_value = 0.0
    _materials[name] = mat
    return mat


# Blender is Z up with the front toward -Y. The app wants Y up with the front toward +Z:
# a -90 degree turn about X maps (x, y, z) to (x, z, -y).
TURN = Matrix.Rotation(-math.pi / 2, 4, "X")


def finish(bm, name, mat_name, smooth=True, turn=True):
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces[:])
    if turn:
        bmesh.ops.transform(bm, matrix=TURN, verts=bm.verts)
    for face in bm.faces:
        face.smooth = smooth
    bmesh.ops.triangulate(bm, faces=bm.faces[:], quad_method="BEAUTY", ngon_method="BEAUTY")
    mesh = bpy.data.meshes.new(name)
    bm.to_mesh(mesh)
    bm.free()
    mesh.materials.append(material(mat_name))
    obj = bpy.data.objects.new(name, mesh)
    bpy.context.scene.collection.objects.link(obj)
    return obj


def place(bm, geom_verts, matrix):
    bmesh.ops.transform(bm, matrix=matrix, verts=geom_verts)


def align_z_to(direction):
    """Rotation taking +Z to `direction`."""
    d = Vector(direction).normalized()
    return Vector((0, 0, 1)).rotation_difference(d).to_matrix().to_4x4()


def add_cylinder(bm, p0, p1, radius, segments=20):
    p0, p1 = Vector(p0), Vector(p1)
    length = (p1 - p0).length
    res = bmesh.ops.create_cone(
        bm, cap_ends=True, cap_tris=False, segments=segments, radius1=radius, radius2=radius, depth=length)
    m = Matrix.Translation((p0 + p1) / 2) @ align_z_to(p1 - p0)
    place(bm, res["verts"], m)


def add_sphere(bm, centre, radius, scale=(1, 1, 1), segments=20, rings=12):
    res = bmesh.ops.create_uvsphere(bm, u_segments=segments, v_segments=rings, radius=radius)
    m = Matrix.Translation(centre) @ Matrix.Diagonal((scale[0], scale[1], scale[2], 1))
    place(bm, res["verts"], m)


def add_capsule(bm, p0, p1, radius, segments=16):
    add_cylinder(bm, p0, p1, radius, segments)
    add_sphere(bm, p0, radius, segments=segments, rings=10)
    add_sphere(bm, p1, radius, segments=segments, rings=10)


def add_box(bm, centre, size):
    res = bmesh.ops.create_cube(bm, size=1.0)
    m = Matrix.Translation(centre) @ Matrix.Diagonal((size[0], size[1], size[2], 1))
    place(bm, res["verts"], m)


def add_prism(bm, outline_xz, y_front, depth):
    """A flat shape in the X-Z plane (outline counter-clockwise seen from the front, -Y),
    extruded `depth` back from `y_front`."""
    front = [bm.verts.new((x, y_front, z)) for (x, z) in outline_xz]
    back = [bm.verts.new((x, y_front + depth, z)) for (x, z) in outline_xz]
    bm.faces.new(front)
    bm.faces.new(list(reversed(back)))
    n = len(outline_xz)
    for i in range(n):
        j = (i + 1) % n
        bm.faces.new((front[i], back[i], back[j], front[j]))


def add_disc_y(bm, centre_x, centre_z, y, radius, depth, segments=48):
    """A disc facing -Y (the front) at depth `y`."""
    add_cylinder(bm, (centre_x, y + depth, centre_z), (centre_x, y, centre_z), radius, segments)


def clear():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    _materials.clear()


def export_usd(path):
    bpy.ops.wm.usd_export(filepath=path, export_materials=True)


# --------------------------------------------------------------------------------------------
# Outlaw cut-out target. Ring radius 0.25 m = Tuning.rangeTargetRadiusM; the rings are those of
# RangeScene (rim 1.06, outer 1.0, middle 0.60, bull 0.28 of the radius).

RING_R = 0.25
PLY = 0.025          # plywood thickness
FRONT = -PLY / 2     # front face, Blender -Y side


def build_target(out_dir):
    clear()
    # Body: shoulders to the hinge.
    bm = bmesh.new()
    add_prism(bm, [(-0.30, 0.17), (-0.33, 0.12), (-0.27, -0.45), (0.27, -0.45), (0.33, 0.12), (0.30, 0.17)],
              FRONT, PLY)
    finish(bm, "Body", "plum", smooth=False)
    # Head and neck.
    bm = bmesh.new()
    add_cylinder(bm, (0, FRONT + PLY, 0.30), (0, FRONT, 0.30), 0.11, 32)
    add_box(bm, (0, 0, 0.18), (0.10, PLY, 0.06))
    finish(bm, "Head", "face", smooth=False)
    # Bandana: a triangle under the chin.
    bm = bmesh.new()
    add_prism(bm, [(-0.10, 0.21), (0.0, 0.12), (0.10, 0.21)], FRONT - 0.002, 0.004)
    finish(bm, "Bandana", "ember", smooth=False)
    # Hat: brim and crown.
    bm = bmesh.new()
    add_prism(bm, [(-0.25, 0.37), (0.25, 0.37), (0.22, 0.405), (-0.22, 0.405)], FRONT - 0.001, PLY + 0.002)
    add_prism(bm, [(-0.12, 0.40), (0.12, 0.40), (0.10, 0.56), (0.03, 0.53), (-0.03, 0.53), (-0.10, 0.56)],
              FRONT - 0.001, PLY + 0.002)
    finish(bm, "Hat", "hat", smooth=False)
    # Rings on the chest, back to front, 1 mm apart.
    for index, (scale, colour) in enumerate([(1.06, "night"), (1.0, "cream"), (0.60, "sun"), (0.28, "ember")]):
        bm = bmesh.new()
        add_disc_y(bm, 0.0, 0.0, FRONT - 0.001 * (index + 1), RING_R * scale, 0.001)
        finish(bm, f"Ring{index}", colour, smooth=False)
    # Hinge at the bottom edge: a rod along X and two leaves.
    bm = bmesh.new()
    add_cylinder(bm, (-0.20, 0, -0.45), (0.20, 0, -0.45), 0.012, 16)
    add_box(bm, (0, 0.02, -0.465), (0.30, 0.03, 0.02))
    finish(bm, "Hinge", "metal")
    export_usd(os.path.join(out_dir, "target_outlaw.usdc"))
    render_front(os.path.join(out_dir, "preview_target.png"), 0.04, 1.2)


# --------------------------------------------------------------------------------------------
# Training dummy, in two parts so the app can stand it at any height: the upper body (origin
# at the centre of the chest rings, which match the scoring rings) and the base with its
# spring (origin on the floor). The app joins them with a wooden post and tips everything
# above the spring when it is hit.

def build_dummy(out_dir):
    clear()
    bm = bmesh.new()
    add_sphere(bm, (0, 0, 0), 1.0, scale=(0.27, 0.17, 0.32), segments=28, rings=16)
    add_capsule(bm, (-0.22, 0, 0.16), (-0.40, 0, 0.13), 0.065)
    add_capsule(bm, (0.22, 0, 0.16), (0.40, 0, 0.13), 0.065)
    add_sphere(bm, (0, 0, 0.42), 0.12, segments=28, rings=16)
    finish(bm, "Sack", "dust")
    bm = bmesh.new()
    add_cylinder(bm, (-0.44, 0, 0.16), (0.44, 0, 0.16), 0.03, 16)
    finish(bm, "Crossbar", "wood")
    bm = bmesh.new()
    for z, r in [(-0.24, 0.21), (0.23, 0.17)]:
        add_cylinder(bm, (0, 0, z), (0, 0, z + 0.03), r, 28)
    add_cylinder(bm, (0, 0, 0.27), (0, 0, 0.32), 0.07, 20)
    for x in (-0.36, 0.36):
        add_cylinder(bm, (x - 0.015, 0, 0.135), (x + 0.015, 0, 0.135), 0.07, 20)
    finish(bm, "Rope", "rope")
    # Stitched X eyes on the front of the head (front is -Y).
    bm = bmesh.new()
    for ex in (-0.04, 0.04):
        for angle in (math.radians(45), math.radians(-45)):
            res = bmesh.ops.create_cube(bm, size=1.0)
            m = (Matrix.Translation((ex, -0.117, 0.445)) @ Matrix.Rotation(angle, 4, "Y")
                 @ Matrix.Diagonal((0.045, 0.006, 0.008, 1)))
            place(bm, res["verts"], m)
    finish(bm, "Eyes", "night", smooth=False)
    # Scoring rings on the chest, the radii of RangeScene (outer 1.0, middle 0.60, bull 0.28).
    for index, (scale, colour) in enumerate([(1.0, "cream"), (0.60, "sun"), (0.28, "ember")]):
        bm = bmesh.new()
        add_disc_y(bm, 0.0, 0.0, -0.172 - 0.002 * index, RING_R * scale, 0.002)
        finish(bm, f"Ring{index}", colour, smooth=False)
    # Hat.
    bm = bmesh.new()
    add_cylinder(bm, (0, 0, 0.510), (0, 0, 0.530), 0.20, 40)
    add_cylinder(bm, (0, 0, 0.528), (0, 0, 0.63), 0.10, 32)
    finish(bm, "Hat", "hat")
    bm = bmesh.new()
    add_cylinder(bm, (0, 0, 0.528), (0, 0, 0.55), 0.103, 32)
    finish(bm, "HatBand", "ember")
    export_usd(os.path.join(out_dir, "dummy.usdc"))
    render_front(os.path.join(out_dir, "preview_dummy.png"), 0.15, 1.1)

    clear()
    bm = bmesh.new()
    add_cylinder(bm, (0, 0, 0), (0, 0, 0.06), 0.22, 32)
    finish(bm, "Base", "woodDark")
    bm = bmesh.new()
    add_cylinder(bm, (0, 0, 0.06), (0, 0, 0.32), 0.045, 20)
    for k in range(5):
        z = 0.09 + k * 0.05
        add_cylinder(bm, (0, 0, z), (0, 0, z + 0.014), 0.07, 24)
    finish(bm, "Spring", "metal")
    export_usd(os.path.join(out_dir, "dummy_base.usdc"))


# --------------------------------------------------------------------------------------------
# Finger-gun hand (right hand), Blender axes: index finger along +Y, thumb up (+Z), palm toward
# -X. Wrist crease at y = 0. Only rendered as outlines; not turned for USD.

INDEX = [(0.0, 0.105, 0.030), (0.0, 0.145, 0.032), (0.0, 0.168, 0.033), (0.0, 0.185, 0.033)]
INDEX_R = [0.0115, 0.0105, 0.0095]
CURLED = [0.011, -0.009, -0.027]                      # middle, ring, little knuckle heights
THUMB_UP = [(-0.012, 0.030, 0.034), (-0.016, 0.062, 0.060), (-0.013, 0.071, 0.088), (-0.010, 0.074, 0.112)]
THUMB_DOWN = [(-0.012, 0.030, 0.034), (-0.016, 0.062, 0.060), (-0.012, 0.090, 0.058), (-0.008, 0.108, 0.047)]
THUMB_R = [0.0135, 0.0125, 0.012]


def build_hand(thumb):
    clear()
    bm = bmesh.new()
    add_box(bm, (0.0, 0.055, 0.0), (0.030, 0.100, 0.082))
    add_capsule(bm, (0.0, -0.022, -0.004), (0.0, 0.012, -0.004), 0.027)
    for i in range(3):
        add_capsule(bm, INDEX[i], INDEX[i + 1], INDEX_R[i])
    for z in CURLED:
        knuckle = (0.0, 0.100, z)
        pip = (-0.020, 0.124, z)
        dip = (-0.032, 0.106, z)
        tip = (-0.024, 0.090, z)
        add_capsule(bm, knuckle, pip, 0.0105)
        add_capsule(bm, pip, dip, 0.0098)
        add_capsule(bm, dip, tip, 0.0090)
    for i in range(3):
        add_capsule(bm, thumb[i], thumb[i + 1], THUMB_R[i])
    return finish(bm, "Hand", "cream", turn=False)


def render_front(path, centre_z, ortho_scale):
    """A front view of the current scene (seen by the shooter), for checking the shape in the
    CI log (tools/blender/ascii_preview.py). Not shipped."""
    scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.samples = 4
    scene.render.film_transparent = True
    scene.render.resolution_x = 256
    scene.render.resolution_y = 256
    scene.render.image_settings.file_format = "PNG"
    scene.render.image_settings.color_mode = "RGBA"
    cam_data = bpy.data.cameras.new("Front")
    cam_data.type = "ORTHO"
    cam_data.ortho_scale = ortho_scale
    cam = bpy.data.objects.new("Front", cam_data)
    scene.collection.objects.link(cam)
    # After the turn the front faces +Z and Y is up: look along -Z from in front.
    target = Vector((0.0, centre_z, 0.0))
    cam.location = target + Vector((0.0, 0.0, 3.0))
    cam.rotation_euler = (target - cam.location).to_track_quat("-Z", "Y").to_euler()
    scene.camera = cam
    scene.render.filepath = path
    bpy.ops.render.render(write_still=True)
    bpy.data.objects.remove(cam)


def render_outline(obj, path):
    scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.samples = 16
    scene.render.film_transparent = True
    scene.render.resolution_x = 512
    scene.render.resolution_y = 512
    scene.render.image_settings.file_format = "PNG"
    scene.render.image_settings.color_mode = "RGBA"
    # Flat cream: an emission shader, so the picture is a clean silhouette.
    mat = bpy.data.materials.new("Outline")
    mat.use_nodes = True
    nodes = mat.node_tree.nodes
    nodes.clear()
    emission = nodes.new("ShaderNodeEmission")
    emission.inputs["Color"].default_value = hex_color(PALETTE["cream"])
    emission.inputs["Strength"].default_value = 1.0
    output = nodes.new("ShaderNodeOutputMaterial")
    mat.node_tree.links.new(emission.outputs["Emission"], output.inputs["Surface"])
    obj.data.materials.clear()
    obj.data.materials.append(mat)
    world = bpy.data.worlds.new("World")
    world.use_nodes = True
    world.node_tree.nodes["Background"].inputs["Strength"].default_value = 0.0
    scene.world = world
    # Side view from +X: index finger to the right, thumb up.
    cam_data = bpy.data.cameras.new("Cam")
    cam_data.type = "ORTHO"
    cam_data.ortho_scale = 0.26
    cam = bpy.data.objects.new("Cam", cam_data)
    scene.collection.objects.link(cam)
    target = Vector((0.0, 0.082, 0.035))
    cam.location = target + Vector((0.5, 0.0, 0.0))
    cam.rotation_euler = (target - cam.location).to_track_quat("-Z", "Y").to_euler()
    scene.camera = cam
    scene.render.filepath = path
    bpy.ops.render.render(write_still=True)


def main():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    out_dir = os.path.abspath(argv[0] if argv else "build/models")
    os.makedirs(out_dir, exist_ok=True)
    build_target(out_dir)
    build_dummy(out_dir)
    render_outline(build_hand(THUMB_UP), os.path.join(out_dir, "hand_cocked.png"))
    render_outline(build_hand(THUMB_DOWN), os.path.join(out_dir, "hand_fired.png"))
    print("models written to", out_dir)


main()
