#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <limits.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import <ptrauth.h>
#import <stdlib.h>
#import <string.h>
// SPDX-License-Identifier: MIT OR Apache-2.0
// Reads class, protocol, property, and selector queries on standard input. For methods it
// asks a real instance where the class is a cluster, an alloc placeholder for init methods,
// and the runtime's instance-method table otherwise; "(no class)" marks a missing class.
// With FINCH_ROOT set, an answer that comes from an image outside of that folder is told too, as
// "@from IMAGE<tab>QUERY": Apple's libraries are in the process beside Finch's, and what only they
// have isn't Finch's. (Of a protocol, which any image that uses it has, each such image is told.)
// Built and run by tools/api-audit.sh and tools/api-coverage.py.
static id inst(NSString *c){
 NSDictionary *m=@{@"NSArray":@[@1],@"NSMutableArray":[NSMutableArray array],@"NSDictionary":@{@1:@2},@"NSMutableDictionary":[NSMutableDictionary dictionary],@"NSSet":[NSSet setWithObject:@1],@"NSMutableSet":[NSMutableSet set],@"NSOrderedSet":[NSOrderedSet orderedSetWithObject:@1],@"NSMutableOrderedSet":[NSMutableOrderedSet orderedSet],@"NSString":@"x",@"NSMutableString":[NSMutableString string],@"NSData":[NSData dataWithBytes:"a" length:1],@"NSMutableData":[NSMutableData data],@"NSNumber":@1,@"NSValue":[NSValue valueWithRange:NSMakeRange(0,1)],@"NSDate":[NSDate date],@"NSAttributedString":[[NSAttributedString alloc] initWithString:@"x"],@"NSMutableAttributedString":[[NSMutableAttributedString alloc] initWithString:@"x"],@"NSCharacterSet":[NSCharacterSet letterCharacterSet],@"NSURL":[NSURL URLWithString:@"http://a/b"],@"NSError":[NSError errorWithDomain:@"d" code:1 userInfo:nil],@"NSIndexSet":[NSIndexSet indexSetWithIndex:1],@"NSMutableIndexSet":[NSMutableIndexSet indexSet],@"NSLocale":[NSLocale currentLocale],@"NSCalendar":[NSCalendar currentCalendar],@"NSTimeZone":[NSTimeZone localTimeZone],@"NSDecimalNumber":[NSDecimalNumber one],@"NSUUID":[NSUUID UUID],@"NSFileManager":[NSFileManager defaultManager],@"NSBundle":[NSBundle mainBundle],@"NSProcessInfo":[NSProcessInfo processInfo],@"NSUserDefaults":[NSUserDefaults standardUserDefaults],@"NSIndexPath":[NSIndexPath indexPathWithIndex:1],@"NSCountedSet":[NSCountedSet set],@"NSTimer":[NSTimer timerWithTimeInterval:100 repeats:NO block:^(NSTimer*t){}],@"NSHashTable":[NSHashTable weakObjectsHashTable],@"NSMapTable":[NSMapTable strongToStrongObjectsMapTable],@"NSPointerArray":[NSPointerArray strongObjectsPointerArray],@"NSPipe":[NSPipe pipe],@"NSFileHandle":[NSFileHandle fileHandleWithNullDevice],@"NSTask":[NSTask new],@"NSURLSession":[NSURLSession sharedSession],@"NSNumberFormatter":[NSNumberFormatter new],@"NSDateFormatter":[NSDateFormatter new],@"NSFileWrapper":[[NSFileWrapper alloc] initDirectoryWithFileWrappers:@{}],@"NSRunLoop":[NSRunLoop currentRunLoop],@"NSPredicate":[NSPredicate predicateWithValue:YES],@"NSProgress":[NSProgress progressWithTotalUnitCount:1],@"NSPort":[NSPort port],@"NSDateComponents":[NSDateComponents new]};
 id value = m[c];
 if (value) return value;
 Class k = NSClassFromString(c);
 if ([c isEqualToString:@"CSSearchableItemAttributeSet"] || [c isEqualToString:@"CSImportExtension"])
  return [[k alloc] init];
 if ([c isEqualToString:@"NSUserActivity"])
  return ((id (*)(id, SEL, id))objc_msgSend)([k alloc], sel_registerName("initWithActivityType:"), @"org.finch.api-audit");
 return nil; }
