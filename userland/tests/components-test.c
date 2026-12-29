/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The Component Manager: components that this process registers for itself, their order, instances and calls. */
#include <Carbon/Carbon.h>
#include <dlfcn.h>
#include <stdio.h>
#include <unistd.h>

#define P(...) printf(__VA_ARGS__)
enum { kType = 'Fnch', kOther = 'Fnc2' };

static ComponentInstance opened, target;
static bool quiet;
static ComponentFunctionUPP add_upp, storage_upp;

static ComponentResult
add(long a, long b)
{
    P("    add %ld %ld\n", a, b);
    return (ComponentResult)(a + b);
}

static ComponentResult
with_storage(Handle storage, long a, long b, long c)
{
    P("    storage %s, %ld %ld %ld\n", storage ? "there" : "none", a, b, c);
    return 7;
}

/* Every call is printed, but for its pointers. */
static ComponentResult
routine(ComponentParameters *cp, Handle storage)
{
    if (!quiet)
        P("  [what %d flags %d size %d storage %d]\n", cp->what, cp->flags, cp->paramSize, storage != NULL);
    switch (cp->what) {
    case kComponentOpenSelect:
        opened = (ComponentInstance)cp->params[0];
        SetComponentInstanceStorage(opened, NewHandleClear(16));
        return noErr;
    case kComponentCloseSelect:
        if (!quiet)
            P("    same instance %d\n", (ComponentInstance)cp->params[0] == opened);
        if (storage)
            DisposeHandle(storage);
        return noErr;
    case kComponentCanDoSelect:
        if (!quiet)
            P("    asked for %ld\n", cp->params[1]);
        return cp->params[1] >= -6 && cp->params[1] <= 3 && cp->params[1] != 0;
    case kComponentVersionSelect:
        return 0x00020003;
    case kComponentRegisterSelect:
        return 0;
    case kComponentTargetSelect:
        target = (ComponentInstance)cp->params[1];
        return noErr;
    case kComponentUnregisterSelect:
        return noErr;
    case 1:
        return CallComponentFunction(cp, add_upp);
    case 2:
        return CallComponentFunctionWithStorage(storage, cp, storage_upp);
    case 3:
        SetComponentInstanceError(opened, -1234);
        return -1234;
    }
    return badComponentSelector;
}

static ComponentResult failing(ComponentParameters *cp, Handle storage) { return cp->what == kComponentOpenSelect ? -4321 : badComponentSelector; }

static Handle
text(const char *s)
{
    Handle h = NewHandle((Size)strlen(s) + 1);
    (*h)[0] = (char)strlen(s);
    memcpy(*h + 1, s, strlen(s));
    return h;
}

static Component
reg(OSType type, OSType sub, OSType maker, UInt32 flags, SInt16 global, const char *name)
{
    ComponentDescription d = {type, sub, maker, flags, 0};
    return RegisterComponent(&d, routine, global, name ? text(name) : NULL, name ? text("Information") : NULL, NULL);
}

static void
order(const char *what, OSType type, OSType sub, OSType maker, UInt32 flags, UInt32 mask)
{
    ComponentDescription d = {type, sub, maker, flags, mask};
    P("%s: %ld:", what, CountComponents(&d));
    Component c = NULL;
    for (int i = 0; i < 20 && (c = FindNextComponent(c, &d)); i++) {
        ComponentDescription found;
        Handle name = NewHandle(0);
        OSErr e = GetComponentInfo(c, &found, name, NULL, NULL);
        P(" %.*s/%.4s/%x%s", GetHandleSize(name) ? (*name)[0] : 0, *name + 1, (char *)&found.componentSubType, found.componentFlags, e ? "!" : "");
        DisposeHandle(name);
    }
    P("\n");
}

static ComponentResult
call(ComponentInstance ci, SInt16 what, UInt8 size, long a, long b, long c)
{
    struct {
        UInt8 flags, size;
        SInt16 what;
        UInt32 padding;
        long params[4];
    } p = {0, size, what, 0, {(long)ci, a, b, c}};
    return CallComponentDispatch((ComponentParameters *)&p);
}

/* A component that hands on what it's asked to another's instance. */
static ComponentInstance inner;

static ComponentResult
outer(ComponentParameters *cp, Handle storage)
{
    P("  <%d>\n", cp->what);
    return cp->what < 0 && cp->what != kComponentCanDoSelect ? noErr : DelegateComponentCall(cp, inner);
}

