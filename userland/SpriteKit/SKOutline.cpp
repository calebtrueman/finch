/* SPDX-License-Identifier: MIT OR Apache-2.0 */
#include "SKOutline.h"
#include <algorithm>
#include <cmath>

typedef std::vector<SKPoint2> Points;

static bool same(SKPoint2 a, SKPoint2 b) { return a.x == b.x && a.y == b.y; }
static double cross(SKPoint2 o, SKPoint2 a, SKPoint2 b) { return ((double)a.x - o.x) * ((double)b.y - o.y) - ((double)a.y - o.y) * ((double)b.x - o.x); }

static double area(const Points &p)
{
	double sum = 0;
	for (size_t i = 0; i < p.size(); i++) {
		SKPoint2 a = p[i], b = p[(i + 1) % p.size()];
		sum += (double)a.x * b.y - (double)a.y * b.x;
	}
	return sum / 2;
}

/* The edges between pixels that are in and those that aren't, with what is in on one hand, make
 * closed loops; the outline goes through the pixels along such a loop. */
Points SKOutline(const std::vector<uint8_t> &in, int width, int height)
{
	auto at = [&](int x, int y) { return x >= 0 && y >= 0 && x < width && y < height && in[(size_t)y * width + x]; };
	static const int dx[] = { 1, 0, -1, 0 }, dy[] = { 0, 1, 0, -1 };
	for (int y = 0; y < height; y++)
		for (int x = 0; x < width; x++) {
			if (!at(x, y)) continue;
			Points loop;
			int cx = x, cy = y, way = 0; /* from this pixel's corner along its side */
			do {
				SKPoint2 pixel = { (float)(cx - (way == 1 || way == 2)), (float)(cy - (way == 2 || way == 3)) };
				if (loop.empty() || !same(loop.back(), pixel)) loop.push_back(pixel);
				cx += dx[way], cy += dy[way];
				/* the pixels ahead, on the one side and on the other */
				int ax = cx - (way == 2 || way == 3), ay = cy - (way == 0 || way == 3);
				int bx = cx - (way == 1 || way == 2), by = cy - (way == 2 || way == 3);
				if (!at(bx, by)) way = (way + 1) % 4;
				else if (at(ax, ay)) way = (way + 3) % 4;
			} while (cx != x || cy != y || way != 0);
			if (!same(loop.front(), loop.back())) loop.push_back(loop[0]);
			return loop;
		}
	return Points();
}

static void reduce(const Points &p, size_t a, size_t b, float off, std::vector<char> &keep)
{
	std::vector<std::pair<size_t, size_t>> todo{ { a, b } };
	while (!todo.empty()) {
		auto [from, to] = todo.back();
		todo.pop_back();
		double far = off;
		size_t at = 0;
		double dx = (double)p[to].x - p[from].x, dy = (double)p[to].y - p[from].y, length = std::hypot(dx, dy);
		for (size_t i = from + 1; i < to; i++) {
			double d = length > 0 ? std::fabs(cross(p[from], p[to], p[i])) / length : std::hypot((double)p[i].x - p[from].x, (double)p[i].y - p[from].y);
			if (d > far) far = d, at = i;
		}
		if (at == 0) continue;
		keep[at] = 1;
		todo.push_back({ from, at });
		todo.push_back({ at, to });
	}
}

Points SKSimplified(const Points &p, float off)
{
	if (p.size() < 3) return p;
	std::vector<char> keep(p.size());
	keep.front() = keep.back() = 1;
	reduce(p, 0, p.size() - 1, off, keep);
	Points left;
	for (size_t i = 0; i < p.size(); i++)
		if (keep[i]) left.push_back(p[i]);
	return left;
}

static bool within(SKPoint2 a, SKPoint2 b, SKPoint2 c, SKPoint2 p) { return cross(a, b, p) >= 0 && cross(b, c, p) >= 0 && cross(c, a, p) >= 0; }

static bool convex(const Points &p)
{
	int turns = 0;
	for (size_t i = 0; i < p.size(); i++) {
		SKPoint2 a = p[i], b = p[(i + 1) % p.size()], c = p[(i + 2) % p.size()];
		if (cross(a, b, c) < 0) return false;
		/* (a star turns one way all the time, but more than once around) */
		if ((b.y - a.y > 0 || (b.y == a.y && b.x > a.x)) != (c.y - b.y > 0 || (c.y == b.y && c.x > b.x))) turns++;
	}
	return turns <= 2;
}

std::vector<Points> SKConvexPieces(Points p, int most)
{
	std::vector<Points> pieces;
	/* corners that aren't */
	for (size_t i = 0; p.size() >= 3 && i < p.size();) {
		size_t n = p.size();
		if (same(p[i], p[(i + 1) % n]) || cross(p[(i + n - 1) % n], p[i], p[(i + 1) % n]) == 0) p.erase(p.begin() + (long)i), i = i ? i - 1 : 0;
		else i++;
	}
	if (p.size() < 3) return pieces;
	if (area(p) < 0) std::reverse(p.begin(), p.end());
	if (convex(p)) {
		pieces.push_back(p);
	} else {
		/* Triangles, cut off one by one... */
		while (p.size() > 3) {
			size_t n = p.size(), ear = n, flat = 0;
			double least = INFINITY;
			for (size_t i = 0; i < n && ear == n; i++) {
				SKPoint2 a = p[(i + n - 1) % n], b = p[i], c = p[(i + 1) % n];
				double turn = cross(a, b, c);
				if (std::fabs(turn) < least) least = std::fabs(turn), flat = i;
				if (turn <= 0) continue;
				bool free = true;
				for (size_t j = 0; j < n && free; j++)
					if (!same(p[j], a) && !same(p[j], b) && !same(p[j], c) && within(a, b, c, p[j])) free = false;
				if (free) ear = i;
			}
			if (ear < n) pieces.push_back({ p[(ear + n - 1) % n], p[ear], p[(ear + 1) % n] });
			else ear = flat; /* the outline crosses itself: that corner is left out */
			p.erase(p.begin() + (long)ear);
		}
		if (area(p) > 0) pieces.push_back(p);
		/* ... and put together again where that stays convex. */
		for (bool again = true; again;) {
			again = false;
			for (size_t i = 0; i < pieces.size() && !again; i++)
				for (size_t j = i + 1; j < pieces.size() && !again; j++) {
					Points &a = pieces[i], &b = pieces[j];
					for (size_t k = 0; k < a.size() && !again; k++)
						for (size_t l = 0; l < b.size() && !again; l++) {
							if (!same(a[k], b[(l + 1) % b.size()]) || !same(a[(k + 1) % a.size()], b[l])) continue;
							Points both;
							for (size_t m = 1; m <= a.size(); m++) both.push_back(a[(k + m) % a.size()]);
							for (size_t m = 2; m < b.size(); m++) both.push_back(b[(l + m) % b.size()]);
							if (!convex(both)) continue;
							a = both;
							pieces.erase(pieces.begin() + (long)j);
							again = true;
						}
				}
		}
	}
	/* a fan of smaller ones where there are too many corners */
	for (size_t i = 0; i < pieces.size(); i++) {
		if ((int)pieces[i].size() <= most) continue;
		Points whole = pieces[i], rest(whole.begin() + most - 1, whole.end());
		rest.insert(rest.begin(), whole[0]);
		pieces[i].assign(whole.begin(), whole.begin() + most);
		pieces.push_back(rest);
	}
	return pieces;
}
