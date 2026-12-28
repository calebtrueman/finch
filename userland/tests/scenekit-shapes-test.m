/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SceneKit's extruded paths and text: how many triangles each part has, their areas, the box, the sides'
 * and chamfers' points and normals, and archives. Which triangles a face is cut into isn't compared.
 */
#include "scenekit-print.h"
#import <CoreText/CoreText.h>

static double zero(double x) { return fabs(x) < 5e-4 ? 0 : x; }
static void sum(const char *name, SCNGeometry *g)
{
	[SCNTransaction flush];
	SCNVector3 lo = { 0, 0, 0 }, hi = { 0, 0, 0 };
	[g getBoundingBoxMin:&lo max:&hi];
	printf("%s: %.3f %.3f %.3f  %.3f %.3f %.3f ", name, zero(lo.x), zero(lo.y), zero(lo.z), zero(hi.x), zero(hi.y), zero(hi.z));
	for (SCNGeometrySource *s in g.geometrySources) printf(" %ld/%ld", (long)s.componentsPerVector, (long)s.dataStride);
	for (SCNGeometryElement *e in g.geometryElements) {
		const float *p = g.geometrySources[0].data.bytes, *q = g.geometrySources[1].data.bytes;
		const unsigned *v = e.data.bytes;
		double area = 0;
		int turned = 0;
		for (NSInteger i = 0; i < e.primitiveCount; i++) {
			simd_float3 c[3], n[3];
			for (int k = 0; k < 3; k++) {
				c[k] = simd_make_float3(p[3 * v[3 * i + k]], p[3 * v[3 * i + k] + 1], p[3 * v[3 * i + k] + 2]);
				n[k] = simd_make_float3(q[3 * v[3 * i + k]], q[3 * v[3 * i + k] + 1], q[3 * v[3 * i + k] + 2]);
			}
			simd_float3 cross = simd_cross(c[1] - c[0], c[2] - c[0]);
			area += simd_length(cross) / 2;
			if (simd_length(cross) > 1e-2 && simd_dot(cross, n[0] + n[1] + n[2]) <= 0) turned++;
		}
		printf(" | %ld %ld %.2g %d", (long)e.primitiveCount, (long)e.bytesPerIndex, area, turned > 2);
	}
	puts("");
}
static void corners(SCNGeometry *g, NSUInteger element, int count)
{
	[SCNTransaction flush];
	const float *p = g.geometrySources[0].data.bytes, *q = g.geometrySources[1].data.bytes, *t = g.geometrySources[2].data.bytes;
	const unsigned *v = g.geometryElements[element].data.bytes;
	for (int i = 0; i < count; i++) {
		unsigned j = v[i];
		printf(" (%.3f %.3f %.3f|%.2f %.2f %.2f|%.2f %.2f)%s", p[3 * j] + 0.f, p[3 * j + 1] + 0.f, p[3 * j + 2] + 0.f, q[3 * j] + 0.f, q[3 * j + 1] + 0.f, q[3 * j + 2] + 0.f,
		       t[2 * j] + 0.f, t[2 * j + 1] + 0.f, i % 3 == 2 ? "\n" : "");
	}
}
static SCNShape *shape(NSBezierPath *path, CGFloat depth, CGFloat chamfer)
{
	SCNShape *s = [SCNShape shapeWithPath:path extrusionDepth:depth];
	s.chamferRadius = chamfer;
	return s;
}
/* The same font on both sides: Finch's own in the VM and in Finch's run, registered for this program on macOS. */
static NSFont *font(NSString *name, CGFloat size)
{
	if (![NSFont fontWithName:name size:size]) {
		NSString *here = NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
		CTFontManagerRegisterFontsForURL((__bridge CFURLRef)[NSURL fileURLWithPath:[here stringByAppendingFormat:@"/root/System/Library/Fonts/%@-Regular.ttf", name]], kCTFontManagerScopeProcess, NULL);
	}
	return [NSFont fontWithName:name size:size];
}
static SCNText *text(id string, CGFloat size, CGFloat depth)
{
	SCNText *t = [SCNText textWithString:string extrusionDepth:depth];
	t.font = font(@"LiberationSans", size);
	return t;
}
static NSBezierPath *polygon(int count, const NSPoint *points)
{
	NSBezierPath *p = [NSBezierPath bezierPath];
	[p moveToPoint:points[0]];
	for (int i = 1; i < count; i++) [p lineToPoint:points[i]];
	[p closePath];
	return p;
}
#define RECT(x, y, w, h) [p appendBezierPathWithRect:NSMakeRect(x, y, w, h)]
#define PATH(name, ...) do { NSBezierPath *p = [NSBezierPath bezierPath]; __VA_ARGS__; sum(name, shape(p, 1, 0)); } while (0)