static void
more(void)
{
    P("== delegating, defaults, threads\n");
    ComponentDescription o = {kType, 'oute', 'Fnch', 0, 0}, none = {kType, 'null', 'Fnch', 0, 0};
    Component a = reg(kType, 'inne', 'Fnch', 0, 0, "inner"), b = RegisterComponent(&o, outer, 0, text("outer"), NULL, NULL);
    inner = OpenComponent(a);
    ComponentInstance ci = OpenComponent(b);
    P("can do %d\n", CallComponentCanDo(ci, 3));
    P("add %d\n", call(ci, 1, 24, 20, 22, 0));
    SetComponentInstanceError(ci, -5);
    P("error of the component %d, of the instance %d\n", GetComponentInstanceError((ComponentInstance)b), GetComponentInstanceError(ci));
    SetComponentRefcon((Component)ci, 77);
    P("through the instance %ld %ld %d\n", GetComponentRefcon(b), CountComponentInstances((Component)ci), GetComponentInfo((Component)ci, &o, NULL, NULL, NULL));
    P("called as an instance %x\n", CallComponentVersion((ComponentInstance)a));
    P("closed %d", CloseComponent(ci));
    P(" %d", CloseComponent(ci));
    P(" called %d\n", CallComponentVersion(ci));
    CloseComponent(inner);
    Component n = RegisterComponent(&none, NULL, 0, NULL, NULL, NULL);
    P("without a routine %d open %d\n", n != NULL, OpenAComponent(n, &ci));
    CSSetComponentsThreadMode(kCSAcceptThreadSafeComponentsOnlyMode);
    P("not safe %d\n", OpenAComponent(a, &ci));
    CSSetComponentsThreadMode(kCSAcceptAllComponentsMode);
    UnregisterComponent(a), UnregisterComponent(b), UnregisterComponent(n);

    Component m[7] = {reg(kOther, 'mmmm', 'Mmmm', 0, 0, "m"), reg(kOther, 'mmmm', 'Zzzz', 0, 0, "mz"), reg(kOther, 'mmmm', 'Aaaa', 0, 0, "ma"),
                      reg(kOther, 'mmmm', 'Mmmm', 5, 0, "m5"), reg(kOther, 'cccc', 'Mmmm', 0, registerComponentAfterExisting, "c"), reg(kOther, 'bbbb', 'Mmmm', 0, 0, "b"), NULL};
    order("in order", kOther, 0, 0, 0, 0);
    static const struct { int which; SInt16 flags; } defaults[] = {{1, 0}, {0, 1}, {1, 2}, {1, 3}, {4, 4}, {4, 7}, {5, 7}};
    for (int i = 0; i < 7; i++) {
        P("default %d", SetDefaultComponent(m[defaults[i].which], defaults[i].flags));
        order("", kOther, 0, 0, 0, 0);
    }
    m[6] = reg(kOther, 'mmmm', 'Mmmm', 0, 0, "new");
    order("another", kOther, 0, 0, 0, 0);
    for (int i = 0; i < 7; i++)
        UnregisterComponent(m[i]);
}

#pragma pack(push, 2)
struct thing {
    ComponentDescription cd;
    ResourceSpec code, name, info, icon;
    SInt32 version, flags;
    SInt16 family;
    SInt32 count;
    ComponentPlatformInfo platform;
};
#pragma pack(pop)

static OSStatus
swap(OSType domain, OSType type, SInt16 id, void *data, ByteCount length, Boolean native, void *context)
{
    if (native)
        P("  to the file: %d, %ld bytes, %ld\n", id, (long)length, (long)context);
    UInt8 *p = data;
    for (ByteCount i = 0; i + 1 < length; i += 2) {
        UInt8 byte = p[i];
        p[i] = p[i + 1];
        p[i + 1] = byte;
    }
    return noErr;
}

