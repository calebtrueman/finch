#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
"""Translate LAPACK's ?laqz0-4 (the multishift QZ algorithm) from Fortran to C.

OpenBLAS ships C translations of LAPACK, but those of these 18 routines are empty. They are
written in a small subset of Fortran, which is all this handles: scalars and arrays
dimensioned (*), (n), (n, m) or (LD, *), IF, DO, DO WHILE, CYCLE, EXIT, GOTO, CALL and
assignments, to array sections too. Anything else is an error.

    laqz.py LAPACK_SRC_DIR > laqz.c
"""
import re
import sys

TOKEN = re.compile(r"\s*(?:(\d+\.\d*(?:[EDed][+-]?\d+)?|\d+[EDed][+-]?\d+)|(\d+)|('[^']*')|"
                   r"(\.(?:EQ|NE|LT|LE|GT|GE|AND|OR|NOT|TRUE|FALSE)\.)|([A-Za-z]\w*)|(\*\*|==|/=|<=|>=|[-+*/(),:<>=]))")
COMPARE = {".EQ.": "==", ".NE.": "!=", ".LT.": "<", ".LE.": "<=", ".GT.": ">", ".GE.": ">=",
           "<": "<", ">": ">", "<=": "<=", ">=": ">=", "==": "==", "/=": "!="}
RANK = {"integer": 0, "real_": 1, "cplx_": 2}


def tokenize(text):
    out, at = [], 0
    text = text.rstrip()
    while at < len(text):
        m = TOKEN.match(text, at)
        if not m:
            raise SyntaxError(f"cannot read {text[at:]!r}")
        out.append((m.lastindex, m.group(m.lastindex)))
        at = m.end()
    return out


