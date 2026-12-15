#include "geo.h"

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct GeoMesh {
    char name[32];
    GeoMode mode;
    float *data;
    size_t count;
};

GeoMesh *geo_mesh_new(const char *name, GeoMode mode) {
    GeoMesh *m = calloc(1, sizeof(GeoMesh));
    strncpy(m->name, name, sizeof(m->name) - 1);
    m->mode = mode;
    return m;
}

void geo_mesh_free(GeoMesh *mesh) {
    free(mesh->data);
    free(mesh);
}

const char *geo_mesh_name(GeoMesh *mesh) { return mesh->name; }
int geo_mesh_mode(GeoMesh *mesh) { return (int)mesh->mode; }

size_t geo_mesh_upload(GeoMesh *mesh, const float *data, size_t count) {
    free(mesh->data);
    mesh->data = malloc(count * sizeof(float));
    memcpy(mesh->data, data, count * sizeof(float));
    mesh->count = count;
    return count;
}

double geo_mesh_sum(GeoMesh *mesh) {
    double s = 0;
    for (size_t i = 0; i < mesh->count; i++) s += mesh->data[i];
    return s;
}

void geo_mesh_squares(GeoMesh *mesh, float *out) {
    for (size_t i = 0; i < mesh->count; i++) out[i] = mesh->data[i] * mesh->data[i];
}

int geo_mesh_each(GeoMesh *mesh, GeoVisit visit) {
    int n = 0;
    for (size_t i = 0; i < mesh->count; i++) {
        n++;
        if (visit((int)i, mesh->data[i]) != 0) break;
    }
    return n;
}

void geo_vec_scale(GeoVec3 *v, float k) {
    v->x *= k;
    v->y *= k;
    v->z *= k;
}

float geo_vec_dot(const GeoVec3 *a, const GeoVec3 *b) {
    return a->x * b->x + a->y * b->y + a->z * b->z;
}

void geo_mat_identity(GeoMat4 *m) {
    for (int i = 0; i < 16; i++) m->m[i] = (i % 5 == 0) ? 1.0f : 0.0f;
}

uint8_t geo_clamp_u8(int32_t v) { return v < 0 ? 0 : v > 255 ? 255 : (uint8_t)v; }
int64_t geo_big(int64_t a, int64_t b) { return a * b; }
_Bool geo_is_even(uint32_t v) { return (v & 1) == 0; }

int geo_log(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int n = vprintf(fmt, ap);
    va_end(ap);
    return n;
}

GeoVec3 geo_vec_make(float x, float y, float z) {
    GeoVec3 v = {x, y, z, 0};
    return v;
}