static const char *root, *resolvedRoot;
static void *opened;
static BOOL ours(const char *image) {
 if (!root) return YES;
 return image && ((!strncmp(image, root, strlen(root)) && image[strlen(root)] == '/') || (!strncmp(image, resolvedRoot, strlen(resolvedRoot)) && image[strlen(resolvedRoot)] == '/'));
}
static const char *imageOf(const void *address) {
 Dl_info info; return dladdr(ptrauth_strip(address, ptrauth_key_asia), &info) ? info.dli_fname : "?";
}
/* Says so if the image isn't Finch's. */
static void from(const char *image, const char *query) { if (!ours(image)) printf("@from %s\t%s\n", image ?: "?", query); }
/* A class as Finch has it, should Apple's of the same name have been first. */
static Class classNamed(NSString *name) {
 Class k = NSClassFromString(name);
 if (k && !ours(class_getImageName(k)) && opened) {
  void *own = dlsym(opened, [@"OBJC_CLASS_$_" stringByAppendingString:name].UTF8String);
  if (own && ours(imageOf(own))) return (__bridge Class)own;
 }
 return k;
}
/* Protocols are plain pointers here: one that the runtime didn't choose isn't an object that can be retained. */
static struct objc_method_description (*describe)(const void *, SEL, BOOL, BOOL) = (void *)protocol_getMethodDescription;
static objc_property_t (*property)(const void *, const char *, BOOL, BOOL) = (void *)protocol_getProperty;
/* Every image's own copy of each protocol: the runtime gives out one of them, whoever's it is. */
static NSMutableDictionary<NSString *, NSMutableArray<NSArray *> *> *protocols;
static void readProtocols(void) {
 protocols = [NSMutableDictionary new];
 for (uint32_t i = 0; i < _dyld_image_count(); i++) {
  const char *segments[] = {"__DATA_CONST", "__DATA", "__DATA_DIRTY", "__AUTH_CONST"}, *image = _dyld_get_image_name(i);
  for (int j = 0; j < 4; j++) {
   unsigned long size = 0;
   const void *const *list = (const void *const *)getsectiondata((const struct mach_header_64 *)_dyld_get_image_header(i), segments[j], "__objc_protolist", &size);
   for (unsigned long k = 0; list && k < size / sizeof *list; k++) {
    /* (the name is after the isa; asked for it, the runtime writes, which it can't to the shared cache) */
    const char *name = ptrauth_strip(((const char *const *)list[k])[1], ptrauth_key_asda); if (!name) continue;
    if (!strncmp(name, "_Tt", 3) && ours(image)) name = protocol_getName((__bridge Protocol *)list[k]);
    NSString *key = @(name); if (!protocols[key]) protocols[key] = [NSMutableArray new];
    [protocols[key] addObject:@[@(image), [NSValue valueWithPointer:list[k]]]];
   }
  }
 }
}
/* Whether a protocol answers, by Finch's copies of it if there are any. */
static BOOL asked(const char *name, const char *query, BOOL (^does)(const void *)) {
 const void *any = (__bridge const void *)objc_getProtocol(name);
 if (!root) return any && does(any);
 BOOL found = NO, own = NO;
 for (NSArray *copy in protocols[@(name)]) if (ours([copy[0] UTF8String])) { own = YES; if (does([copy[1] pointerValue])) found = YES; }
 if (own) return found;
 if (!any || !does(any)) return NO;
 NSArray *copies = protocols[@(name)];
 if (!copies.count) from("?", query);
 for (NSArray *copy in copies) from([copy[0] UTF8String], query);
 return YES;
}
static BOOL protocolHasMethod(const void *p, SEL selector, BOOL instance) {
 return describe(p, selector, YES, instance).name ||
        describe(p, selector, NO, instance).name;
}