class Routine:
    def __init__(self, lines, letter):
        self.letter, self.out, self.indent = letter, [], 1
        self.types, self.dims, self.args = {}, {}, []
        self.values, self.externs, self.temps = {}, {}, 0
        self.sections = None
        self.lines = lines

    # Expressions: each parse_* returns (type, C text, is it an lvalue).

    def expression(self, text):
        self.tokens, self.at = tokenize(text), 0
        result = self.parse_or()
        if self.at != len(self.tokens):
            raise SyntaxError(f"trailing text in {text!r}")
        return result

    def peek(self):
        return self.tokens[self.at][1].upper() if self.at < len(self.tokens) else None

    def take(self, want=None):
        kind, value = self.tokens[self.at]
        if want and value != want:
            raise SyntaxError(f"expected {want!r}, found {value!r}")
        self.at += 1
        return kind, value

    def parse_or(self):
        left = self.parse_and()
        while self.peek() == ".OR.":
            self.take()
            left = ("logical", f"({left[1]} || {self.parse_and()[1]})", False)
        return left

    def parse_and(self):
        left = self.parse_not()
        while self.peek() == ".AND.":
            self.take()
            left = ("logical", f"({left[1]} && {self.parse_not()[1]})", False)
        return left

    def parse_not(self):
        if self.peek() == ".NOT.":
            self.take()
            return ("logical", f"!{self.parse_not()[1]}", False)
        left = self.parse_sum()
        if self.peek() in COMPARE:
            operator = COMPARE[self.take()[1].upper()]
            return ("logical", f"({left[1]} {operator} {self.parse_sum()[1]})", False)
        return left

    def parse_sum(self):
        if self.peek() in ("-", "+"):
            sign = self.take()[1]
            t, c, _ = self.parse_product()
            left = (t, f"({sign}{c})", False)
        else:
            left = self.parse_product()
        while self.peek() in ("+", "-"):
            operator = self.take()[1]
            left = self.combine(left, operator, self.parse_product())
        return left

    def parse_product(self):
        left = self.parse_power()
        while self.peek() in ("*", "/"):
            operator = self.take()[1]
            left = self.combine(left, operator, self.parse_power())
        return left

    def parse_power(self):
        base = self.parse_primary()
        if self.peek() == "**":
            self.take()
            if self.take()[1] != "2":
                raise SyntaxError("only squares are handled")
            return (base[0], f"({base[1]} * {base[1]})", False)
        return base

    @staticmethod
    def combine(left, operator, right):
        return (max(left[0], right[0], key=RANK.__getitem__), f"({left[1]} {operator} {right[1]})", False)

    def arguments(self):
        """A parenthesised list; sections a:b come back as ('section', low, high)."""
        self.take("(")
        out = []
        while True:
            item = self.parse_or()
            if self.peek() == ":":
                self.take()
                item = ("section", item[1], self.parse_or()[1])
            out.append(item)
            if self.take()[1] == ")":
                return out

    def parse_primary(self):
        kind, value = self.take()
        if kind == 1:
            number = re.sub("[dD]", "e", value)
            return ("real_", f"R({number})", False)
        if kind == 2:
            return ("integer", value, False)
        if kind == 3:
            return ("char", '"' + value[1:-1] + '"', False)
        name = value.upper()
        if kind == 4:
            return ("logical", "1" if name == ".TRUE." else "0", False)
        if value == "(":
            inner = self.parse_or()
            if self.peek() == ",":  # a complex constant
                self.take()
                imaginary = self.parse_or()
                self.take(")")
                return ("cplx_", f"({inner[1]} + {imaginary[1]} * CI)", False)
            self.take(")")
            return (inner[0], f"({inner[1]})", False)
        if kind != 5:
            raise SyntaxError(f"unexpected {value!r}")
        if self.peek() == "(" and name not in self.dims:
            return self.function(name, self.arguments())
        return self.variable(name, self.arguments() if self.peek() == "(" else None)

    def variable(self, name, index):
        if name not in self.types:
            raise SyntaxError(f"undeclared {name}")
        t, c = self.types[name], name.lower()
        if name not in self.dims:
            if t == "char" or index:
                raise SyntaxError(f"unhandled use of {name}")
            return (t, f"(*{c})" if name in self.args else c, True)
        if index is None:
            return (t, c, "array")
        places, sectioned = [], False
        for item in index:
            if item[0] == "section":
                places.append(f"({item[1]}) + {next(self.sections)}")
                sectioned = True
            else:
                places.append(item[1])
        text = f"{c}[{places[0]} - 1"
        if len(places) == 2:
            text += f" + (({places[1]}) - 1) * (size_t){self.dims[name][0]}"
        text += "]"
        if self.sections is not None and not sectioned:
            # Fortran evaluates the right-hand side before storing any of it.
            self.temps += 1
            self.emit(f"{t} fixed{self.temps} = {text};")
            return (t, f"fixed{self.temps}", False)
        return (t, text, True)

    def function(self, name, args):
        types = [a[0] for a in args]
        code = [a[1] for a in args]
        if name in ("MAX", "MIN"):
            t = max(types, key=RANK.__getitem__)
            text = code[0]
            for other in code[1:]:
                text = f"{'I' if t == 'integer' else 'R'}{name}({text}, {other})"
            return (t, text, False)
        if name == "ABS":
            return ("real_" if types[0] == "cplx_" else types[0],
                    {"integer": "labs", "real_": "RABS", "cplx_": "CABS"}[types[0]] + f"({code[0]})", False)
        if name == "MOD":
            return ("integer", f"({code[0]} % {code[1]})", False)
        if name == "SQRT":
            return ("real_", f"RSQRT({code[0]})", False)
        if name in ("DBLE", "REAL"):
            return ("real_", f"(real_)({'CREAL' if types[0] == 'cplx_' else ''}({code[0]}))", False)
        if name == "INT":
            return ("integer", f"(integer)({'CREAL' if types[0] == 'cplx_' else ''}({code[0]}))", False)
        if name in ("CMPLX", "DCMPLX") and len(code) == 1:
            return ("cplx_", f"(cplx_)({code[0]})", False)
        if name in ("CONJG", "DCONJG"):
            return ("cplx_", f"CCONJ({code[0]})", False)
        if name not in self.types:
            raise SyntaxError(f"unknown function {name}")
        return (self.types[name], self.call(name, args), False)

    def call(self, name, args):
        passed = []
        for t, c, lvalue in args:
            if t == "char" or lvalue == "array":
                passed.append(f"(void *){c}")
            elif lvalue:
                passed.append(f"&{c}")
            else:
                passed.append(f"&({t}){{ {c} }}")
        result = self.types.get(name, "void")
        prototype = f"extern {result} {name.lower()}_({', '.join(['void *'] * len(args))});"
        if self.externs.setdefault(name, prototype) != prototype:
            raise SyntaxError(f"{name} called in two ways")
        return f"{name.lower()}_({', '.join(passed)})"

    # Statements.

    def emit(self, text):
        self.out.append("    " * self.indent + text)

    def declare(self, line):
        m = re.match(r"(DOUBLE PRECISION|REAL|COMPLEX\*16|COMPLEX|INTEGER|LOGICAL|CHARACTER)\b(.*)", line)
        if not m:
            return False
        t = {"DOUBLE PRECISION": "real_", "REAL": "real_", "COMPLEX*16": "cplx_", "COMPLEX": "cplx_",
             "INTEGER": "integer", "LOGICAL": "logical", "CHARACTER": "char"}[m.group(1)]
        rest = m.group(2).split("::")[-1]
        for item in re.findall(r"(\w+)\s*(\([^)]*\)|\*\s*\d+)?\s*(?:,|$)", rest):
            self.types[item[0]] = t
            if item[1]:
                self.dims[item[0]] = [d.strip() for d in item[1].strip("()* ").split(",")]
            elif t == "char":
                self.dims[item[0]] = ["1"]
        return True

    def assign(self, left, right):
        if ":" in left or re.fullmatch(r"\w+", left) and left in self.dims:
            return self.assign_section(left, right)
        target = self.expression(left)
        value = self.expression(right)
        c = value[1]
        if target[0] != "cplx_" and value[0] == "cplx_":
            c = f"CREAL({c})"
        self.emit(f"{target[1]} = {c};")
        if left == "RCOST":
            # ilaenv answers -1 to ISPEC 17, as macOS's does (whose ?laqz0 then divides by it and
            # crashes); 10 is what LAPACK's own IPARMQ says.
            self.emit("if (rcost <= 0) rcost = 10;")

    def assign_section(self, left, right):
        name = re.match(r"\w+", left).group()
        if self.types[name] == "char":  # JBCMPZ( 2:2 ) = WANTQ
            m = re.fullmatch(r"\w+\(\s*(\d)\s*:\s*\1\s*\)", left)
            self.emit(f"{name.lower()}[{m.group(1)} - 1] = *{right.lower()};")
            return
        if "(" in left:
            limits = re.findall(r"(\w[^:(),]*):([^:(),]*\w)", left)
            counts = [f"({self.expression(b)[1]}) - ({self.expression(a)[1]}) + 1" for a, b in limits]
        else:
            counts = self.dims[name]
            left += "( " + ", ".join(f"1:{d}" for d in counts) + " )"
        loops = [f"s{i}" for i in range(len(counts))]
        self.emit("{")
        self.indent += 1
        self.sections = iter(loops)
        target = self.expression(left)[1]
        self.sections = iter(loops)
        value = self.expression(right)[1]
        self.sections = None
        for loop, count in zip(loops, counts):
            self.emit(f"for (integer {loop} = 0; {loop} < {count}; ++{loop})")
            self.indent += 1
        self.emit(f"{target} = {value};")
        self.indent -= len(loops) + 1
        self.emit("}")

    def statement(self, line):
        m = re.match(r"(\d+)\s+(.*)", line)
        if m:
            self.emit(f"L{m.group(1)}:;")
            line = m.group(2)
        if re.match(r"(IMPLICIT|EXTERNAL|INTRINSIC)\b", line) or self.declare(line):
            return
        m = re.match(r"PARAMETER\s*\((.*)\)$", line)
        if m:
            for item in re.findall(r"(\w+)\s*=\s*(\([^)]*\)|[^,()]+)", m.group(1)):
                self.values[item[0]] = self.expression(item[1])[1]
            return
        m = re.match(r"IF\s*\(", line) or re.match(r"ELSE\s*IF\s*\(", line)
        if m:
            depth, end = 1, m.end()
            while depth:
                depth += {"(": 1, ")": -1}.get(line[end], 0)
                end += 1
            condition, rest = self.expression(line[m.end():end - 1])[1], line[end:].strip()
            if line.startswith("ELSE"):
                self.indent -= 1
                self.emit(f"}} else if ({condition}) {{")
                self.indent += 1
            else:
                self.emit(f"if ({condition}) {{")
                self.indent += 1
                if rest != "THEN":
                    self.statement(rest)
                    self.indent -= 1
                    self.emit("}")
            return
        if line == "ELSE":
            self.indent -= 1
            self.emit("} else {")
            self.indent += 1
        elif line in ("END IF", "END DO", "ENDIF", "ENDDO"):
            self.indent -= 1
            self.emit("}")
        elif line in ("CYCLE", "EXIT", "RETURN"):
            self.emit({"CYCLE": "continue;", "EXIT": "break;", "RETURN": "return;"}[line])
        elif re.match(r"GO\s*TO\b", line):
            self.emit(f"goto L{line.split()[-1]};")
        elif re.match(r"DO\s+WHILE\b", line):
            condition = self.expression(re.sub(r"DO\s+WHILE", "", line))[1]
            self.emit(f"while ({condition}) {{")
            self.indent += 1
        elif re.match(r"DO\s+\w+\s*=", line):
            name, bounds = re.match(r"DO\s+(\w+)\s*=(.*)", line).groups()
            bounds = [b.strip() for b in bounds.split(",")]
            step = int(bounds[2]) if len(bounds) == 3 else 1
            v = name.lower()
            self.emit(f"for (integer last_{v} = (({v} = {self.expression(bounds[0])[1]}), "
                      f"{self.expression(bounds[1])[1]}); {v} {'<=' if step > 0 else '>='} last_{v}; {v} += {step}) {{")
            self.indent += 1
        elif line.startswith("CALL "):
            m = re.match(r"CALL\s+(\w+)\s*(\(.*)", line)
            self.tokens, self.at = tokenize(m.group(2)), 0
            args = self.arguments()
            if m.group(1) == "XERBLA":
                self.emit(f"xerbla_({args[0][1]}, &(integer){{ {args[1][1]} }});")
            else:
                self.emit(self.call(m.group(1), args) + ";")
        else:
            # The = of an assignment is the one outside parentheses.
            depth = 0
            for at, c in enumerate(line):
                depth += {"(": 1, ")": -1}.get(c, 0)
                if c == "=" and depth == 0:
                    return self.assign(line[:at].strip(), line[at + 1:].strip())
            raise SyntaxError("unhandled statement")

    def translate(self):
        m = re.match(r"(?:RECURSIVE\s+)?SUBROUTINE\s+(\w+)\s*\((.*)\)$", self.lines[0])
        name, self.args = m.group(1), [a.strip() for a in m.group(2).split(",")]
        for line in self.lines[1:]:
            if re.match(r"END( SUBROUTINE.*)?$", line):
                break
            try:
                self.statement(line)
            except (SyntaxError, KeyError, AttributeError) as error:
                sys.exit(f"laqz.py: {name}: {line}: {error}")
        params = ", ".join(f"{self.types[a]} *{a.lower()}" for a in self.args)
        locals_ = []
        for v, t in self.types.items():
            if v in self.args or v in self.externs or v in ("LSAME", "ILAENV", "DLAMCH", "SLAMCH"):
                continue
            size = 1
            for d in self.dims.get(v, []):
                size *= int(d)
            start = f" = {self.values[v]}" if v in self.values else ""
            text = f"{t} {v.lower()}{f'[{size}]' if v in self.dims else ''}{start};"
            locals_.append(f"    {text}")
            if v in self.values:
                locals_.append(f"    (void){v.lower()};")
        # Dimensions such as LDA are arguments; a constant one stays a number.
        body = re.sub(r"\(size_t\)(LD\w+)", lambda k: f"(size_t)(*{k.group(1).lower()})", "\n".join(self.out))
        text = f"void {name.lower()}_({params})\n{{\n" + "\n".join(locals_) + f"\n{body}\n}}\n"
        return name, f"void {name.lower()}_({params});", self.externs, text