static void
in_a_file(void)
{
    P("== components in a file\n");
    CoreEndianFlipProc procedure = NULL;
    void *context = NULL;
    P("flippers: thng %d STR# %d unknown %d", CoreEndianGetFlipper('rsrc', 'thng', &procedure, &context), CoreEndianGetFlipper('rsrc', 'STR#', &procedure, &context),
      CoreEndianGetFlipper('rsrc', 'Fnch', &procedure, &context));
    P(" install %d", CoreEndianInstallFlipper('rsrc', 'Fnch', swap, (void *)7));
    P(" get %d", CoreEndianGetFlipper('rsrc', 'Fnch', &procedure, &context));
    P(" %d %ld\n", procedure == swap, (long)context);
    UInt8 bytes[70];
    static const OSType types[] = {'thng', 'thga', 'STR#', 'MBAR', 'vers', 'FREF', 'SIZE', 'TEXT', 'STR ', 'none'};
    for (int i = 0; i < 10; i++) {
        for (int k = 0; k < 70; k++)
            bytes[k] = (UInt8)k;
        if (types[i] == 'MBAR')
            bytes[1] = 34, bytes[0] = 0;
        ByteCount n = types[i] == 'thga' ? 64 : 70;
        P("%.4s %d:", (char *)&types[i], CoreEndianFlipData('rsrc', types[i], 1, bytes, n, false) != noErr && types[i] != 'thng');
        for (ByteCount k = 0; k < n; k++)
            P(" %d", bytes[k]);
        P("\n");
    }

    char path[1024];
    snprintf(path, sizeof path, "%s/finch-components-%d.rsrc", getenv("TMPDIR") ?: "/tmp", getpid());
    FILE *made = fopen(path, "w");
    fclose(made);
    FSRef ref, parent;
    FSPathMakeRef((const UInt8 *)path, &ref, NULL);
    FSGetCatalogInfo(&ref, kFSCatInfoNone, NULL, NULL, NULL, &parent);
    unlink(path);
    UniChar name[256];
    CFStringRef leaf = CFStringCreateWithCString(NULL, strrchr(path, '/') + 1, kCFStringEncodingUTF8);
    CFStringGetCharacters(leaf, CFRangeMake(0, CFStringGetLength(leaf)), name);
    ResFileRefNum file = -1;
    P("create %d", FSCreateResourceFile(&parent, (UniCharCount)CFStringGetLength(leaf), name, 0, NULL, 0, NULL, &ref, NULL));
    P(" open %d\n", FSOpenResourceFile(&ref, 0, NULL, fsRdWrPerm, &file));
    UseResFile(file);
    for (SInt16 i = 1; i <= 2; i++) {
        struct thing thing = {{kType, i == 1 ? 'file' : 'x86 ', 'Fnch', 7, 0}, {'dlle', 1}, {'STR ', 1}, {'STR ', 2}, {0, 0}, 0x10002, componentHasMultiplePlatforms, 0, 1,
                              {7, {'dlle', 1}, i == 1 ? platformArm64NativeEntryPoint : platformX86_64NativeEntryPoint}};
        Handle h = NULL;
        PtrToHand(&thing, &h, sizeof thing);
        AddResource(h, 'thng', i, "\p");
    }
    Handle h = NULL, list = NULL, mine = NULL;
    PtrToHand("NoSuchEntry", &h, 12);
    AddResource(h, 'dlle', 1, "\p");
    AddResource(text("From a file"), 'STR ', 1, "\p");
    AddResource(text("About it"), 'STR ', 2, "\p");
    PtrToHand("\2\0\3one\3two", &list, 10);
    AddResource(list, 'STR#', 9, "\p");
    PtrToHand("abcdef", &mine, 6);
    AddResource(mine, 'Fnch', 5, "\p");
    UpdateResFile(file);
    P("in memory %.6s\n", *mine);
    CloseResFile(file);
    FSOpenResourceFile(&ref, 0, NULL, fsRdPerm, &file);
    UseResFile(file);
    mine = Get1Resource('Fnch', 5);
    P("read again %.6s", mine ? *mine : "none");
    char part[3] = "";
    ReadPartialResource(mine, 2, part, 2);
    P(", in the file %s\n", part);
    P("registered %d\n", RegisterComponentResourceFile(file, 0));
    order("found", kType, 'file', 0, 0, 0);
    order("not for this processor", kType, 'x86 ', 0, 0, 0);
    ComponentDescription looking = {kType, 'file', 0, 0, 0};
    Component c = FindNextComponent(NULL, &looking);
    ComponentInstance ci = NULL;
    P("open without its bundle %d\n", OpenAComponent(c, &ci));
    Str255 s = "";
    P("string %d", GetComponentIndString(c, s, 9, 2));
    P(" %.*s;", s[0], s + 1);
    P(" none %d %d\n", GetComponentIndString(c, s, 9, 3), GetComponentIndString(c, s, 8, 1));
    ResFileRefNum own = -1;
    P("its file %d", OpenAComponentResFile(c, &own));
    P(" %d", own > 0);
    P(" close %d\n", CloseComponentResFile(own));
    Handle r = NULL;
    P("resource %d", GetComponentResource(c, 'STR ', 2, &r));
    P(" %ld, public %d\n", r ? GetHandleSize(r) : -1, GetComponentPublicResource(c, 'STR ', 2, &r));
    P("unregister %d\n", UnregisterComponent(c));
    CloseResFile(file);
    unlink(path);
}

