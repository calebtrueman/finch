/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SceneKit's COLLADA files: what is read (from data: macOS reads files in a helper process), under which names, and what is
 * refused. The same on macOS and on Finch.
 */
#include "scenekit-print.h"
#import <objc/runtime.h>

#define HEAD @"<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<COLLADA xmlns=\"http://www.collada.org/2005/11/COLLADASchema\" version=\"1.4.1\">\n"
#define ASSET @"<asset><contributor><author>A. Uthor</author><authoring_tool>By hand</authoring_tool><comments>None</comments></contributor><created>2020-01-02T03:04:05Z</created><modified>2021-02-03T04:05:06Z</modified><unit name=\"centimeter\" meter=\"0.01\"/><up_axis>Z_UP</up_axis></asset>\n"
#define SHOWN @"<scene><instance_visual_scene url=\"#scene\"/></scene></COLLADA>"
#define FLOATS(id, count, numbers) @"<source id=\"" id @"\"><float_array id=\"" id @"-array\" count=\"" count @"\">" numbers @"</float_array><technique_common>"
#define XYZ(id, count) @"<accessor source=\"#" id @"-array\" count=\"" count @"\" stride=\"3\"><param name=\"X\" type=\"float\"/><param name=\"Y\" type=\"float\"/><param name=\"Z\" type=\"float\"/></accessor></technique_common></source>"
#define ST(id, count) @"<accessor source=\"#" id @"-array\" count=\"" count @"\" stride=\"2\"><param name=\"S\" type=\"float\"/><param name=\"T\" type=\"float\"/></accessor></technique_common></source>"
#define SQUARE FLOATS(@"pos", @"12", @"0 0 0 1 0 0 1 1 0 0 1 0") XYZ(@"pos", @"4") FLOATS(@"nor", @"6", @"0 0 1 0 0 -1") XYZ(@"nor", @"2") FLOATS(@"tex", @"8", @"0 0 1 0 1 1 0 1") ST(@"tex", @"4") \
	@"<vertices id=\"verts\"><input semantic=\"POSITION\" source=\"#pos\"/></vertices>"
#define INPUTS @"<input semantic=\"VERTEX\" source=\"#verts\" offset=\"0\"/><input semantic=\"NORMAL\" source=\"#nor\" offset=\"1\"/><input semantic=\"TEXCOORD\" source=\"#tex\" offset=\"2\" set=\"0\"/>"
#define EFFECT(id, body, extra) @"<effect id=\"" id @"\"><profile_COMMON><technique sid=\"common\">" body @"</technique>" extra @"</profile_COMMON></effect>"
#define MATERIAL(id, effect) @"<material id=\"" id @"\" name=\"" id @" name\"><instance_effect url=\"#" effect @"\"/></material>"

