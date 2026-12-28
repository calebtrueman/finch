/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-loginwindow-test: the login window's screen (userland/shell/LoginWindow) on a headless
 * window server, over accounts of the test's own: it never sees the Mac's, nor PAM. This program
 * started again as "screen" is the login window; what the screen asks of the system it writes to
 * a file, a password as its length and whether it was the right one. Finch-only: compare with
 * loginwindow-test.expected.
 *
 *   finch-loginwindow-test SERVER [folder for pictures]
 */
#import "desktop-test.h"
#include <fcntl.h>
#import "../shell/LoginWindow/LoginWindow.h"

#pragma mark - The login window, with a system of its own

static struct login_person all[8];
static size_t count;
static FILE *said;
static const char *kRight = "correct horse battery"; /* the test's own, for accounts that don't exist */

static size_t
fake_people(struct login_person *out, size_t room)
{
    size_t n = MIN(room, count);
    memcpy(out, all, n * sizeof *out);
    return n;
}

static void fake_computer(char *out, size_t size) { strlcpy(out, "Drafting Table", size); }

static enum login_answer
fake_check(const char *name, const char *password)
{
    usleep(200000);
    fprintf(said, "check %s: %zu bytes, %s\n", name, strlen(password), strcmp(password, kRight) ? "wrong" : "right");
    return strcmp(password, kRight) ? LOGIN_WRONG : !strcmp(name, "wren") ? LOGIN_CLOSED : LOGIN_YES;
}

static void fake_begin(const char *name) { fprintf(said, "begin %s\n", name); }

static bool
fake_create(const char *full, const char *account, const char *password, const char *computer, char *error, size_t size)
{
    fprintf(said, "create \"%s\" as %s on \"%s\", the password %s\n", full, account, computer, strcmp(password, kRight) ? "wrong" : "right");
    if (!strcmp(account, "full")) {
        strlcpy(error, "no space left", size);
        return false;
    }
    count = 1;
    all[0].uid = 501;
    strlcpy(all[0].name, account, sizeof all[0].name);
    strlcpy(all[0].full, full, sizeof all[0].full);
    return true;
}

static bool fake_valid(const char *name) { return name[0] >= 'a' && name[0] <= 'z' && !strpbrk(name, " :A"); }

static void
fake_suggest(const char *full, char *out, size_t size)
{
    size_t n = 0;
    for (; *full && n + 1 < size; full++)
        if (isalpha(*full))
            out[n++] = (char)tolower(*full);
    out[n] = '\0';
}

static int
fake_power(bool restart)
{
    fprintf(said, "%s\n", restart ? "restart" : "shut down");
    return EBUSY;
}

static void fake_keep(const char *identifier) { fprintf(said, "the computer's keyboard is %s\n", identifier); }

/* Wren's is Night. (FINCH_TEST_NIGHT, for pictures: everyone's is the process's own.) */
bool FWSClaimRole(int32_t role);
static int fake_look(const char *name) { return getenv("FINCH_TEST_NIGHT") ? -1 : !strcmp(name, "wren"); }

static int
screen(int people, const char *file)
{
    static const char *const names[][2] = {{"robin", "Robin Example"}, {"wren", "Wren Example"}, {"jay", "Jay Example"}};
    said = fopen(file, "a");
    setlinebuf(said);
    bool lock = people < 0;
    FWSClaimRole(FWS_ROLE_LOGIN_WINDOW);
    for (count = 0; count < (size_t)(lock ? 1 : people); count++) {
        all[count].uid = 501 + (uid_t)count;
        strlcpy(all[count].name, names[count][0], sizeof all[count].name);
        strlcpy(all[count].full, names[count][1], sizeof all[count].full);
    }
    for (NSString *name in @[ @"wordmark", @"wordmark-dark" ]) { /* (the app has them in its bundle) */
        NSImage *mark = [[NSImage alloc] initWithContentsOfFile:[NSString stringWithFormat:@"branding/ui/%@@2x.png", name]];
        mark.size = NSMakeSize(mark.size.width / 2, mark.size.height / 2);
        [mark setName:name];
    }
    static const struct login_system fake = {fake_people, fake_computer, fake_check, fake_begin, fake_create, fake_valid, fake_suggest, fake_power, fake_look, fake_keep, false};
    static const struct login_system fake_lock = {.people = fake_people, .computer = fake_computer, .check = fake_check, .begin = fake_begin,
                                                  .look = fake_look, .unlocking = true};
    login_window_run(lock ? &fake_lock : &fake, NULL);
    return 0;
}

#pragma mark - The test

static NSString *file;
static NSUInteger read_already;

/* What the screen has asked of the system since the last time, once a line begins with `last`. */
static void
asked(const char *when, NSString *last)
{
    until(^BOOL {
      NSString *all = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL] ?: @"";
      NSRange line = all.length > read_already ? [[@"\n" stringByAppendingString:[all substringFromIndex:read_already]]
                                                     rangeOfString:[@"\n" stringByAppendingString:last]] : NSMakeRange(NSNotFound, 0);
      return line.location != NSNotFound && [all hasSuffix:@"\n"];
    });
    NSString *now = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL] ?: @"";
    printf("%s: %s", when, now.length > read_already ? [now substringFromIndex:read_already].UTF8String : "nothing\n");
    read_already = now.length;
}

