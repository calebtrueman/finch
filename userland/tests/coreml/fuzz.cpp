// SPDX-License-Identifier: MIT OR Apache-2.0
// Damages models at random, then reads and runs them with the engine. Built with ASan and UBSan
// by fuzz.sh:  fuzz <rounds> <seed> <model.mlmodel, .mlpackage or .mlmodelc>...
// A <model>.in next to a model has its inputs. Each model has a process of its own; one that
// dies, or that takes longer than 20 seconds for a round, is reported with the round's number,
// and the fifth ends the run. Failures exit instead of aborting: the system would write a crash
// report for each.
#include "../../CoreML/engine/model.h"
#include <csignal>
#include <cstdio>
#include <fstream>
#include <random>
#include <sstream>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
using namespace cm;

extern "C" const char *__asan_default_options() {
    return "abort_on_error=0:exitcode=99:allocator_may_return_null=1:max_allocation_size_mb=512:detect_leaks=0";
}
extern "C" const char *__ubsan_default_options() { return "abort_on_error=0:exitcode=99:print_stacktrace=1"; }
static void quit(int signal) { _exit(100 + signal); }

static bool exists(const std::string &p) {
    struct stat st;
    return stat(p.c_str(), &st) == 0;
}
static std::vector<uint8_t> contents(const std::string &p) {
    std::ifstream f(p, std::ios::binary);
    return {std::istreambuf_iterator<char>(f), {}};
}

static Features inputs(const std::string &path) {
    static const std::map<std::string, DT> types{{"f32", DT::F32}, {"f16", DT::F16}, {"i32", DT::I32}, {"f64", DT::F64}};
    Features in;
    std::ifstream f(path);
    for (std::string l; std::getline(f, l);) {
        std::istringstream s(l);
        std::string name, kind, w;
        Shape shape;
        std::vector<std::string> v;
        s >> name >> kind;
        while (s >> w && w != ":") shape.push_back(std::stoll(w));
        while (s >> w) v.push_back(w);
        Feature x;
        if (kind == "int") x = Feature::of(static_cast<int64_t>(std::stoll(v[0])));
        else if (kind == "double") x = Feature::of(std::stod(v[0]));
        else if (kind == "str") x = Feature::of(v[0]);
        else if (kind == "bgra" || kind == "gray") {
            x.kind = Feature::Image;
            x.t = Tensor(DT::F32, {1, kind == "gray" ? 1 : 3, shape.at(1), shape.at(0)});
            for (int64_t i = 0; i < x.t.count(); i++) x.t.data<float>()[i] = static_cast<float>(i * 7 % 256);
        } else if (kind == "idict" || kind == "sdict") {
            std::vector<std::string> names;
            std::vector<int64_t> numbers;
            std::vector<double> values;
            for (size_t i = 0; i + 1 < v.size(); i += 2) {
                if (kind == "sdict") names.push_back(v[i]);
                else numbers.push_back(std::stoll(v[i]));
                values.push_back(std::stod(v[i + 1]));
            }
            int64_t n = static_cast<int64_t>(values.size());
            x = Feature::of(mil::Dict{kind == "sdict" ? Tensor::strings({n}, names) : Tensor::of<int64_t>({n}, numbers), Tensor::of<double>({n}, values)});
        } else {
            Tensor t(DT::F64, shape);
            for (size_t i = 0; i < v.size(); i++) t.data<double>()[i] = std::strtod(v[i].c_str(), nullptr);
            x = Feature::of(t.cast(types.at(kind)));
        }
        in[name] = x;
    }
    return in;
}

using Random = std::mt19937_64;
static const int64_t numbers[] = {0, 1, 2, 3, 4, 5, 7, 8, 10, 12, 16, 64, 1000, 65536, 1 << 20, INT32_MAX, int64_t(1) << 32, int64_t(1) << 40, INT64_MAX,
                                  -1, -2, -3, -5, INT32_MIN, INT64_MIN};
static int64_t number(Random &r) { return numbers[r() % (sizeof numbers / sizeof *numbers)]; }