static SCNSceneSource *source(NSString *text, NSDictionary *options) { return [SCNSceneSource sceneSourceWithData:[text dataUsingEncoding:NSUTF8StringEncoding] options:options]; }
static SCNScene *scene(NSString *text) { return [source(text, nil) sceneWithOptions:nil error:nil]; }
static void data(NSData *d, NSInteger size, BOOL floats)
{
	const uint8_t *p = d.bytes; NSUInteger n = d.length / (NSUInteger)size;
	for (NSUInteger i = 0; i < MIN(n, 40u); i++) printf(" %s", number(floats ? *(const float *)(p + i * 4) : size == 1 ? p[i] : size == 2 ? *(const uint16_t *)(p + i * 2) : *(const uint32_t *)(p + i * 4)));
}
static void property(const char *name, SCNMaterialProperty *p)
{
	id c = p.contents; printf("   %s", name);
	if ([c isKindOfClass:NSColor.class]) rgb(c); else printf(" %s", c ? [c isKindOfClass:NSURL.class] ? [NSString stringWithFormat:@"url %@", [c lastPathComponent]].UTF8String : [c description].UTF8String : "-");
	printf(" x%s wrap %ld %ld filter %ld %ld %ld channel %ld\n", number(p.intensity), (long)p.wrapS, (long)p.wrapT, (long)p.minificationFilter, (long)p.magnificationFilter, (long)p.mipFilter, (long)p.mappingChannel);
}
static void material(SCNMaterial *m)
{
	printf("  material %s %s shininess %s transparency %s mode %ld double %d lit %d locked %d blend %ld fresnel %s\n", m.name.UTF8String, m.lightingModelName.UTF8String, number(m.shininess), number(m.transparency), (long)m.transparencyMode, m.doubleSided, m.litPerPixel, m.locksAmbientWithDiffuse, (long)m.blendMode, number(m.fresnelExponent));
	property("diffuse", m.diffuse); property("ambient", m.ambient); property("specular", m.specular); property("emission", m.emission); property("transparent", m.transparent); property("reflective", m.reflective); property("multiply", m.multiply); property("normal", m.normal);
}
static void geometry(SCNGeometry *g)
{
	printf("  %s %s\n", g.className.UTF8String, g.name.UTF8String);
	for (SCNGeometrySource *s in g.geometrySources) {
		printf("   %s %ld x%ld %d %ld:", s.semantic.UTF8String, (long)s.vectorCount, (long)s.componentsPerVector, s.floatComponents, (long)s.bytesPerComponent);
		for (NSInteger i = 0; i < MIN(s.vectorCount, 12); i++) { printf(" ("); data([s.data subdataWithRange:NSMakeRange((NSUInteger)(s.dataOffset + i * s.dataStride), (NSUInteger)(s.componentsPerVector * s.bytesPerComponent))], s.bytesPerComponent, s.floatComponents); printf(")"); }
		puts("");
	}
	for (SCNGeometryElement *e in g.geometryElements) { printf("   type %ld count %ld bytes %ld:", (long)e.primitiveType, (long)e.primitiveCount, (long)e.bytesPerIndex); data(e.data, e.bytesPerIndex, NO); puts(""); }
	for (SCNMaterial *m in g.materials) material(m);
}
static void matrix(SCNMatrix4 m) { printf(" ["); for (int i = 0; i < 16; i++) printf("%s%s", number((&m.m11)[i]), i == 15 ? "]" : i % 4 == 3 ? " | " : " "); }
static void node(SCNNode *n, int depth)
{
	printf("%*s%s", depth, "", n.name ? n.name.UTF8String : "(no name)"); matrix(n.transform); if (n.opacity != 1) printf(" opacity %s", number(n.opacity)); if (n.hidden) printf(" hidden"); puts("");
	SCNCamera *c = n.camera; if (c) printf("  camera %s field %s near %s far %s ortho %d %s direction %ld\n", c.name.UTF8String, number(c.fieldOfView), number(c.zNear), number(c.zFar), c.usesOrthographicProjection, number(c.orthographicScale), (long)c.projectionDirection);
	SCNLight *l = n.light; if (l) { printf("  light %s %s", l.name.UTF8String, l.type.UTF8String); rgb(l.color); printf(" %s attenuation %s %s %s spot %s %s shadow %d near %s far %s\n", number(l.intensity), number(l.attenuationStartDistance), number(l.attenuationEndDistance), number(l.attenuationFalloffExponent), number(l.spotInnerAngle), number(l.spotOuterAngle), l.castsShadow, number(l.zNear), number(l.zFar)); }
	if (n.geometry) geometry(n.geometry);
	SCNMorpher *m = n.morpher; if (m) { printf("  morpher mode %ld weights", (long)m.calculationMode); for (NSUInteger i = 0; i < m.targets.count; i++) printf(" %s", number([m weightForTargetAtIndex:i])); puts(""); for (SCNGeometry *g in m.targets) geometry(g); }
	SCNSkinner *s = n.skinner;
	if (s) {
		printf("  skinner bones"); for (SCNNode *b in s.bones) printf(" %s", b.name.UTF8String); printf(" skeleton %s bind", s.skeleton.name.UTF8String); matrix(s.baseGeometryBindTransform); for (NSValue *v in s.boneInverseBindTransforms) matrix(v.SCNMatrix4Value);
		printf("\n   weights %ld x%ld", (long)s.boneWeights.vectorCount, (long)s.boneWeights.componentsPerVector); data(s.boneWeights.data, 4, YES); printf("\n   indices x%ld %ld", (long)s.boneIndices.componentsPerVector, (long)s.boneIndices.bytesPerComponent); data(s.boneIndices.data, s.boneIndices.bytesPerComponent, NO); puts("");
	}
	for (NSString *key in [n.animationKeys sortedArrayUsingSelector:@selector(compare:)]) {
		CAAnimation *a = [n animationForKey:key]; printf("  animation %s %s %s begin %s repeat %s scene time %d removed %d fill %s", key.UTF8String, [a isKindOfClass:CAAnimationGroup.class] ? "group" : [a isKindOfClass:CAKeyframeAnimation.class] ? "keys" : "other", number(a.duration), number(a.beginTime), number(a.repeatCount), a.usesSceneTimeBase, a.removedOnCompletion, a.fillMode.UTF8String);
		for (CAAnimation *one in [a isKindOfClass:CAAnimationGroup.class] ? ((CAAnimationGroup *)a).animations : @[ a ]) {
			if (![one isKindOfClass:CAKeyframeAnimation.class]) { printf("\n   ?"); continue; }
			CAKeyframeAnimation *k = (id)one; printf("\n   %s %s %s:", k.keyPath.UTF8String, number(k.duration), k.calculationMode.UTF8String);
			for (id v in k.values) { if ([v isKindOfClass:NSNumber.class]) printf(" %s", number([v doubleValue])); else if (!strcmp([v objCType], @encode(CATransform3D))) matrix([v SCNMatrix4Value]); else { SCNVector4 q = [v SCNVector4Value]; printf(" (%s %s %s %s)", number(q.x), number(q.y), number(q.z), number(q.w)); } }
			printf(" at"); for (NSNumber *t in k.keyTimes) printf(" %s", number(t.doubleValue));
		}
		puts("");
	}
	for (SCNNode *child in n.childNodes) node(child, depth + 1);
}
static void whole(SCNScene *s)
{
	if (!s) { puts("no scene"); return; }
	printf("start %s end %s rate %s", number([[s attributeForKey:SCNSceneStartTimeAttributeKey] doubleValue]), number([[s attributeForKey:SCNSceneEndTimeAttributeKey] doubleValue]), number([[s attributeForKey:SCNSceneFrameRateAttributeKey] doubleValue])); v3(" up", [[s attributeForKey:SCNSceneUpAxisAttributeKey] SCNVector3Value]); puts("");
	node(s.rootNode, 0);
}
static NSString *mesh(NSString *body) { return [NSString stringWithFormat:HEAD ASSET @"<library_geometries><geometry id=\"g\" name=\"G\"><mesh>" SQUARE @"%@</mesh></geometry></library_geometries><library_visual_scenes><visual_scene id=\"scene\"><node id=\"n\" name=\"N\"><instance_geometry url=\"#g\"/></node></visual_scene></library_visual_scenes>" SHOWN, body]; }
static NSString *nodes(NSString *libraries, NSString *body) { return [NSString stringWithFormat:HEAD ASSET @"%@<library_visual_scenes><visual_scene id=\"scene\" name=\"Scene\">%@</visual_scene></library_visual_scenes>" SHOWN, libraries, body]; }

