/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* K nearest neighbours: each new sample is compared with all, and every sample keeps its nearest
 * ones in order. A sample is its own neighbour; of equally near ones the first loaded comes first. */
#include "internal.h"

typedef struct {
    int index;
    float distance; /* squared */
} Neighbor;

typedef struct {
    bn_filter base; /* for its allocator */
    size_t most, count, features, kept;
    uint32_t type;
    float *samples;
    Neighbor *near;
} Neighbors;

BNNSNearestNeighbors BNNSCreateNearestNeighbors(const unsigned int max_n_samples, const unsigned int n_features,
    const unsigned int n_neighbors, const BNNSDataType data_type, const BNNSFilterParameters *filter_params) {
    if (data_type != BN_F32 && data_type != BN_F16) return NULL;
    size_t samples, near;
    if (__builtin_mul_overflow((size_t)max_n_samples * n_features, sizeof(float), &samples)
        || __builtin_mul_overflow((size_t)max_n_samples * n_neighbors, sizeof(Neighbor), &near)) return NULL;
    Neighbors *k = bn_filter_new(sizeof *k, BN_NEIGHBORS, filter_params);
    if (!k) return NULL;
    k->most = max_n_samples, k->features = n_features, k->kept = n_neighbors, k->type = data_type;
    k->samples = bn_filter_alloc(&k->base, samples + 1);
    k->near = bn_filter_alloc(&k->base, near + 1);
    if (k->samples && k->near) return k;
    BNNSDestroyNearestNeighbors(k);
    return NULL;
}

void BNNSDestroyNearestNeighbors(BNNSNearestNeighbors knn) {
    Neighbors *k = knn;
    if (!k) return;
    bn_filter_release(&k->base, k->samples);
    bn_filter_release(&k->base, k->near);
    bn_filter_release(&k->base, k);
}

static void insert(Neighbors *k, size_t sample, size_t other, float distance) {
    Neighbor *near = k->near + sample * k->kept;
    size_t i = k->kept;
    while (i && (near[i - 1].index < 0 || distance < near[i - 1].distance
        || (distance == near[i - 1].distance && (int)other < near[i - 1].index))) i--;
    if (i == k->kept) return;
    memmove(near + i + 1, near + i, (k->kept - i - 1) * sizeof *near);
    near[i] = (Neighbor){(int)other, distance};
}

int BNNSNearestNeighborsLoad(BNNSNearestNeighbors knn, const unsigned int n_new_samples, const void *data_ptr) {
    Neighbors *k = knn;
    if (!k || (n_new_samples && !data_ptr) || n_new_samples > k->most - k->count) return BN_FAIL;
    for (size_t s = 0; s < n_new_samples; s++, k->count++) {
        float *x = k->samples + k->count * k->features;
        for (size_t f = 0; f < k->features; f++) x[f] = bn_get(k->type, data_ptr, s * k->features + f, 1, 0);
        for (size_t i = 0; i < k->kept; i++) k->near[k->count * k->kept + i] = (Neighbor){-1, INFINITY};
        for (size_t o = 0; o <= k->count; o++) {
            const float *y = k->samples + o * k->features;
            float sum = 0;
            for (size_t f = 0; f < k->features; f++) sum += (x[f] - y[f]) * (x[f] - y[f]);
            insert(k, k->count, o, sum);
            if (o < k->count) insert(k, o, k->count, sum);
        }
    }
    return 0;
}

int BNNSNearestNeighborsGetInfo(const BNNSNearestNeighbors knn, const int sample_number, int *indices, void *distances) {
    const Neighbors *k = knn;
    if (!k || (sample_number >= 0 && (size_t)sample_number >= k->most)) return BN_FAIL;
    size_t from = sample_number < 0 ? 0 : (size_t)sample_number, to = sample_number < 0 ? k->count : from + 1;
    for (size_t s = from; s < to; s++)
        for (size_t i = 0; i < k->kept; i++) {
            Neighbor n = s < k->count ? k->near[s * k->kept + i] : (Neighbor){-1, INFINITY};
            size_t o = (s - from) * k->kept + i;
            if (indices) indices[o] = n.index;
            if (distances) bn_put(k->type, distances, o, sqrtf(n.distance), 1, 0);
        }
    return 0;
}