// A protobuf message as a tree, so that a field can be changed and the lengths around it stay right
struct Node {
    uint64_t tag = 0, value = 0;             // value: of a varint or a fixed number
    std::vector<uint8_t> bytes;
    std::vector<Node> inside;                // if the bytes can be read as a message
};
static bool varint(const uint8_t *&p, const uint8_t *end, uint64_t &v) {
    v = 0;
    for (int shift = 0; p < end && shift < 64; shift += 7) {
        v |= static_cast<uint64_t>(*p & 0x7f) << shift;
        if (!(*p++ & 0x80)) return true;
    }
    return false;
}
static bool read(const uint8_t *p, const uint8_t *end, std::vector<Node> &to, int depth = 0) {
    if (depth > 40) return false;
    while (p < end) {
        Node n;
        if (!varint(p, end, n.tag) || !(n.tag >> 3) || n.tag >> 32) return false;
        size_t fixed = (n.tag & 7) == 1 ? 8 : (n.tag & 7) == 5 ? 4 : 0;
        if ((n.tag & 7) == 0) {
            if (!varint(p, end, n.value)) return false;
        } else if (fixed) {
            if (static_cast<size_t>(end - p) < fixed) return false;
            memcpy(&n.value, p, fixed);
            p += fixed;
        } else if ((n.tag & 7) == 2) {
            uint64_t size;
            if (!varint(p, end, size) || size > static_cast<size_t>(end - p)) return false;
            n.bytes.assign(p, p + size);
            if (!read(p, p + size, n.inside, depth + 1)) n.inside.clear();
            p += size;
        } else return false;
        to.push_back(std::move(n));
    }
    return true;
}
static void put(std::vector<uint8_t> &b, uint64_t v) {
    for (; v > 0x7f; v >>= 7) b.push_back(static_cast<uint8_t>(v | 0x80));
    b.push_back(static_cast<uint8_t>(v));
}
static std::vector<uint8_t> written(const std::vector<Node> &nodes) {
    std::vector<uint8_t> b;
    for (auto &n : nodes) {
        put(b, n.tag);
        int wire = n.tag & 7;
        if (wire == 0) put(b, n.value);
        else if (wire == 2) {
            auto in = n.inside.empty() ? n.bytes : written(n.inside);
            put(b, in.size());
            b.insert(b.end(), in.begin(), in.end());
        } else b.insert(b.end(), reinterpret_cast<const uint8_t *>(&n.value), reinterpret_cast<const uint8_t *>(&n.value) + (wire == 1 ? 8 : 4));
    }
    return b;
}
static void everything(std::vector<Node> &nodes, std::vector<std::pair<std::vector<Node> *, size_t>> &all) {
    for (size_t i = 0; i < nodes.size(); i++) {
        all.push_back({&nodes, i});
        everything(nodes[i].inside, all);
    }
}
static void damageFields(std::vector<uint8_t> &b, Random &r) {
    for (uint64_t k = 1 + r() % 3; k--;) {
        std::vector<Node> tree;
        std::vector<std::pair<std::vector<Node> *, size_t>> all;
        if (!read(b.data(), b.data() + b.size(), tree)) return;
        everything(tree, all);
        if (all.empty()) return;
        auto [in, i] = all[r() % all.size()];
        Node &n = (*in)[i];
        uint64_t what = r() % 10;
        if (what == 0) in->erase(in->begin() + static_cast<ptrdiff_t>(i));
        else if (what == 1) in->insert(in->begin() + static_cast<ptrdiff_t>(r() % in->size()), Node(n));
        else if (what == 2) {
            auto [other, j] = all[r() % all.size()];
            Node copy = (*other)[j];
            if ((copy.tag & 7) == (n.tag & 7)) copy.tag = n.tag, n = copy;
        } else if (what == 3) std::swap(n, (*in)[r() % in->size()]);
        else if ((n.tag & 7) == 0) n.value = static_cast<uint64_t>(number(r));
        else if ((n.tag & 7) == 1) {
            double d = r() % 4 ? static_cast<double>(number(r)) : NAN;
            memcpy(&n.value, &d, sizeof d);
        } else if ((n.tag & 7) == 5) {
            float f = r() % 4 ? static_cast<float>(number(r)) : NAN;
            memcpy(&n.value, &f, sizeof f);
        } else if (n.inside.empty()) {
            // Text, packed numbers or weights
            if (n.bytes.empty() || r() % 4 == 0) n.bytes.resize(r() % 24);
            else if (r() % 4 == 0) n.bytes.resize(r() % n.bytes.size());
            else n.bytes[r() % n.bytes.size()] = static_cast<uint8_t>(number(r));
        } else {
            n.inside.clear();
            if (r() % 2) n.bytes.clear();
        }
        b = written(tree);
    }
}
static void damage(std::vector<uint8_t> &b, Random &r, bool text) {
    static const uint8_t odd[] = {0, 1, 2, 3, 4, 5, 8, 0x10, 0x20, 0x3f, 0x40, 0x7f, 0x80, 0x81, 0xc0, 0xfe, 0xff};
    static const char *const words[] = {"0", "1", "-1", "2", "5", "64", "4294967296", "9223372036854775807", "-9223372036854775808", "1e40", "nan",
                                        "true", "false", "int32", "fp16", "fp32", "string", "bool", "tensor", "[", "]", "(", ")", "<", ">", "{", "}", ",", "\"", "?", "x", "[]", "tuple<", "list<"};
    for (uint64_t k = 1 + r() % 4; k-- && !b.empty();) {
        size_t at = r() % b.size(), n = std::min<size_t>(1 + r() % 12, b.size() - at);
        auto here = b.begin() + static_cast<ptrdiff_t>(at);
        if (text && r() % 4) {
            // Replace the word or number that is here
            size_t from = at, to = at;
            auto word = [&](size_t i) { return isalnum(b[i]) || b[i] == '_' || b[i] == '.' || b[i] == '-'; };
            while (from > 0 && word(from - 1)) from--;
            while (to < b.size() && word(to)) to++;
            if (to == from) to++;
            std::string w = words[r() % (sizeof words / sizeof *words)];
            if (r() % 8 && (isdigit(b[from]) || b[from] == '-')) w = std::to_string(number(r));
            else if (r() % 4 && isalpha(b[from])) {
                // by another word of the program
                size_t i = r() % b.size(), j;
                while (i < b.size() && !isalpha(b[i])) i++;
                for (j = i; j < b.size() && word(j);) j++;
                if (j > i) w.assign(b.begin() + static_cast<ptrdiff_t>(i), b.begin() + static_cast<ptrdiff_t>(j));
            }
            b.erase(b.begin() + static_cast<ptrdiff_t>(from), b.begin() + static_cast<ptrdiff_t>(to));
            b.insert(b.begin() + static_cast<ptrdiff_t>(from), w.begin(), w.end());
            continue;
        }
        switch (r() % 8) {
        case 0: *here = static_cast<uint8_t>(r()); break;
        case 1: *here ^= static_cast<uint8_t>(1 << r() % 8); break;
        case 2: b.erase(here, here + static_cast<ptrdiff_t>(n)); break;
        case 3: {
            std::vector<uint8_t> copy(here, here + static_cast<ptrdiff_t>(n));
            b.insert(b.begin() + static_cast<ptrdiff_t>(r() % b.size()), copy.begin(), copy.end());
            break;
        }
        case 4: b.resize(at); break;
        default: *here = odd[r() % sizeof odd];
        }
    }
}