int main(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0); freopen("/dev/null", "w", stderr);
	section("the asset", ^{
		SCNSceneSource *s = source(nodes(@"", @"<node id=\"a\" name=\"b\"/><node id=\"only\"/><node name=\"named\"/><node/>"), nil); whole([s sceneWithOptions:nil error:nil]);
		for (NSString *key in @[ SCNSceneSourceAssetContributorsKey, SCNSceneSourceAssetCreatedDateKey, SCNSceneSourceAssetModifiedDateKey, SCNSceneSourceAssetUpAxisKey, SCNSceneSourceAssetUnitKey, SCNSceneSourceAssetAuthoringToolKey, SCNSceneSourceAssetAuthorKey, SCNSceneSourceAssetUnitNameKey, SCNSceneSourceAssetUnitMeterKey, SCNSceneStartTimeAttributeKey, SCNSceneEndTimeAttributeKey, SCNSceneFrameRateAttributeKey, SCNSceneUpAxisAttributeKey ]) printf(" %s = %s\n", key.UTF8String, [[[s propertyForKey:key] description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);
	});
	section("no asset, and options", ^{
		whole(scene(HEAD @"<library_visual_scenes><visual_scene id=\"scene\"><node id=\"a\"/></visual_scene></library_visual_scenes>" SHOWN));
		NSString *t = nodes(@"", @"<node id=\"a\"><translate>1 2 3</translate><node id=\"b\"><translate>4 5 6</translate></node></node>");
		for (NSString *key in @[ SCNSceneSourceConvertToYUpKey, SCNSceneSourceConvertUnitsToMetersKey, SCNSceneSourceFlattenSceneKey ]) for (int on = 0; on < 2; on++) { NSDictionary *o = @{ key: [key isEqual:SCNSceneSourceConvertUnitsToMetersKey] ? @(on ? 1 : .1) : @YES }; printf("%s %d ", key.UTF8String, on); whole(on ? [source(t, nil) sceneWithOptions:o error:nil] : [source(t, o) sceneWithOptions:nil error:nil]); }
	});
	section("transforms", ^{
		whole(scene(nodes(@"<library_nodes><node id=\"shared\" name=\"Shared\"><translate>7 8 9</translate><node id=\"inner\"/></node></library_nodes>",
			@"<node id=\"m\"><matrix>1 0 0 5 0 2 0 6 0 0 3 7 0 0 0 1</matrix></node><node id=\"trs\"><translate>1 2 3</translate><rotate>0 0 1 90</rotate><rotate>0 1 0 30</rotate><scale>1 2 3</scale></node><node id=\"look\"><lookat>0 0 10 0 0 0 0 1 0</lookat></node><node id=\"skew\"><skew>45 0 1 0 1 0 0</skew></node>"
			@"<node id=\"joint\" type=\"JOINT\" sid=\"j\"/><node id=\"use\"><instance_node url=\"#shared\"/><instance_node url=\"#shared\"/></node><node id=\"none\"><instance_node url=\"#missing\"/><instance_geometry url=\"#missing\"/><instance_camera url=\"#missing\"/></node>")));
	});
	section("cameras and lights", ^{
		whole(scene(nodes(@"<library_cameras><camera id=\"cx\" name=\"X\"><optics><technique_common><perspective><xfov>40</xfov><aspect_ratio>2</aspect_ratio><znear>.5</znear><zfar>50</zfar></perspective></technique_common></optics></camera><camera id=\"cy\"><optics><technique_common><perspective><yfov>50</yfov><znear>1</znear><zfar>100</zfar></perspective></technique_common></optics></camera>"
			@"<camera id=\"cxy\"><optics><technique_common><perspective><xfov>40</xfov><yfov>30</yfov></perspective></technique_common></optics></camera><camera id=\"co\"><optics><technique_common><orthographic><xmag>4</xmag><ymag>3</ymag><znear>1</znear><zfar>10</zfar></orthographic></technique_common></optics></camera></library_cameras>"
			@"<library_lights><light id=\"la\" name=\"A\"><technique_common><ambient><color>.25 .5 .75</color></ambient></technique_common></light><light id=\"ld\"><technique_common><directional><color>1 1 1</color></directional></technique_common></light>"
			@"<light id=\"lp\"><technique_common><point><color>1 0 0</color><constant_attenuation>0</constant_attenuation><linear_attenuation>.5</linear_attenuation><quadratic_attenuation>.25</quadratic_attenuation></point></technique_common></light><light id=\"ls\"><technique_common><spot><color>2 2 2</color><falloff_angle>30</falloff_angle><falloff_exponent>2</falloff_exponent></spot></technique_common></light></library_lights>",
			@"<node id=\"1\"><instance_camera url=\"#cx\"/></node><node id=\"2\"><instance_camera url=\"#cy\"/></node><node id=\"3\"><instance_camera url=\"#cxy\"/></node><node id=\"4\"><instance_camera url=\"#co\"/></node><node id=\"5\"><instance_light url=\"#la\"/></node><node id=\"6\"><instance_light url=\"#ld\"/></node><node id=\"7\"><instance_light url=\"#lp\"/></node><node id=\"8\"><instance_light url=\"#ls\"/></node><node id=\"9\"><instance_camera url=\"#cx\"/><instance_light url=\"#ld\"/><instance_light url=\"#lp\"/></node>")));
	});
	section("meshes", ^{
		NSDictionary *all = @{ @"1 triangles": @"<triangles count=\"2\">" INPUTS @"<p>0 0 0 1 0 1 2 0 2 0 0 0 2 0 2 3 0 3</p></triangles>", @"2 polylist": @"<polylist count=\"1\">" INPUTS @"<vcount>4</vcount><p>0 0 0 1 0 1 2 0 2 3 0 3</p></polylist>",
			@"3 polygons": @"<polygons count=\"2\">" INPUTS @"<p>0 0 0 1 0 1 2 0 2 3 0 3</p><p>0 1 0 2 1 2 1 1 1</p></polygons>", @"4 lines": @"<lines count=\"2\"><input semantic=\"VERTEX\" source=\"#verts\" offset=\"0\"/><p>0 1 2 3</p></lines>",
			@"5 strips": @"<tristrips count=\"1\"><input semantic=\"VERTEX\" source=\"#verts\" offset=\"0\"/><p>0 1 3 2</p></tristrips>", @"6 fans": @"<trifans count=\"1\"><input semantic=\"VERTEX\" source=\"#verts\" offset=\"0\"/><p>0 1 2 3</p></trifans>",
			@"7 line strips": @"<linestrips count=\"1\"><input semantic=\"VERTEX\" source=\"#verts\" offset=\"0\"/><p>0 1 2 3</p></linestrips>", @"8 two parts": @"<triangles count=\"1\" material=\"a\">" INPUTS @"<p>0 0 0 1 0 1 2 0 2</p></triangles><triangles count=\"1\" material=\"b\">" INPUTS @"<p>0 0 0 2 0 2 3 0 3</p></triangles>",
			@"9 no normals": @"<triangles count=\"2\"><input semantic=\"VERTEX\" source=\"#verts\" offset=\"0\"/><p>0 1 2 0 2 3</p></triangles>" };
		for (NSString *key in [all.allKeys sortedArrayUsingSelector:@selector(compare:)]) { printf("-- %s\n", key.UTF8String); SCNScene *s = scene(mesh(all[key])); SCNNode *n = s.rootNode.childNodes.firstObject; printf(" %s %d\n", n.name.UTF8String, n.geometry != nil); if (n.geometry) geometry(n.geometry); }
#define V @"<input semantic=\"VERTEX\" source=\"#verts\" offset=\"0\"/>"
		printf("-- all kinds\n"); geometry(scene(mesh(@"<tristrips count=\"1\">" V @"<p>0 1 3 2</p></tristrips><triangles count=\"2\">" V @"<p>0 1 2 0 2 3</p></triangles><polylist count=\"1\">" V @"<vcount>4</vcount><p>0 1 2 3</p></polylist><polygons count=\"1\">" V @"<p>0 1 2</p></polygons><lines count=\"2\">" V @"<p>0 1 2 3</p></lines>")).rootNode.childNodes[0].geometry);
		printf("-- normals made\n"); SCNScene *s = [source(mesh(all[@"9 no normals"]), nil) sceneWithOptions:@{ SCNSceneSourceCreateNormalsIfAbsentKey: @YES } error:nil]; for (SCNGeometrySource *one in [s.rootNode.childNodes[0].geometry geometrySourcesForSemantic:SCNGeometrySourceSemanticNormal]) { const float *f = one.data.bytes; for (int i = 0; i < 12; i++) printf(" %.3f", f[i]); puts(""); }
		printf("-- polygons kept\n"); s = [source(mesh(all[@"3 polygons"]), nil) sceneWithOptions:@{ SCNSceneSourceLoadingOptionPreserveOriginalTopology: @YES } error:nil]; geometry(s.rootNode.childNodes[0].geometry);
	});
	section("materials", ^{
		whole(scene(nodes(@"<library_images><image id=\"im\"><init_from>pictures/a.png</init_from></image></library_images><library_effects>"
			EFFECT(@"e1", @"<phong><emission><color>.1 .2 .3 1</color></emission><ambient><color>.2 .2 .2 1</color></ambient><diffuse><color>1 0 0 1</color></diffuse><specular><color>.5 .5 .5 1</color></specular><shininess><float>20</float></shininess><reflective><color>0 0 1 1</color></reflective><reflectivity><float>.5</float></reflectivity><transparent opaque=\"A_ONE\"><color>1 1 1 1</color></transparent><transparency><float>.75</float></transparency><index_of_refraction><float>1.5</float></index_of_refraction></phong>", @"<extra><technique profile=\"GOOGLEEARTH\"><double_sided>1</double_sided></technique></extra>")
			EFFECT(@"e2", @"<lambert><diffuse><color>0 1 0 1</color></diffuse><transparent opaque=\"RGB_ZERO\"><color>.25 .25 .25 1</color></transparent><transparency><float>.5</float></transparency></lambert>", @"") EFFECT(@"e3", @"<constant><emission><color>0 1 1 1</color></emission></constant>", @"") EFFECT(@"e4", @"<blinn><diffuse><color>0 0 1 .5</color></diffuse><shininess><float>.5</float></shininess></blinn>", @"")
			@"<effect id=\"e5\"><profile_COMMON><newparam sid=\"su\"><surface type=\"2D\"><init_from>im</init_from></surface></newparam><newparam sid=\"sa\"><sampler2D><source>su</source><wrap_s>MIRROR</wrap_s><wrap_t>BORDER</wrap_t><minfilter>NEAREST_MIPMAP_LINEAR</minfilter><magfilter>NEAREST</magfilter></sampler2D></newparam><newparam sid=\"co\"><float4>.5 .25 0 1</float4></newparam><technique sid=\"common\"><lambert><diffuse><texture texture=\"sa\" texcoord=\"UV\"/></diffuse></lambert></technique></profile_COMMON></effect>"
			@"</library_effects><library_materials>" MATERIAL(@"m1", @"e1") MATERIAL(@"m2", @"e2") MATERIAL(@"m3", @"e3") MATERIAL(@"m4", @"e4") MATERIAL(@"m5", @"e5") @"</library_materials><library_geometries><geometry id=\"g\"><mesh>" SQUARE
			@"<triangles count=\"1\" material=\"s1\">" INPUTS @"<p>0 0 0 1 0 1 2 0 2</p></triangles><triangles count=\"1\" material=\"s2\">" INPUTS @"<p>0 0 0 1 0 1 2 0 2</p></triangles><triangles count=\"1\" material=\"s3\">" INPUTS @"<p>0 0 0 1 0 1 2 0 2</p></triangles><triangles count=\"1\" material=\"s4\">" INPUTS @"<p>0 0 0 1 0 1 2 0 2</p></triangles><triangles count=\"1\" material=\"s5\">" INPUTS @"<p>0 0 0 1 0 1 2 0 2</p></triangles><triangles count=\"1\" material=\"s6\">" INPUTS @"<p>0 0 0 1 0 1 2 0 2</p></triangles></mesh></geometry></library_geometries>",
			@"<node id=\"n\"><instance_geometry url=\"#g\"><bind_material><technique_common><instance_material symbol=\"s1\" target=\"#m1\"/><instance_material symbol=\"s2\" target=\"#m2\"/><instance_material symbol=\"s3\" target=\"#m3\"/><instance_material symbol=\"s4\" target=\"#m4\"/><instance_material symbol=\"s5\" target=\"#m5\"><bind_vertex_input semantic=\"UV\" input_semantic=\"TEXCOORD\" input_set=\"0\"/></instance_material></technique_common></bind_material></instance_geometry></node>")));
	});
	NSString *controllers = @"<library_geometries><geometry id=\"g\"><mesh>" SQUARE @"<triangles count=\"2\"><input semantic=\"VERTEX\" source=\"#verts\" offset=\"0\"/><p>0 1 2 0 2 3</p></triangles></mesh></geometry><geometry id=\"h\"><mesh>" FLOATS(@"pos2", @"12", @"0 0 1 1 0 1 1 1 1 0 1 1") XYZ(@"pos2", @"4") @"<vertices id=\"verts2\"><input semantic=\"POSITION\" source=\"#pos2\"/></vertices><triangles count=\"2\"><input semantic=\"VERTEX\" source=\"#verts2\" offset=\"0\"/><p>0 1 2 0 2 3</p></triangles></mesh></geometry></library_geometries>"
		@"<library_controllers><controller id=\"sk\"><skin source=\"#g\"><bind_shape_matrix>1 0 0 1 0 1 0 2 0 0 1 3 0 0 0 1</bind_shape_matrix><source id=\"joints\"><Name_array id=\"joints-array\" count=\"2\">j0 j1</Name_array><technique_common><accessor source=\"#joints-array\" count=\"2\" stride=\"1\"><param name=\"JOINT\" type=\"name\"/></accessor></technique_common></source>"
		FLOATS(@"binds", @"32", @"1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1 1 0 0 -1 0 1 0 0 0 0 1 0 0 0 0 1") @"<accessor source=\"#binds-array\" count=\"2\" stride=\"16\"><param name=\"TRANSFORM\" type=\"float4x4\"/></accessor></technique_common></source>" FLOATS(@"weights", @"3", @"1 .25 .75") @"<accessor source=\"#weights-array\" count=\"3\" stride=\"1\"><param name=\"WEIGHT\" type=\"float\"/></accessor></technique_common></source>"
		@"<joints><input semantic=\"JOINT\" source=\"#joints\"/><input semantic=\"INV_BIND_MATRIX\" source=\"#binds\"/></joints><vertex_weights count=\"4\"><input semantic=\"JOINT\" source=\"#joints\" offset=\"0\"/><input semantic=\"WEIGHT\" source=\"#weights\" offset=\"1\"/><vcount>1 2 1 2</vcount><v>0 0 0 1 1 2 1 0 0 2 1 1</v></vertex_weights></skin></controller>"
		@"<controller id=\"mo\"><morph source=\"#g\" method=\"NORMALIZED\"><source id=\"targets\"><IDREF_array id=\"targets-array\" count=\"1\">h</IDREF_array><technique_common><accessor source=\"#targets-array\" count=\"1\" stride=\"1\"><param name=\"MORPH_TARGET\" type=\"IDREF\"/></accessor></technique_common></source>" FLOATS(@"mw", @"1", @".5") @"<accessor source=\"#mw-array\" count=\"1\" stride=\"1\"><param name=\"MORPH_WEIGHT\" type=\"float\"/></accessor></technique_common></source><targets><input semantic=\"MORPH_TARGET\" source=\"#targets\"/><input semantic=\"MORPH_WEIGHT\" source=\"#mw\"/></targets></morph></controller></library_controllers>";
	section("skins and morphs", ^{
		whole(scene(nodes(controllers, @"<node id=\"r\" name=\"root\" type=\"JOINT\" sid=\"j0\"><node id=\"c\" name=\"tip\" type=\"JOINT\" sid=\"j1\"><translate>1 0 0</translate></node></node><node id=\"s\"><instance_controller url=\"#sk\"><skeleton>#r</skeleton></instance_controller></node><node id=\"m\"><instance_controller url=\"#mo\"/></node>")));
	});
#define CHANNEL(id, times, count, numbers, total, stride, params, target, way) @"<animation id=\"" id @"\">" FLOATS(id @"-in", count, times) @"<accessor source=\"#" id @"-in-array\" count=\"" count @"\" stride=\"1\"><param name=\"TIME\" type=\"float\"/></accessor></technique_common></source>" FLOATS(id @"-out", total, numbers) @"<accessor source=\"#" id @"-out-array\" count=\"" count @"\" stride=\"" stride @"\">" params @"</accessor></technique_common></source><source id=\"" id @"-way\"><Name_array id=\"" id @"-way-array\" count=\"" count @"\">" way @"</Name_array><technique_common><accessor source=\"#" id @"-way-array\" count=\"" count @"\" stride=\"1\"><param name=\"INTERPOLATION\" type=\"name\"/></accessor></technique_common></source><sampler id=\"" id @"-s\"><input semantic=\"INPUT\" source=\"#" id @"-in\"/><input semantic=\"OUTPUT\" source=\"#" id @"-out\"/><input semantic=\"INTERPOLATION\" source=\"#" id @"-way\"/></sampler><channel source=\"#" id @"-s\" target=\"" target @"\"/></animation>"
	NSString *moving = nodes(@"<library_animations>" CHANNEL(@"a1", @"0 1 3", @"3", @"0 1 5", @"3", @"1", @"<param name=\"X\" type=\"float\"/>", @"n/t.X", @"LINEAR LINEAR LINEAR") CHANNEL(@"a2", @"1 2", @"2", @"0 0 0 1 2 3", @"6", @"3", @"<param name=\"X\" type=\"float\"/><param name=\"Y\" type=\"float\"/><param name=\"Z\" type=\"float\"/>", @"p/t", @"STEP STEP") CHANNEL(@"a3", @"0 2", @"2", @"0 90", @"2", @"1", @"<param name=\"ANGLE\" type=\"float\"/>", @"n/r.ANGLE", @"LINEAR LINEAR")
		CHANNEL(@"a4", @"0 1", @"2", @"1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1 1 0 0 5 0 1 0 6 0 0 1 7 0 0 0 1", @"32", @"16", @"<param name=\"TRANSFORM\" type=\"float4x4\"/>", @"q/m", @"LINEAR LINEAR") @"</library_animations>",
		@"<node id=\"n\"><translate sid=\"t\">1 2 3</translate><rotate sid=\"r\">0 0 1 0</rotate></node><node id=\"p\"><translate sid=\"t\">1 2 3</translate></node><node id=\"q\"><matrix sid=\"m\">1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1</matrix></node>");
	section("animations", ^{
		whole(scene(moving));
		for (NSString *way in @[ SCNSceneSourceAnimationImportPolicyPlay, SCNSceneSourceAnimationImportPolicyPlayRepeatedly, SCNSceneSourceAnimationImportPolicyDoNotPlay, SCNSceneSourceAnimationImportPolicyPlayUsingSceneTimeBase ]) { printf("-- %s\n", way.UTF8String); whole([source(moving, nil) sceneWithOptions:@{ SCNSceneSourceAnimationImportPolicyKey: way } error:nil]); }
	});
	section("a skeleton's animations", ^{
#define PLACE @"<param name=\"X\" type=\"float\"/><param name=\"Y\" type=\"float\"/><param name=\"Z\" type=\"float\"/>"
#define MOVES(id, node) CHANNEL(id, @"0 1", @"2", @"0 0 0 1 2 3", @"6", @"3", PLACE, node @"/t", @"LINEAR LINEAR")
		for (NSString *moved in @[ MOVES(@"a1", @"r") MOVES(@"a2", @"c"), MOVES(@"a1", @"c") MOVES(@"a2", @"d"), MOVES(@"a1", @"c") MOVES(@"a2", @"o"), MOVES(@"a1", @"c"), @"<animation id=\"both\">" MOVES(@"a1", @"r") MOVES(@"a2", @"c") @"</animation>" ]) {
			SCNScene *s = scene(nodes([NSString stringWithFormat:@"<library_animations>%@</library_animations>%@", moved, controllers], @"<node id=\"r\" name=\"R\" type=\"JOINT\" sid=\"j0\"><translate sid=\"t\">0 0 0</translate><node id=\"c\" name=\"C\" type=\"JOINT\" sid=\"j1\"><translate sid=\"t\">0 0 0</translate></node><node id=\"d\" name=\"D\"><translate sid=\"t\">0 0 0</translate></node></node><node id=\"o\" name=\"O\"><translate sid=\"t\">0 0 0</translate></node><node id=\"s\"><instance_controller url=\"#sk\"><skeleton>#r</skeleton></instance_controller></node>"));
			[s.rootNode enumerateHierarchyUsingBlock:^(SCNNode *n, BOOL *stop) {
				for (NSString *key in n.animationKeys) {
					printf(" %s: %s", n.name.UTF8String, [[key componentsSeparatedByString:@"#"][0] UTF8String]);
					for (CAAnimation *a in ((CAAnimationGroup *)[n animationForKey:key]).animations) printf(" [%s]", [a isKindOfClass:CAAnimationGroup.class] ? [[[(CAAnimationGroup *)a animations] valueForKey:@"keyPath"] componentsJoinedByString:@" "].UTF8String : ((CAPropertyAnimation *)a).keyPath.UTF8String);
				}
			}];
			puts("");
		}
	});
	section("entries", ^{
		SCNSceneSource *s = source(moving, nil), *t = source(nodes(controllers, @"<node id=\"s\"><instance_controller url=\"#sk\"/></node><node id=\"m\"><instance_controller url=\"#mo\"/></node>"), nil);
		for (SCNSceneSource *one in @[ s, t ]) {
			for (Class c in @[ SCNNode.class, SCNGeometry.class, SCNMaterial.class, SCNScene.class, SCNCamera.class, SCNLight.class, SCNSkinner.class, SCNMorpher.class, CAAnimation.class, NSImage.class, NSObject.class ]) printf(" %s: %s\n", class_getName(c), [[[one identifiersOfEntriesWithClass:c] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@"|"].UTF8String);
			NSMutableArray *lines = [NSMutableArray new];        /* (macOS gives them in no order) */
			NSArray *passed = [one entriesPassingTest:^BOOL(id entry, NSString *identifier, BOOL *stop) { [lines addObject:[NSString stringWithFormat:@" %@ %@", [entry isKindOfClass:CAAnimation.class] ? @"animation" : [entry className], identifier]]; return [entry isKindOfClass:SCNNode.class]; }];
			printf("%s: %lu\n", [[lines sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","].UTF8String, passed.count);
		}
		printf(" %d %d %d %d", [s entryWithIdentifier:@"n" withClass:SCNNode.class] != nil, [s entryWithIdentifier:@"n" withClass:SCNGeometry.class] != nil, [s entryWithIdentifier:@"x" withClass:SCNNode.class] != nil, [s entryWithIdentifier:@"a1" withClass:CAAnimation.class] != nil);
		printf(" %d", [t entryWithIdentifier:@"g" withClass:SCNGeometry.class] == [t entryWithIdentifier:@"g" withClass:SCNGeometry.class]);
	});
	section("names", ^{
		NSString *g = @"<library_effects>" EFFECT(@"e", @"<phong/>", @"") @"</library_effects><library_materials><material id=\"m\" name=\"the material\"><instance_effect url=\"#e\"/></material></library_materials><library_cameras><camera id=\"c\" name=\"a.camera of mine\"><optics><technique_common><perspective><xfov>40</xfov></perspective></technique_common></optics></camera></library_cameras>"
			@"<library_lights><light id=\"l\" name=\"L\"><technique_common><directional><color>1 1 1</color></directional></technique_common></light></library_lights><library_geometries><geometry id=\"g\" name=\"g.1 x\"><mesh>" SQUARE @"<triangles count=\"1\" material=\"s\"><input semantic=\"VERTEX\" source=\"#verts\" offset=\"0\"/><p>0 1 2</p></triangles></mesh></geometry></library_geometries>";
		SCNSceneSource *s = source(nodes(g, @"<node id=\"n1\" name=\"a.b/c d\"><node id=\"n2\" name=\"inner\"/><instance_camera url=\"#c\"/><instance_light url=\"#l\"/><instance_geometry url=\"#g\"><bind_material><technique_common><instance_material symbol=\"s\" target=\"#m\"/></technique_common></bind_material></instance_geometry></node>"), nil);
		SCNNode *n = [s entryWithIdentifier:@"n1" withClass:SCNNode.class]; SCNGeometry *alone = [s entryWithIdentifier:@"g" withClass:SCNGeometry.class];
		printf(" [%s] camera [%s] light [%s] geometry [%s] material [%s] alone %lu\n", n.name.UTF8String, n.camera.name.UTF8String, n.light.name.UTF8String, n.geometry.name.UTF8String, n.geometry.firstMaterial.name.UTF8String, alone.materials.count);
		printf(" in a scene %d; its child %d", n.parentNode != nil, [s entryWithIdentifier:@"n2" withClass:SCNNode.class] == n.childNodes.firstObject);
		SCNScene *one = [s sceneWithOptions:nil error:nil]; printf("; the scene's own %d", [one.rootNode childNodeWithName:n.name recursively:YES] == n);
		for (NSString *name in @[ @"c", @"l", @"m", @"a", @"scene" ]) for (Class c in @[ SCNCamera.class, SCNLight.class, SCNMaterial.class, SCNNode.class, SCNScene.class ]) if ([s entryWithIdentifier:name withClass:c]) printf(" %s %s", name.UTF8String, class_getName(c));
		puts("");
	});
	section("turned upright and in meters", ^{
		NSDictionary *o = @{ SCNSceneSourceConvertToYUpKey: @YES, SCNSceneSourceConvertUnitsToMetersKey: @1 };
		SCNScene *r = [source(nodes(@"<library_cameras><camera id=\"c\"><optics><technique_common><perspective><yfov>50</yfov><znear>10</znear><zfar>1000</zfar></perspective></technique_common></optics></camera></library_cameras><library_geometries><geometry id=\"g\"><mesh>" SQUARE @"<triangles count=\"1\">" INPUTS @"<p>0 0 0 1 0 1 2 0 2</p></triangles></mesh></geometry></library_geometries>",
			@"<node name=\"camera\"><translate>100 200 300</translate><rotate>1 0 0 90</rotate><instance_camera url=\"#c\"/></node><node name=\"mesh\"><translate>100 200 300</translate><scale>1 2 3</scale><instance_geometry url=\"#g\"/><node name=\"child\"><rotate>0 0 1 90</rotate></node></node>"), nil) sceneWithOptions:o error:nil];
		whole(r);
	});
	section("written and read again", ^{
		NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"finch-scenekit-" stringByAppendingString:NSUUID.UUID.UUIDString]]; NSURL *u = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:@"doc.dae"]];
		[NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:NO attributes:nil error:nil];
		SCNScene *s = [SCNScene scene]; [s setAttribute:[NSValue valueWithSCNVector3:SCNVector3Make(0, 0, 1)] forKey:SCNSceneUpAxisAttributeKey];
		SCNNode *a = [SCNNode node]; a.name = @"a b<&"; a.position = SCNVector3Make(1, 2, 3); a.scale = SCNVector3Make(1, 2, 1); [s.rootNode addChildNode:a];
		SCNNode *b = [SCNNode node]; b.camera = [SCNCamera camera]; b.camera.name = @"cam"; b.camera.fieldOfView = 50; [a addChildNode:b]; SCNNode *o = [SCNNode node]; o.camera = [SCNCamera camera]; o.camera.usesOrthographicProjection = YES; o.camera.orthographicScale = 3; [a addChildNode:o];
		for (NSString *type in @[ SCNLightTypeAmbient, SCNLightTypeOmni, SCNLightTypeDirectional, SCNLightTypeSpot ]) { SCNNode *l = [SCNNode node]; l.name = type; l.light = [SCNLight light]; l.light.type = type; l.light.color = [NSColor colorWithSRGBRed:1 green:.5 blue:.25 alpha:1]; l.light.spotOuterAngle = 30; [s.rootNode addChildNode:l]; }
		SCNVector3 points[4] = { { 0, 0, 0 }, { 1, 0, 0 }, { 1, 1, 0 }, { 0, 1, 0 } }; CGPoint uv[4] = { { 0, 0 }, { 1, 0 }, { 1, 1 }, { 0, 1 } }; float colors[16] = { 1, 0, 0, 1, 0, 1, 0, 1, 0, 0, 1, 1, 1, 1, 1, 1 };
		int triangles[6] = { 0, 1, 2, 0, 2, 3 }, strip[4] = { 0, 1, 3, 2 }, lines[4] = { 0, 1, 2, 3 };
#define ELEMENT(x, type, n) [SCNGeometryElement geometryElementWithData:[NSData dataWithBytes:x length:sizeof x] primitiveType:type primitiveCount:n bytesPerIndex:4]
		SCNGeometry *g = [SCNGeometry geometryWithSources:@[ [SCNGeometrySource geometrySourceWithVertices:points count:4], [SCNGeometrySource geometrySourceWithTextureCoordinates:uv count:4], [SCNGeometrySource geometrySourceWithData:[NSData dataWithBytes:colors length:sizeof colors] semantic:SCNGeometrySourceSemanticColor vectorCount:4 floatComponents:YES componentsPerVector:4 bytesPerComponent:4 dataOffset:0 dataStride:16] ]
			elements:@[ ELEMENT(triangles, SCNGeometryPrimitiveTypeTriangles, 2), ELEMENT(strip, SCNGeometryPrimitiveTypeTriangleStrip, 2), ELEMENT(lines, SCNGeometryPrimitiveTypeLine, 2) ]];
		SCNMaterial *m = [SCNMaterial material]; m.name = @"mat"; m.lightingModelName = SCNLightingModelPhong; m.shininess = .25; m.diffuse.contents = [NSColor colorWithSRGBRed:1 green:.5 blue:.25 alpha:1]; m.specular.contents = [NSColor colorWithSRGBRed:.5 green:.5 blue:.5 alpha:1]; m.emission.contents = [NSColor colorWithSRGBRed:0 green:1 blue:0 alpha:1]; m.emission.intensity = .5; m.doubleSided = YES; m.transparency = .5;
		SCNMaterial *k = [SCNMaterial material]; k.lightingModelName = SCNLightingModelLambert; k.diffuse.contents = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:@"near.png"]]; k.diffuse.wrapS = SCNWrapModeRepeat; k.diffuse.wrapT = SCNWrapModeMirror; k.diffuse.minificationFilter = SCNFilterModeNearest; SCNMaterial *blinn = [SCNMaterial material]; blinn.lightingModelName = SCNLightingModelBlinn; blinn.shininess = .5; blinn.diffuse.contents = [NSColor colorWithSRGBRed:0 green:0 blue:1 alpha:1]; g.materials = @[ m, k, blinn ];
		[[NSData dataWithBytes:"x" length:1] writeToURL:k.diffuse.contents atomically:NO];
		SCNNode *n = [SCNNode nodeWithGeometry:g]; n.name = @"mesh"; [s.rootNode addChildNode:n]; SCNNode *again = [SCNNode nodeWithGeometry:g]; again.opacity = .5; again.hidden = YES; [s.rootNode addChildNode:again];
		SCNNode *morphed = [SCNNode nodeWithGeometry:g]; morphed.morpher = [SCNMorpher new]; SCNGeometry *form = [SCNGeometry geometryWithSources:@[ [SCNGeometrySource geometrySourceWithVertices:points count:4] ] elements:@[ ELEMENT(triangles, SCNGeometryPrimitiveTypeTriangles, 2) ]]; form.materials = @[]; morphed.morpher.targets = @[ form ]; [morphed.morpher setWeight:.5 forTargetAtIndex:0]; [s.rootNode addChildNode:morphed];
		float weights[8] = { 1, 0, .5, .5, 1, 0, .5, .5 }; unsigned short bones[8] = { 0, 0, 0, 1, 1, 0, 0, 1 }; SCNNode *one = [SCNNode node], *two = [SCNNode node]; one.name = @"one"; two.name = @"two"; [one addChildNode:two]; [s.rootNode addChildNode:one];
		SCNGeometrySource *w = [SCNGeometrySource geometrySourceWithData:[NSData dataWithBytes:weights length:sizeof weights] semantic:SCNGeometrySourceSemanticBoneWeights vectorCount:4 floatComponents:YES componentsPerVector:2 bytesPerComponent:4 dataOffset:0 dataStride:8];
		SCNGeometrySource *i = [SCNGeometrySource geometrySourceWithData:[NSData dataWithBytes:bones length:sizeof bones] semantic:SCNGeometrySourceSemanticBoneIndices vectorCount:4 floatComponents:NO componentsPerVector:2 bytesPerComponent:2 dataOffset:0 dataStride:4];
		SCNNode *skinned = [SCNNode nodeWithGeometry:g]; skinned.name = @"skinned"; skinned.skinner = [SCNSkinner skinnerWithBaseGeometry:g bones:@[ one, two ] boneInverseBindTransforms:@[ [NSValue valueWithSCNMatrix4:SCNMatrix4Identity], [NSValue valueWithSCNMatrix4:SCNMatrix4MakeTranslation(1, 2, 3)] ] boneWeights:w boneIndices:i]; [s.rootNode addChildNode:skinned];
		BOOL written = [s writeToURL:u options:nil delegate:nil progressHandler:^(float p, NSError *e, BOOL *stop) { printf(" %s%s", number(p), e ? "!" : ""); }]; printf(" written %d\n", written);
		whole([[SCNSceneSource sceneSourceWithData:[NSData dataWithContentsOfURL:u] options:nil] sceneWithOptions:nil error:nil]);
		printf("nowhere:"); written = [s writeToURL:[NSURL fileURLWithPath:[folder stringByAppendingPathComponent:@"none/a.dae"]] options:nil delegate:nil progressHandler:^(float p, NSError *e, BOOL *stop) { printf(" %s", number(p)); if (e) printf(" %s %ld", e.domain.UTF8String, (long)e.code); }]; printf(" written %d\n", written);
		[NSFileManager.defaultManager removeItemAtPath:folder error:nil];
	});
	section("progress", ^{
		SCNSceneSource *s = source(moving, nil); SCNScene *r = [s sceneWithOptions:nil statusHandler:^(float p, SCNSceneSourceStatus state, NSError *e, BOOL *stop) { printf(" (%s %ld %d)", number(p), (long)state, e != nil); }]; printf(" %d\n", r != nil);
	});
	section("what is refused", ^{
		NSDictionary *all = @{ @"another root": @"<a/>", @"not closed": @"<COLLADA><a>", @"no scene": HEAD ASSET @"</COLLADA>", @"no such scene": HEAD ASSET @"<scene><instance_visual_scene url=\"#x\"/></scene></COLLADA>", @"no name space": @"<COLLADA version=\"1.4.1\">" ASSET @"<library_visual_scenes><visual_scene id=\"scene\"><node id=\"a\"/></visual_scene></library_visual_scenes>" SHOWN };
		for (NSString *key in [all.allKeys sortedArrayUsingSelector:@selector(compare:)]) { NSError *e = nil; SCNScene *s = [source(all[key], nil) sceneWithOptions:nil error:&e]; printf(" %s: %d %lu %s %ld\n", key.UTF8String, s != nil, (unsigned long)s.rootNode.childNodes.count, e.domain.UTF8String, (long)e.code); }
	});
	return 0;
}