int
main(void)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    Dl_info info;
    dladdr((void *)RegisterComponentResource, &info);
    P("%s\n", info.dli_fname);

    add_upp = NewComponentFunctionUPP((ProcPtr)(void *)add, 0x3f0), storage_upp = NewComponentFunctionUPP((ProcPtr)(void *)with_storage, 0xfff0);
    P("mode %d", CSGetComponentsThreadMode());
    CSSetComponentsThreadMode(kCSAcceptThreadSafeComponentsOnlyMode);
    P(" %d", CSGetComponentsThreadMode());
    CSSetComponentsThreadMode(kCSAcceptAllComponentsMode);
    P(" %d\n", CSGetComponentsThreadMode());

    SInt32 seed = GetComponentListModSeed(), of_type = GetComponentTypeModSeed(kType);
    Component a = reg(kType, 'aaaa', 'Fnch', 1, 0, "A"), b = reg(kType, 'bbbb', 'Fnch', 2, 0, "B");
    P("registered %d %d; seeds moved %d %d\n", a != NULL, b != NULL, GetComponentListModSeed() != seed, GetComponentTypeModSeed(kType) != of_type);
    of_type = GetComponentTypeModSeed(kType);
    Component c = reg(kType, 'cccc', 'Fnch', 3, registerComponentAfterExisting, "C");
    P("seed of the type moved %d", GetComponentTypeModSeed(kType) != of_type);
    of_type = GetComponentTypeModSeed(kType);
    Component other = reg(kOther, 'aaaa', 'Fnch', 0, 0, NULL);
    P(", by another %d\n", GetComponentTypeModSeed(kType) != of_type);
    order("all", kType, 0, 0, 0, 0);
    order("aaaa", kType, 'aaaa', 0, 0, 0);
    order("flag 1", kType, 0, 0, 1, 1);
    order("flag 2 alone", kType, 0, 0, 2, 3);
    order("maker", kType, 0, 'none', 0, 0);
    order("any type", 0, 0, 'Fnch', 0, 0);
    Component z[4] = {reg(kType, 'zzzz', 'Fnch', 0, 0, "Z"), reg(kType, 'mmmm', 'Fnch', 0, 0, "M"), reg(kType, 'mmmm', 'Aaaa', 0, 0, "Ma"), reg(kType, 'mmmm', 'Zzzz', 0, registerComponentAfterExisting, "Mz")};
    order("four more", kType, 0, 0, 0, 0);
    for (int i = 0; i < 4; i++)
        UnregisterComponent(z[i]);
    order("without them", kType, 0, 0, 0, 0);
    Component again = reg(kType, 'aaaa', 'Fnch', 1, registerComponentNoDuplicates, "A2");
    P("a duplicate %d\n", again != NULL);
    again = reg(kType, 'aaaa', 'Fnch', 1, 0, "A3");
    P("and allowed %d\n", again != NULL);
    order("all", kType, 0, 0, 0, 0);
    P("unregister %d", UnregisterComponent(again));
    P(" again %d\n", UnregisterComponent(again));

    P("default %d\n", SetDefaultComponent(a, defaultComponentAnyFlagsAnyManufacturerAnySubType));
    order("all", kType, 0, 0, 0, 0);
    P("default %d\n", SetDefaultComponent(c, defaultComponentIdentical));
    order("all", kType, 0, 0, 0, 0);

    SetComponentRefcon(a, 0x123456789abL);
    P("refcon %lx %lx\n", GetComponentRefcon(a), GetComponentRefcon(b));

    ComponentInstance ci = NULL;
    P("open %d\n", OpenAComponent(a, &ci));
    P("instance %d, count %ld, storage %d\n", ci == opened, CountComponentInstances(a), GetComponentInstanceStorage(ci) != NULL);
    P("version %x\n", CallComponentVersion(ci));
    P("can do 1: %d\n", CallComponentCanDo(ci, 1));
    P("can do 9: %d\n", CallComponentCanDo(ci, 9));
    P("target %d", CallComponentTarget(ci, ci));
    P(" same %d\n", target == ci);
    P("register %d\n", CallComponentRegister(ci));
    P("unregister %d\n", CallComponentUnregister(ci));
    P("work function %d\n", CallComponentGetMPWorkFunction(ci, NULL, NULL));
    P("public resource %d\n", CallComponentGetPublicResource(ci, 'STR#', 1, NULL));
    P("add %d\n", call(ci, 1, 24, 3, 4, 0));
    P("storage %d\n", call(ci, 2, 32, 5, 6, 7));
    P("unknown %d\n", call(ci, 77, 0, 0, 0, 0));
    P("error %d\n", GetComponentInstanceError(ci));
    P("fails %d\n", call(ci, 3, 0, 0, 0, 0));
    P("error %d\n", GetComponentInstanceError(ci));
    P("then %d\n", GetComponentInstanceError(ci));

    ComponentInstance second = OpenComponent(a), third = NULL;
    P("second %d count %ld\n", second != NULL && second != ci, CountComponentInstances(a));
    P("capture %d\n", CaptureComponent(a, b) != NULL);
    order("all", kType, 0, 0, 0, 0);
    P("uncapture %d\n", UncaptureComponent(a));
    order("all", kType, 0, 0, 0, 0);
    P("unregister with instances %d\n", UnregisterComponent(a));
    P("close %d\n", CloseComponent(second));
    P("close %d\n", CloseComponent(ci));
    P("count %ld\n", CountComponentInstances(a));
    P("open the default %d\n", OpenADefaultComponent(kType, 'bbbb', &third));
    P("close %d\n", CloseComponent(third));
    P("none %d\n", OpenADefaultComponent('noNe', 0, &third));

    ComponentDescription fd = {kType, 'fail', 'Fnch', 0, 0};
    Component f = RegisterComponent(&fd, failing, 0, NULL, NULL, NULL);
    ComponentInstance fi = (ComponentInstance)1;
    P("a failing open %d", OpenAComponent(f, &fi));
    P(" %d count %ld\n", fi == NULL, CountComponentInstances(f));

    ComponentDescription d;
    Handle name = NewHandle(3), about = NewHandle(3), icon = NewHandle(3);
    P("info %d", GetComponentInfo(b, &d, name, about, icon));
    P(" %d %d %d %x\n", (int)GetHandleSize(name), (int)GetHandleSize(about), (int)GetHandleSize(icon), d.componentFlags);
    P("info of one without %d", GetComponentInfo(other, &d, name, about, icon));
    P(" %d %d %d\n", (int)GetHandleSize(name), (int)GetHandleSize(about), (int)GetHandleSize(icon));
    P("resolve %d\n", ResolveComponentAlias(b) == b);
    ResFileRefNum file = 99;
    P("its resources %d", OpenAComponentResFile(b, &file));
    P(" %d; %d; close %d %d\n", file, OpenComponentResFile(b), CloseComponentResFile(0), CloseComponentResFile(-1));
    Handle r = NULL;
    Str255 s = "\1x";
    P("resource %d", GetComponentResource(b, 'STR ', 1, &r));
    P(" public %d", GetComponentPublicResource(b, 'STR ', 1, &r));
    P(" string %d", GetComponentIndString(b, s, 1, 1));
    P(" public %d\n", GetComponentPublicIndString(b, s, 1, 1));
    P("nobody: count %ld", CountComponentInstances(NULL));
    P(" info %d", GetComponentInfo(NULL, &d, NULL, NULL, NULL));
    P(" refcon %ld", GetComponentRefcon(NULL));
    P(" error %d", GetComponentInstanceError(NULL));
    P(" close %d", CloseComponent(NULL));
    P(" unregister %d", UnregisterComponent(NULL));
    P(" open %d", OpenAComponent(NULL, &third));
    P(" default %d\n", SetDefaultComponent(NULL, 0));
    P("unregister %d %d %d %d\n", UnregisterComponent(b), UnregisterComponent(c), UnregisterComponent(other), UnregisterComponent(f));
    UnregisterComponent(a);
    ComponentDescription left = {kType, 0, 0, 0, 0};
    for (Component one; (one = FindNextComponent(NULL, &left));)
        UnregisterComponent(one);
    more();
    in_a_file();
    return 0;
}
