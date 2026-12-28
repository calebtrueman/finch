/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Outlines for physics bodies: around the pixels of a picture, simpler, and in convex pieces. */
#pragma once
#include <cstdint>
#include <vector>

struct SKPoint2 { float x, y; };

/* The outline of the first patch of pixels that are in, by rows, through the outermost of its pixels. */
std::vector<SKPoint2> SKOutline(const std::vector<uint8_t> &in, int width, int height);
/* Without the points that are no more than `off` from the lines between the others (Ramer, Douglas, Peucker). */
std::vector<SKPoint2> SKSimplified(const std::vector<SKPoint2> &points, float off);
/* Convex pieces, counterclockwise, each of at most `most` corners, that make up the polygon. */
std::vector<std::vector<SKPoint2>> SKConvexPieces(std::vector<SKPoint2> polygon, int most);