int main(int argc, char **argv){ @autoreleasepool{ setvbuf(stdout,0,_IONBF,0);
 void *image=0; if(argc>1 && !(image=dlopen(argv[1],RTLD_NOW|RTLD_GLOBAL))){ fprintf(stderr,"could not load %s: %s\n",argv[1],dlerror()); return 2; }
 char real[PATH_MAX]; opened=image; if((root=getenv("FINCH_ROOT"))){ resolvedRoot=realpath(root,real)?real:root; readProtocols(); }
 char buf[2048]; while(fgets(buf,sizeof(buf),stdin)){ buf[strcspn(buf,"\n")]=0;
  char kind[32]={0},c[512]={0},s[768]={0},extra[768]={0};
  int count=sscanf(buf,"%31s %511s %767s %767s",kind,c,s,extra);
  if(count>=2 && kind[0]==0x40){
   BOOL ok=NO; NSString *name=@(c);
   if(!strcmp(kind,"@class")) { Class k=classNamed(name); if((ok=k!=Nil)) from(class_getImageName(k),buf); }
   else if(!strcmp(kind,"@protocol")) ok=asked(c,buf,^BOOL(const void *p){ return YES; });
   else if(!strcmp(kind,"@protocol-method") && count>=3) { SEL wanted=sel_registerName(s+1); BOOL instance=s[0]!=0x2b; ok=asked(c,buf,^BOOL(const void *p){ return protocolHasMethod(p,wanted,instance); }); }
   else if(!strcmp(kind,"@protocol-property") && count>=4) { BOOL instance=extra[0]!=0x2b; NSString *named=@(s); ok=asked(c,buf,^BOOL(const void *p){ return property(p,named.UTF8String,YES,instance) || property(p,named.UTF8String,NO,instance); }); }
   else if(!strcmp(kind,"@symbol")){ char underscored[514]; void *symbol=dlsym(image,c); if(!symbol){ snprintf(underscored,sizeof(underscored),"_%s",c); symbol=dlsym(image,underscored); } if((ok=symbol!=0)) from(imageOf(symbol),buf); }
   if(!ok){ if(!strcmp(kind,"@class") || !strcmp(kind,"@protocol")) printf("%s %s\n",kind,c); else printf("%s %s %s %s\n",kind,c,s,extra); }
   continue;
  }
  if(sscanf(buf,"%127s %383s",c,s)!=2) continue;
  NSString *cls=@(c); Class k=classNamed(cls); if(!k){printf("%s %s (no class)\n",c,s);continue;}
  SEL sel=sel_registerName(s+1); BOOL ok; Class answers=s[0]==0x2b?object_getClass(k):k; if(getenv("TRACE")) fprintf(stderr,"%s %s\n",c,s);
  if(s[0]==0x2b) ok=class_respondsToSelector(object_getClass(k),sel); else if (class_respondsToSelector(k,sel)) ok=YES;
  /* (an initializer may be the placeholder's that alloc gives; WebKit's DOM classes can't be made so, and have -initEvent:...) */
  else if (!strncmp(s+1,"init",4)) { id a=[k alloc]; (void)CFBridgingRetain(a); ok=class_respondsToSelector(object_getClass(a),sel); if(ok) answers=object_getClass(a); else ok=class_respondsToSelector(k,sel); } else { id o=inst(cls); ok = o ? [o respondsToSelector:sel] : class_respondsToSelector(k,sel); if(o && class_respondsToSelector(object_getClass(o),sel)) answers=object_getClass(o); }
  if(!ok) printf("%s %s\n",c,s);
  else if(root){ const char *image=class_respondsToSelector(answers,sel)?imageOf((const void *)class_getMethodImplementation(answers,sel)):class_getImageName(k); if(!ours(image)) printf("@from %s\t%s %s\n",image,c,s); }
 }
 }}
