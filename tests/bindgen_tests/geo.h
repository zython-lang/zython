/* Una biblioteca pequeña para probar `zy bindgen`: funciones con tipos de
 * ancho fijo, textos, punteros opacos, structs por puntero, buffers de
 * floats, callbacks, enums y #define. */
#ifndef GEO_H
#define GEO_H

#include <stdint.h>
#include <stddef.h>

#define GEO_VERSION 2
#define GEO_MASK 0xFF
#define GEO_SCALE 0.5
#define GEO_NAME "geo"

typedef enum { GEO_POINTS, GEO_LINES = 4, GEO_TRIANGLES } GeoMode;

typedef struct GeoMesh GeoMesh;

typedef struct {
    float x, y, z;
    int32_t id;
} GeoVec3;

typedef struct {
    float m[16];
} GeoMat4;

typedef int (*GeoVisit)(int index, float value);

GeoMesh *geo_mesh_new(const char *name, GeoMode mode);
void geo_mesh_free(GeoMesh *mesh);
const char *geo_mesh_name(GeoMesh *mesh);
int geo_mesh_mode(GeoMesh *mesh);

/* Copia `count` floats al mesh y devuelve cuántos guarda. */
size_t geo_mesh_upload(GeoMesh *mesh, const float *data, size_t count);
double geo_mesh_sum(GeoMesh *mesh);
/* Escribe en `out` los valores al cuadrado. */
void geo_mesh_squares(GeoMesh *mesh, float *out);
/* Llama a `visit` con cada valor; se detiene si devuelve distinto de 0. */
int geo_mesh_each(GeoMesh *mesh, GeoVisit visit);

void geo_vec_scale(GeoVec3 *v, float k);
float geo_vec_dot(const GeoVec3 *a, const GeoVec3 *b);
void geo_mat_identity(GeoMat4 *m);

uint8_t geo_clamp_u8(int32_t v);
int64_t geo_big(int64_t a, int64_t b);
_Bool geo_is_even(uint32_t v);
int geo_log(const char *fmt, ...);

GeoVec3 geo_vec_make(float x, float y, float z);

#endif