int main(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	NSBezierPath *rect = [NSBezierPath bezierPathWithRect:NSMakeRect(0, 0, 2, 4)];
	section("a rectangle", ^{
		SCNShape *s = shape(rect, 1, 0); sum("plain", s); corners(s, 2, 24);
		s = shape(rect, 1, .2); sum("chamfer", s); corners(s, 2, 24); corners(s, 3, 96); corners(s, 4, 48);
		s = shape(rect, 1, .2); s.chamferMode = SCNChamferModeFront; sum("front", s); corners(s, 2, 6);
		s = shape(rect, 1, .2); s.chamferMode = SCNChamferModeBack; sum("back", s); corners(s, 3, 6);
		sum("too much", shape(rect, 1, 3)); sum("flat", shape(rect, 0, .2)); sum("wider than it", shape(rect, 9, 1.5));
		NSBezierPath *open = [NSBezierPath bezierPath]; [open moveToPoint:NSMakePoint(0, 1)]; [open lineToPoint:NSMakePoint(.5, .9)]; [open lineToPoint:NSMakePoint(1, 0)];
		s = shape(rect, 1, .2); s.chamferProfile = open; sum("profile", s); corners(s, 3, 48);
		open = [NSBezierPath bezierPath]; [open moveToPoint:NSMakePoint(0, 1)]; [open curveToPoint:NSMakePoint(1, 0) controlPoint1:NSMakePoint(0, .4477) controlPoint2:NSMakePoint(.4477, 0)];
		s = shape(rect, 1, .2); s.chamferProfile = open; sum("concave", s); corners(s, 3, 24);
	});
	section("outlines", ^{
		PATH("overlap", RECT(0, 0, 2, 2); RECT(1, 1, 2, 2)); PATH("twice", RECT(0, 0, 2, 2); RECT(0, 0, 2, 2)); PATH("side by side", RECT(0, 0, 2, 2); RECT(2, 0, 2, 2));
		PATH("nested", RECT(0, 0, 9, 9); RECT(1, 1, 7, 7); RECT(2, 2, 2, 2)); PATH("two holes", RECT(0, 0, 9, 9); RECT(1, 1, 2, 2); RECT(5, 5, 2, 2));
		PATH("many holes", RECT(0, 0, 9, 9); RECT(1, 1, 1, 1); RECT(3, 1, 1, 1); RECT(5, 1, 1, 1); RECT(1, 3, 1, 1); RECT(3, 3, 1, 1); RECT(5, 3, 1, 1); RECT(3, 5, 4, 2));
		srand(3); int wrong = 0;
		for (int i = 0; i < 100; i++) {	/* holes that lie on lines with each other */
			NSBezierPath *p = [NSBezierPath bezierPathWithRect:NSMakeRect(0, 0, 13, 13)];
			int holes = 0;
			for (int x = 1; x < 12; x += 2) for (int y = 1; y < 12; y += 2) if (rand() % 3 == 0) { RECT(x, y, 1, 1); holes++; }
			SCNShape *s = shape(p, 0, 0); [SCNTransaction flush];
			SCNGeometryElement *e = s.geometryElements[0]; const float *c = s.geometrySources[0].data.bytes; const unsigned *v = e.data.bytes; double area = 0;
			for (NSInteger k = 0; k < e.primitiveCount; k++) { const float *q = c + 3 * v[3 * k], *r = c + 3 * v[3 * k + 1], *t = c + 3 * v[3 * k + 2]; area += fabsf((r[0] - q[0]) * (t[1] - q[1]) - (r[1] - q[1]) * (t[0] - q[0])) / 2; }
			if (fabs(area - 169 + holes) > .001 || e.primitiveCount != 2 + 6 * holes) wrong++;
		}
		printf("grids of holes: %d wrong\n", wrong);
		PATH("nothing", ); sum("no path", shape(nil, 1, 0));
		sum("crosses itself", shape(polygon(4, (NSPoint[]){ { 0, 0 }, { 2, 2 }, { 2, 0 }, { 0, 2 } }), 1, 0));
		sum("a line", shape(polygon(2, (NSPoint[]){ { 0, 0 }, { 2, 2 } }), 1, 0));
		sum("same point", shape(polygon(5, (NSPoint[]){ { 0, 0 }, { 0, 0 }, { 2, 0 }, { 2, 2 }, { 0, 0 } }), 1, 0));
		sum("on a line", shape(polygon(4, (NSPoint[]){ { 0, 0 }, { 1, 0 }, { 2, 0 }, { 2, 2 } }), 1, 0));
		sum("the other way", shape(polygon(3, (NSPoint[]){ { 0, 0 }, { 0, 2 }, { 3, 0 } }), 1, .1));
		sum("spike", shape(polygon(3, (NSPoint[]){ { 0, 0 }, { 10, .5 }, { 10, -.5 } }), 1, .1));
		sum("star", shape(polygon(8, (NSPoint[]){ { 4, 0 }, { 1, 1 }, { 0, 4 }, { -1, 1 }, { -4, 0 }, { -1, -1 }, { 0, -4 }, { 1, -1 } }), 1, .2));
	});
	section("curves", ^{
		for (NSNumber *f in @[ @.6, @.3, @.1, @.05, @.01, @.001 ])
			for (NSNumber *r in @[ @1, @10 ]) {
				NSBezierPath *o = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(0, 0, 2 * r.doubleValue, 2 * r.doubleValue)];
				o.flatness = f.doubleValue; sum(f.description.UTF8String, shape(o, 1, 0));
			}
		NSBezierPath *o = [NSBezierPath bezierPath]; [o moveToPoint:NSMakePoint(0, 0)]; [o curveToPoint:NSMakePoint(10, 10) controlPoint1:NSMakePoint(0, 5) controlPoint2:NSMakePoint(5, 10)];
		[o lineToPoint:NSMakePoint(5, -20)]; [o closePath]; o.flatness = .1; SCNShape *s = shape(o, 1, 0); sum("curve", s); corners(s, 2, 24);
		o = [NSBezierPath bezierPath]; [o moveToPoint:NSMakePoint(0, 0)]; [o curveToPoint:NSMakePoint(10, 0) controlPoint:NSMakePoint(5, 5)]; [o lineToPoint:NSMakePoint(5, -20)]; [o closePath]; sum("one control point", shape(o, 1, 0));
	});
	section("text", ^{
		for (NSString *each in @[ @"i", @"o", @"8", @"Hi there", @"", @"a\nHo" ]) { SCNText *t = text(each, 36, 2); sum(each.UTF8String, t); t = text(each, 36, 2); t.chamferRadius = .5; t.flatness = .1; sum(" chamfer", t); }
		for (NSString *mode in @[ @"natural", @"left", @"right", @"center", @"justified" ]) {
			SCNText *t = text(@"abc def l", 10, 0); t.alignmentMode = mode; t.containerFrame = CGRectMake(5, 5, 20, 100); sum(mode.UTF8String, t);
			t = text(@"abc def l", 10, 0); t.alignmentMode = mode; t.wrapped = YES; t.containerFrame = CGRectMake(5, 5, 20, 100); sum(" wrapped", t);
			t = text(@"abc def l", 10, 0); t.alignmentMode = mode; t.wrapped = YES; t.containerFrame = CGRectMake(5, 5, 20, 15); sum(" low", t);
		}
		for (NSString *mode in @[ @"none", @"start", @"end" ]) { SCNText *t = text(@"abcdefghijkl mno", 10, 0); t.truncationMode = mode; t.containerFrame = CGRectMake(0, 0, 30, 20); sum(mode.UTF8String, t); }
		SCNText *t = [SCNText textWithString:[[NSAttributedString alloc] initWithString:@"ll" attributes:@{ NSFontAttributeName: font(@"LiberationSerif", 20) }] extrusionDepth:0];
		sum("attributed", t); printf("%s %g\n", t.font.fontName.UTF8String, t.font.pointSize);
		t = [SCNText textWithString:@"Hi" extrusionDepth:2]; CGSize z = t.textSize; [SCNTransaction flush]; printf("%d %d %s %g %s %s %d %s %s %ld %s\n", z.width > 10, z.height > 10, t.font.fontName.UTF8String, t.font.pointSize,
		       t.truncationMode.UTF8String, t.alignmentMode.UTF8String, t.wrapped, number(t.flatness), number(t.chamferRadius), (long)t.chamferSegmentCount, plain(t.description).UTF8String);
	});
	section("archives", ^{
		SCNShape *s = shape(rect, 1, .2); s.chamferMode = SCNChamferModeBack; s.materials = @[]; NSBezierPath *open = [NSBezierPath bezierPath]; [open moveToPoint:NSMakePoint(0, 1)]; [open lineToPoint:NSMakePoint(1, 0)]; s.chamferProfile = open;
		showArchive(s); s = again(s); sum("shape", s); printf("%s %ld\n", plain(s.path.description).UTF8String, (long)s.chamferMode); sum("copy", [s copy]);
		SCNText *t = text(@"Hi", 12, 3); t.materials = @[]; t.wrapped = YES; t.containerFrame = CGRectMake(1, 2, 30, 40); t.alignmentMode = @"right"; t.truncationMode = @"end";
		SCNText *b = again(t); sum("text", b); printf("%s %s %s %d %s %g\n", [b.string UTF8String], b.alignmentMode.UTF8String, b.truncationMode.UTF8String, b.wrapped, b.font.fontName.UTF8String, b.font.pointSize); sum("copy", [t copy]);
	});
	return 0;
}