static void round(const std::vector<uint8_t> &model, const std::map<std::string, std::vector<uint8_t>> &weights, const std::string &folder, bool text,
                  const spec::ModelDescription *description, const Features &in, Random &r, bool whole, size_t counts[4]) {
    auto own = [](std::vector<uint8_t> v) { return std::make_shared<const std::vector<uint8_t>>(std::move(v)); };
    std::vector<uint8_t> m = model;
    std::map<std::string, std::vector<uint8_t>> w = weights;
    if (!whole) {
        if (!w.empty() && r() % 4 == 0) damage(std::next(w.begin(), static_cast<ptrdiff_t>(r() % w.size()))->second, r, false);
        else if (!text && r() % 8) damageFields(m, r);
        else damage(m, r, text);
    }
    size_t stage = 0;
    try {
        // Exactly as large as they are, so that reading beyond an end is noticed
        auto bytes = own(std::vector<uint8_t>(m.begin(), m.end()));
        mil::Blobs blobs(folder);
        for (auto &[path, b] : w) {
            auto o = own(b);
            blobs.add(path, {o->data(), o->size()}, o);
        }
        std::unique_ptr<Runner> runner;
        spec::Model parsed;
        if (text) runner = makeRunner(mil::fromText(reinterpret_cast<const char *>(bytes->data()), bytes->size(), blobs), *description, "");
        else {
            Wire wire(bytes->data(), bytes->size());
            spec::parse(wire, parsed);
            stage = 1;
            if (!parsed.description) fail("the model has no description");     // (as ModelFile.mm)
            if (parsed.mlProgram) runner = makeRunner(mil::fromSpec(*parsed.mlProgram, blobs), *parsed.description, "");
            else runner = makeRunner(parsed, folder, "", nullptr);
        }
        stage = 2;
        States states;
        for (auto &i : (parsed.description ? *parsed.description : *description).state) {
            auto *a = i.type && i.type->stateType && i.type->stateType->arrayType ? i.type->stateType->arrayType.get() : nullptr;
            if (a) states[i.name] = std::make_shared<mil::StateBox>(mil::StateBox{Tensor(arrayType(a->dataType), a->shape)});
        }
        runner->run(in, states);
        stage = 3;
    } catch (const std::exception &e) {
        if (whole) printf("  %s\n", e.what());
    }
    counts[stage]++;
}