def statements(path):
    lines = []
    for line in open(path):
        line = line.rstrip("\n")
        if not line.strip() or line[0] in "*cC!" or line.lstrip().startswith("!"):
            continue
        if len(line) > 5 and line[5] not in " 0" and not line[:5].strip():
            lines[-1] += " " + line[6:].strip()
        else:
            lines.append(line.strip())
    return lines


PRELUDE = """/* Generated by userland/Accelerate/LAPACK/laqz.py from LAPACK 3.12's Fortran (BSD-3-Clause; the
   licence is in LAPACK's LICENSE); do not edit. */
#include <complex.h>
#include <math.h>
#include <stddef.h>
#include <stdlib.h>
#ifdef LAPACK_ILP64
typedef long integer;
#else
typedef int integer;
#endif
typedef integer logical;
#define CI _Complex_I
#define IMAX(a, b) ({ integer a_ = (a), b_ = (b); a_ > b_ ? a_ : b_; })
#define IMIN(a, b) ({ integer a_ = (a), b_ = (b); a_ < b_ ? a_ : b_; })
#define RMAX(a, b) ({ real_ a_ = (a), b_ = (b); a_ > b_ ? a_ : b_; })
#define RMIN(a, b) ({ real_ a_ = (a), b_ = (b); a_ < b_ ? a_ : b_; })
extern void xerbla_(const char *, const integer *);
"""
print(PRELUDE)
declared = set()
for letter in "sdcz":
    real = "float" if letter in "sc" else "double"
    f = "f" if real == "float" else ""
    print(f"""#define real_ {real}
#define cplx_ {real} _Complex
#define R(x) (({real})x)
#define RABS fabs{f}
#define RSQRT(x) sqrt{f}(x)
#define CABS cabs{f}
#define CREAL creal{f}
#define CCONJ conj{f}
""")
    routines = [Routine(statements(f"{sys.argv[1]}/{letter}laqz{number}.f"), letter).translate()
                for number in range(5 if letter in "sd" else 4)]
    externs = {}
    for _, _, used, _ in routines:
        externs.update(used)
    for own in routines:
        externs.pop(own[0], None)
    externs = {k: v for k, v in externs.items() if v not in declared}
    declared.update(externs.values())
    print("\n".join([externs[k] for k in sorted(externs)] + [r[1] for r in routines]))
    print("\n" + "\n".join(r[3] for r in routines))
    print("".join(f"#undef {m}\n" for m in ("real_", "cplx_", "R", "RABS", "RSQRT", "CABS", "CREAL", "CCONJ")))
