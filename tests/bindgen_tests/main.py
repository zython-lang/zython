# Usa la biblioteca `geo` a través de las declaraciones que genera
# `zy bindgen geo.h` (geo.py, que el run.sh regenera en cada pasada).
import math
from geo import (
    GEO_VERSION, GEO_MASK, GEO_SCALE, GEO_NAME, GEO_POINTS, GEO_LINES, GEO_TRIANGLES,
    GeoVec3, GeoMat4,
    geo_mesh_new, geo_mesh_free, geo_mesh_name, geo_mesh_mode, geo_mesh_upload,
    geo_mesh_sum, geo_mesh_squares, geo_mesh_each,
    geo_vec_scale, geo_vec_dot, geo_mat_identity,
    geo_clamp_u8, geo_big, geo_is_even,
)

visitados = [0]


def visitar(i: i32, v: f32) -> i32:
    visitados[0] += 1
    return 1 if v > 2.5 else 0


print(GEO_VERSION, GEO_MASK, GEO_SCALE, GEO_NAME)
print(GEO_POINTS, GEO_LINES, GEO_TRIANGLES)

mesh = geo_mesh_new("cubo", GEO_TRIANGLES)
print(geo_mesh_name(mesh), geo_mesh_mode(mesh))

# Vértices en un array float32: C los lee del mismo buffer.
verts = math.array([1.0, 2.0, 3.0, 4.0], dtype=math.float32)
print(geo_mesh_upload(mesh, verts, 4))
print(geo_mesh_sum(mesh))

# C escribe en un array de Zython.
sq = math.zeros(4, dtype=math.float32)
geo_mesh_squares(mesh, sq)
print(sq)

# Un callback de Zython llamado desde C.
print(geo_mesh_each(mesh, visitar), visitados[0])
geo_mesh_free(mesh)

# Structs con layout de C, por puntero.
v = GeoVec3(1.0, 2.0, 3.0, 7)
geo_vec_scale(v, 2.0)
print(v.x, v.y, v.z, v.id)
w = GeoVec3(1.0, 0.0, 1.0, 0)
print(geo_vec_dot(v, w))

m = GeoMat4([0.0] * 16)
geo_mat_identity(m)
print(m.m[0], m.m[1], m.m[5], m.m[15])

print(geo_clamp_u8(-5), geo_clamp_u8(100), geo_clamp_u8(900))
print(geo_big(3000000000, 3))
print(geo_is_even(10), geo_is_even(7))