int main(int argc, char **argv) {
    if (argc < 4) return fprintf(stderr, "fuzz <rounds> <seed> <model>...\n"), 2;
    int rounds = atoi(argv[1]), bad = 0;
    // (ASan has its own handlers for bad memory accesses)
    for (int s : {SIGABRT, SIGTRAP, SIGILL, SIGFPE, SIGALRM}) signal(s, quit);
    uint64_t seed = strtoull(argv[2], nullptr, 10);
    struct Shared { int round; size_t counts[4], whole[4]; };
    auto *shared = static_cast<Shared *>(mmap(nullptr, sizeof(Shared), PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANON, -1, 0));
    size_t total[4] = {};
    for (int i = 3; i < argc && bad < 5; i++) {
        std::string path = argv[i], base = path.substr(0, path.rfind('.')), folder;
        bool text = exists(path + "/model.mil");
        if (path.ends_with(".mlpackage")) {
            folder = path + "/Data/com.apple.CoreML";
            path = folder + "/model.mlmodel";
        } else if (text) folder = path, path += "/model.mil";
        else if (path.ends_with(".mlmodelc")) continue;
        if (!exists(path) || !exists(base + ".in")) continue;
        std::map<std::string, std::vector<uint8_t>> weights;
        if (!folder.empty() && exists(folder + "/weights/weight.bin")) weights["@model_path/weights/weight.bin"] = contents(folder + "/weights/weight.bin");
        *shared = {};
        for (int from = 0; from <= rounds && bad < 5;) {
            fflush(stdout);
            pid_t child = fork();
            if (!child) {
                auto model = contents(path);
                Features in = inputs(base + ".in");
                spec::ModelDescription description;
                if (text) {
                    auto data = contents(folder + "/coremldata.bin");
                    if (data.size() < 0x53) _exit(3);
                    uint32_t length;
                    memcpy(&length, data.data() + 0x4b, sizeof length);
                    Wire w(data.data() + 0x53, std::min<size_t>(data.size() - 0x53, length));
                    spec::parse(w, description);
                }
                for (int k = from; k <= rounds; k++) {
                    shared->round = k;
                    alarm(20);
                    Random r(seed * 1000003 + static_cast<uint64_t>(k));
                    round(model, weights, folder, text, &description, in, r, k == 0, k ? shared->counts : shared->whole);
                }
                fflush(stdout);
                _exit(0);
            }
            int status = 0;
            waitpid(child, &status, 0);
            if (!status) break;
            int code = WIFSIGNALED(status) ? 100 + WTERMSIG(status) : WEXITSTATUS(status);
            printf("%s: round %d %s %d\n", argv[i], shared->round, code > 100 ? "died of signal" : "exited with", code > 100 ? code - 100 : code);
            bad++;
            from = shared->round + 1;
        }
        if (!shared->whole[3]) printf("%s: doesn't run undamaged\n", argv[i]);
        for (int k = 0; k < 4; k++) total[k] += shared->counts[k];
    }
    printf("%zu models not read, %zu refused, %zu failed to run, %zu ran; %d crashes or hangs\n", total[0], total[1], total[2], total[3], bad);
    return bad != 0;
}