static void
key(uint32_t code, unichar c, uint64_t modifiers)
{
    FWSEvent e = {.type = FWS_EVENT_KEY_DOWN, .key_code = code, .modifiers = modifiers, .length = 1, .characters = {c}, .unmodified = {c}};
    FWSPostEvent(&e);
    e.type = FWS_EVENT_KEY_UP;
    FWSPostEvent(&e);
    usleep(15000);
}

static void
type(NSString *s)
{
    for (NSUInteger i = 0; i < s.length; i++)
        key(0, [s characterAtIndex:i], 0);
}

/* A key by its code alone: what it types is the layout's. */
static void
press(uint32_t code)
{
    FWSEvent e = {.type = FWS_EVENT_KEY_DOWN, .key_code = code, .length = FWS_KEY_BY_LAYOUT};
    FWSPostEvent(&e);
    e.type = FWS_EVENT_KEY_UP;
    FWSPostEvent(&e);
    usleep(15000);
}

static void enter(void) { key(36, '\r', 0); }
static void tab(void) { key(48, '\t', 0); }

static BOOL
secure(void)
{
    FWSInputState st;
    return FWSGetInputState(&st) && (st.flags & FWS_INPUT_SECURE);
}

/* The screen below the strip, whose clock goes on. */
static NSData *
pixels(size_t *row)
{
    CGImageRef im = FWSCopyScreenImage();
    size_t bytes = CGImageGetBytesPerRow(im);
    NSData *d = CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(im)));
    CGImageRelease(im);
    if (row)
        *row = bytes;
    return [d subdataWithRange:NSMakeRange(48 * bytes, d.length - 48 * bytes)];
}

/* Whether what the server draws, and the sheet over it, are Night's, once they're as they should be. */
static void
night(const char *when, BOOL want)
{
    __block BOOL desk = NO, sheet = NO;
    until(^BOOL {
      size_t row;
      NSData *d = pixels(&row);
      const uint8_t *p = d.bytes;
      desk = p[(1190 - 48) * row + 40] < 128, sheet = p[(600 - 48) * row + (420 + 20) * 4] < 128;
      return desk == want && sheet == want;
    });
    printf("%s: the desktop is %s, the sheet %s\n", when, desk ? "Night's" : "Day's", sheet ? "Night's" : "Day's");
}

/* Whether secure input is on, once it's as it should be. */
static BOOL
secure_is(BOOL want)
{
    until(^BOOL { return secure() == want; });
    return secure();
}

static pid_t
start_screen(int people)
{
    char exe[4096], n[8];
    uint32_t size = sizeof exe;
    _NSGetExecutablePath(exe, &size);
    snprintf(n, sizeof n, "%d", people);
    char *args[] = {exe, "screen", n, (char *)file.fileSystemRepresentation, getenv("FINCH_TEST_NIGHT") ? "-AppleInterfaceStyle" : NULL, "Dark", NULL};
    pid_t p = 0;
    posix_spawn(&p, exe, NULL, NULL, args, environ);
    printf("%d people: the login window shows %d, secure input %d\n", people, shown(people < 0 ? @"Lock" : @"Login Window"), until(^BOOL { return secure(); }));
    usleep(300000);
    return p;
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        if (argc >= 4 && !strcmp(argv[1], "screen"))
            return screen(atoi(argv[2]), argv[3]);
        if (argc < 2)
            return 2;
        folder = argc > 2 ? @(argv[2]) : nil;
        pid_t server = start_desktop(argv[1]);
        file = [home stringByAppendingPathComponent:@"asked"];

        pid_t login = start_screen(3);
        picture(@"login.png");
        enter();
        /* the field with nothing in it, then with eight characters: seven don't look like that */
        NSData *none = pixels(NULL);
        type(@"iiiiiiii");
        key(51, 0x7f, 0);
        __block NSData *last = none;
        NSData * (^settled)(NSData *) = ^(NSData *not) { /* (and stays that for half a second) */
          __block int same = 0;
          until(^BOOL {
            usleep(80000);
            NSData *now = pixels(NULL);
            same = [now isEqual:last] && ![now isEqual:not] ? same + 1 : 0;
            last = now;
            return same == 5;
          });
          return last;
        };
        NSData *seven = settled(none);
        type(@"i");
        NSData *thin = settled(seven);
        key(53, 0x1b, 0);
        settled(thin);
        type(@"WWWWWWWW");
        printf("two passwords of a length look the same: %d\n", until(^BOOL { return [pixels(NULL) isEqual:thin]; }));
        picture(@"login-typed.png");
        enter();
        asked("a wrong password", @"check");
        secure_is(YES);
        usleep(400000);
        picture(@"login-refused.png");
        printf("after it: secure input %d\n", secure_is(YES));
        type(@"correct horse batterie");
        key(51, 0x7f, 0), key(51, 0x7f, 0);
        type(@"y");
        key(125, 0xF701, 0); /* down: another person, and nothing of what was typed for the first */
        type(@"éx");
        enter();
        asked("the second person, with what was typed for them only", @"check");
        usleep(400000);
        type(@(kRight));
        enter();
        asked("an account that can't log in", @"check");
        usleep(400000);
        picture(@"login-closed.png");
        night("the second person", YES);
        key(125, 0xF701, 0), key(125, 0xF701, 0); /* down twice: someone who isn't listed */
        night("someone else, after a person of Day", NO);
        type(@"heron");
        tab();
        type(@"wrong again");
        printf("the other account's password: secure input %d\n", secure_is(YES));
        enter();
        asked("an account that isn't listed", @"check");
        usleep(400000);
        picture(@"login-other.png");
        key(48, 0x19, NSEventModifierFlagShift); /* back to the name, and up to the people */
        key(126, 0xF700, 0), key(126, 0xF700, 0);
        usleep(200000);
        printf("a listed person again: secure input %d\n", secure_is(YES));
        tab(), tab();
        usleep(200000);
        printf("the keyboard is a button's: secure input %d\n", secure_is(NO));
        picture(@"login-focus.png");
        key(49, ' ', 0);
        asked("its button, by the keyboard", @"restart");
        usleep(400000);
        picture(@"login-power.png");
        tab(), tab();                 /* Shut Down, then the keyboard in the strip */
        usleep(300000);
        picture(@"login-keyboard.png");
        key(49, ' ', 0);
        BOOL (^menu)(const FWSWindowInfo *) = ^BOOL(const FWSWindowInfo *w) { return w->level > NSPopUpMenuWindowLevel && w->frame.height < 500; };
        printf("the keyboard's menu is over the login window: %d\n", until(^BOOL { return find(menu, NULL); }));
        key(125, 0xF701, 0), key(125, 0xF701, 0);
        usleep(300000);
        picture(@"login-keyboard-menu.png");
        enter();
        asked("French, by the keyboard", @"the computer's");
        usleep(300000);
        picture(@"login-keyboard-french.png");
        tab();                        /* the people */
        key(126, 0xF700, 0);
        usleep(200000);
        picture(@"login-people.png");
        tab();
        press(12), press(33), press(14), press(33), press(51); /* a, ê, and an accent that is deleted */
        enter();
        asked("a password typed in French, a and an accented e", @"check");
        usleep(400000);
        type(@(kRight));
        enter();
        asked("the first person, chosen with the keyboard", @"begin");
        int status = 0;
        waitpid(login, &status, 0);
        printf("the login window is done: %d, windows left %d\n", WIFEXITED(status) && !WEXITSTATUS(status),
               find(^BOOL(const FWSWindowInfo *w) { return !strcmp(w->title, "Login Window"); }, NULL));

        login = start_screen(-1);
        picture(@"lock.png");
        type(@"no");
        enter();
        asked("the lock, a wrong password", @"check");
        key(53, 0x1b, 0);
        key(12, 'q', NSEventModifierFlagCommand);
        key(13, 'w', NSEventModifierFlagCommand);
        usleep(300000);
        printf("Escape, Command-Q and Command-W: it's still there %d\n", waitpid(login, NULL, WNOHANG) == 0 && secure_is(YES));
        type(@(kRight));
        enter();
        asked("the right one", @"begin");
        waitpid(login, &status, 0);

        login = 0;
        char exe[4096], *args[] = {exe, "screen", "0", (char *)file.fileSystemRepresentation, getenv("FINCH_TEST_NIGHT") ? "-AppleInterfaceStyle" : NULL, "Dark", NULL};
        uint32_t size = sizeof exe;
        _NSGetExecutablePath(exe, &size);
        posix_spawn(&login, exe, NULL, NULL, args, environ);
        printf("no account yet: the form shows %d\n", shown(@"Login Window"));
        usleep(500000);
        picture(@"first-empty.png");
        type(@"Robin Example");
        tab(), tab();
        type(@"short");
        printf("in the password's field: secure input %d\n", secure_is(YES));
        enter();
        usleep(500000);
        picture(@"first-short.png");
        type(@(kRight));
        tab();
        type(@"correct horse batterx");
        enter();
        usleep(500000);
        picture(@"first-differ.png");
        type(@(kRight));
        tab();
        type(@(kRight));
        usleep(300000);
        picture(@"first-filled.png");
        enter();
        asked("the first account", @"create");
        usleep(600000);
        picture(@"first-made.png");
        type(@"no, this is it:");
        enter();
        /* typed on while it's being checked: for the field, once it's refused */
        type(@(kRight));
        enter();
        asked("its login, typed on while a wrong one was checked", @"begin");
        waitpid(login, &status, 0);

        kill(server, SIGTERM);
        waitpid(server, NULL, 0);
        [NSFileManager.defaultManager removeItemAtPath:home error:NULL];
    }
    return 0;
}
