// SPDX-License-Identifier: MIT OR Apache-2.0
// The kinds of models that need no interpreter: linear ones, trees, support vectors, and
// those that prepare features.
#include "simple.h"
#include <cmath>
#include <numeric>
#include <unordered_map>

namespace cm {

using Row = std::vector<double>;
using M = spec::Model;

// A runner from a function
template <class F> struct Calling : Runner {
    F f;
    explicit Calling(F g) : f(std::move(g)) {}
    Features run(const Features &in, const States &) const override { return f(in); }
};
template <class F> static std::unique_ptr<Runner> calling(F f) { return std::make_unique<Calling<F>>(std::move(f)); }

static const Feature &given(const Features &in, const std::string &name) {
    auto i = in.find(name);
    if (i == in.end() || i->second.kind == Feature::None) fail("Feature %s is required but not specified.", name.c_str());
    return i->second;
}
static void append(const Feature &f, Row &row) {
    switch (f.kind) {
    case Feature::Int: row.push_back(static_cast<double>(f.i)); break;
    case Feature::Double: row.push_back(f.d); break;
    case Feature::Array: case Feature::Sequence:
        if (f.t.type == DT::Str) fail("a feature isn't a number");
        for (int64_t i = 0; i < f.t.count(); i++) row.push_back(f.t.number(i));
        break;
    default: fail("a feature isn't a number");
    }
}
static Row numbers(const Features &in, const std::vector<std::string> &names) {
    Row row;
    // (one that isn't there counts for nothing, and so the length is wrong)
    for (auto &n : names) if (auto i = in.find(n); i != in.end() && i->second.kind != Feature::None) append(i->second, row);
    return row;
}
static void expect(size_t got, size_t want) {
    if (got != want) fail("Input feature length mismatch. Got features of length %zu expected length %zu", got, want);
}
static std::vector<std::string> namesOf(const std::vector<spec::FeatureDescription> &d) {
    std::vector<std::string> n;
    for (auto &f : d) n.push_back(f.name);
    return n;
}
static const std::string &only(const std::vector<std::string> &names, const char *what) {
    if (names.size() != 1) fail("the model has %zu %s instead of one", names.size(), what);
    return names[0];
}
template <class C> static Labels labelsOf(const C &c) {
    if (c.stringClassLabels) return Tensor::strings({static_cast<int64_t>(c.stringClassLabels->vector.size())}, c.stringClassLabels->vector);
    if (c.int64ClassLabels) return Tensor::of<int64_t>({static_cast<int64_t>(c.int64ClassLabels->vector.size())}, c.int64ClassLabels->vector);
    fail("a classifier has no class labels");
}
static double logistic(double x) { return 1 / (1 + exp(-x)); }
static double normalCDF(double x) { return 0.5 * erfc(-x / M_SQRT2); }
static void softmax(Row &x) {
    double top = *std::max_element(x.begin(), x.end()), sum = 0;
    for (auto &v : x) sum += v = exp(v - top);
    for (auto &v : x) v /= sum;
}
static Feature arrayOf(const Row &r) { return Feature::of(Tensor::of<double>({static_cast<int64_t>(r.size())}, r)); }
static Feature numberOrArray(const Row &r) { return r.size() == 1 ? Feature::of(r[0]) : arrayOf(r); }

// Linear models
template <class G> static std::pair<std::vector<Row>, Row> linear(const G &g) {
    std::vector<Row> weights;
    for (auto &w : g.weights) weights.push_back(w.value);
    if (weights.empty() || weights.size() != g.offset.size()) fail("a linear model's weights and offsets differ in number");
    for (auto &w : weights) if (w.size() != weights[0].size()) fail("a linear model's rows differ in length");
    return {weights, g.offset};
}
static Row scores(const std::vector<Row> &weights, const Row &offset, const Row &x) {
    expect(x.size(), weights[0].size());
    Row y = offset;
    for (size_t i = 0; i < y.size(); i++) for (size_t j = 0; j < x.size(); j++) y[i] += weights[i][j] * x[j];
    return y;
}

// Trees
struct Trees {
    struct Node { uint8_t behaviour; bool missing; int32_t yes, no; uint64_t feature; double value; uint32_t first, count; };
    std::vector<Node> nodes;
    std::vector<std::pair<uint32_t, double>> leaves;
    std::vector<int32_t> roots;
    Row base;
    explicit Trees(const std::unique_ptr<spec::TreeEnsembleParameters> &p) {
        if (!p) fail("a tree ensemble has no trees");
        base = p->basePredictionValue;
        if (base.empty()) base.assign(1, 0);
        if (p->numPredictionDimensions != base.size()) fail("a tree ensemble's base prediction has the wrong length");
        std::map<std::pair<uint64_t, uint64_t>, int32_t> at;
        if (p->nodes.size() > INT32_MAX) fail("a tree ensemble has too many nodes");
        for (size_t i = 0; i < p->nodes.size(); i++)
            if (!at.emplace(std::pair(p->nodes[i].treeId, p->nodes[i].nodeId), static_cast<int32_t>(i)).second) fail("a tree has a node twice");
        std::vector<int> parents(p->nodes.size());
        for (auto &n : p->nodes) {
            Node m{};
            if (n.nodeBehavior < 0 || n.nodeBehavior > 6) fail("a tree's node has an unknown behaviour");
            m.behaviour = static_cast<uint8_t>(n.nodeBehavior);
            if (n.nodeBehavior == 6) {
                m.first = static_cast<uint32_t>(leaves.size());
                m.count = static_cast<uint32_t>(n.evaluationInfo.size());
                for (auto &e : n.evaluationInfo) {
                    if (e.evaluationIndex >= base.size()) fail("a tree's leaf is about a class that doesn't exist");
                    leaves.push_back({static_cast<uint32_t>(e.evaluationIndex), e.evaluationValue});
                }
            } else {
                m.feature = n.branchFeatureIndex;
                m.value = n.branchFeatureValue;
                m.missing = n.missingValueTracksTrueChild;
                auto yes = at.find({n.treeId, n.trueChildNodeId}), no = at.find({n.treeId, n.falseChildNodeId});
                if (yes == at.end() || no == at.end()) fail("a tree's node has no child");
                m.yes = yes->second;
                m.no = no->second;
                // One parent each, and so no circles that a root leads to
                if (parents[static_cast<size_t>(m.yes)]++ || parents[static_cast<size_t>(m.no)]++) fail("a tree's node has two parents");
            }
            nodes.push_back(m);
        }
        std::map<uint64_t, int> perTree;
        for (size_t i = 0; i < nodes.size(); i++) {
            perTree[p->nodes[i].treeId] += !parents[i];
            if (!parents[i]) roots.push_back(static_cast<int32_t>(i));
        }
        for (auto &[tree, n] : perTree) if (n != 1) fail("a tree has %d roots", n);
    }
    Row run(const Row &x) const {
        Row y = base;
        for (int32_t r : roots) {
            const Node *n = &nodes[static_cast<size_t>(r)];
            while (n->behaviour != 6) {
                if (n->feature >= x.size()) fail("a tree asks for the feature %llu of %zu", n->feature, x.size());
                double v = x[n->feature];
                bool yes = false;
                if (v != v) yes = n->missing;
                else switch (n->behaviour) {
                case 0: yes = v <= n->value; break;
                case 1: yes = v < n->value; break;
                case 2: yes = v >= n->value; break;
                case 3: yes = v > n->value; break;
                case 4: yes = v == n->value; break;
                default: yes = v != n->value; break;
                }
                n = &nodes[static_cast<size_t>(yes ? n->yes : n->no)];
            }
            for (uint32_t i = 0; i < n->count; i++) y[leaves[n->first + i].first] += leaves[n->first + i].second;
        }
        return y;
    }
};

// Support vectors
struct Vectors {
    int kernel = 0;
    double gamma = 0, c = 0;
    int degree = 0;
    std::vector<std::vector<std::pair<int32_t, double>>> vectors;   // sparse: (index from 0, value)
    size_t dense = 0;                                               // the length, when all are dense
    template <class S> explicit Vectors(const S &s) {
        if (!s.kernel || !s.kernel->kernel_case) fail("a support vector machine has no kernel");
        auto &k = *s.kernel;
        kernel = k.kernel_case;
        if (kernel == 2) gamma = k.rbfKernel->gamma;
        else if (kernel == 3) gamma = k.polyKernel->gamma, c = k.polyKernel->c, degree = k.polyKernel->degree;
        else if (kernel == 4) gamma = k.sigmoidKernel->gamma, c = k.sigmoidKernel->c;
        if (s.sparseSupportVectors) for (auto &v : s.sparseSupportVectors->vectors) {
            auto &row = vectors.emplace_back();
            for (auto &n : v.nodes) {
                if (n.index < 1 || (!row.empty() && row.back().first >= n.index - 1)) fail("a support vector's indices aren't in order");
                row.push_back({n.index - 1, n.value});
            }
        } else if (s.denseSupportVectors) for (auto &v : s.denseSupportVectors->vectors) {
            if (dense && v.values.size() != dense) fail("the support vectors differ in length");
            dense = v.values.size();
            auto &row = vectors.emplace_back();
            for (size_t i = 0; i < v.values.size(); i++) row.push_back({static_cast<int32_t>(i), v.values[i]});
        }
    }
    Row kernels(const Row &x) const {
        if (dense) expect(x.size(), dense);
        Row out;
        for (auto &v : vectors) {
            double dot = 0;
            for (auto &[i, a] : v) if (static_cast<size_t>(i) < x.size()) dot += a * x[static_cast<size_t>(i)];
            if (kernel == 2) {
                // Added up difference by difference, which loses less than expanding the square
                double sum = 0;
                size_t j = 0;
                for (auto &[i, a] : v) {
                    auto n = static_cast<size_t>(i);
                    for (; j < n && j < x.size(); j++) sum += x[j] * x[j];
                    double b = n < x.size() ? x[n] : 0;
                    sum += (a - b) * (a - b);
                    j = n + 1;
                }
                for (; j < x.size(); j++) sum += x[j] * x[j];
                out.push_back(exp(-gamma * sum));
            } else out.push_back(kernel == 1 ? dot : kernel == 3 ? pow(gamma * dot + c, degree) : tanh(gamma * dot + c));
        }
        return out;
    }
};

// Class probabilities from those of each pair: r[i][j] is the probability of i out of {i, j}.
// (Wu, Lin and Weng, "Probability Estimates for Multi-class Classification by Pairwise
// Coupling", 2004, the second method: minimize the sum of (r_ji p_i - r_ij p_j)^2.)
static Row couple(const std::vector<Row> &r) {
    size_t k = r.size();
    std::vector<Row> q(k, Row(k));
    for (size_t i = 0; i < k; i++) for (size_t j = 0; j < k; j++) {
        if (i == j) continue;
        q[i][i] += r[j][i] * r[j][i];
        q[i][j] = -r[j][i] * r[i][j];
    }
    Row p(k, 1 / static_cast<double>(k)), qp(k);
    for (size_t round = 0; round < std::max<size_t>(100, k); round++) {
        double pqp = 0, worst = 0;
        for (size_t i = 0; i < k; i++) {
            qp[i] = std::inner_product(q[i].begin(), q[i].end(), p.begin(), 0.0);
            pqp += p[i] * qp[i];
        }
        for (double v : qp) worst = std::max(worst, fabs(v - pqp));
        if (worst < 0.005 / static_cast<double>(k)) break;
        for (size_t i = 0; i < k; i++) {
            double change = (pqp - qp[i]) / q[i][i], scale = 1 + change;
            p[i] += change;
            pqp = (pqp + change * (change * q[i][i] + 2 * qp[i])) / (scale * scale);
            for (size_t j = 0; j < k; j++) {
                qp[j] = (qp[j] + change * q[i][j]) / scale;
                p[j] /= scale;
            }
        }
    }
    return p;
}

static std::unique_ptr<Runner> svm(const spec::SupportVectorClassifier &s, const spec::ModelDescription &d, const std::vector<std::string> &in) {
    Vectors vectors(s);
    Labels labels = labelsOf(s);
    auto k = static_cast<size_t>(labels.count());
    std::vector<size_t> starts{0};
    for (auto n : s.numberOfSupportVectorsPerClass) {
        if (n < 0) fail("a class has a negative number of support vectors");
        starts.push_back(starts.back() + static_cast<size_t>(n));
    }
    size_t pairs = k * (k - 1) / 2;
    if (k < 2 || starts.size() != k + 1 || starts.back() != vectors.vectors.size() || s.rho.size() != pairs || s.coefficients.size() != k - 1)
        fail("a support vector classifier's parts don't fit together");
    std::vector<Row> alpha;
    for (auto &c : s.coefficients) {
        if (c.alpha.size() != starts.back()) fail("a support vector classifier has the wrong number of coefficients");
        alpha.push_back(c.alpha);
    }
    bool likely = s.probA.size() == pairs && s.probB.size() == pairs;
    if (!likely && (!s.probA.empty() || !s.probB.empty() || !d.predictedProbabilitiesName.empty())) fail("a support vector classifier has no probabilities");
    std::string name = d.predictedFeatureName, probabilities = d.predictedProbabilitiesName;
    Row rho = s.rho, a = s.probA, b = s.probB;
    return calling([=](const Features &f) {
        Row kv = vectors.kernels(numbers(f, in));
        std::vector<int> votes(k);
        std::vector<Row> r(k, Row(k));
        for (size_t i = 0, p = 0; i < k; i++) for (size_t j = i + 1; j < k; j++, p++) {
            double sum = -rho[p];
            for (size_t v = starts[i]; v < starts[i + 1]; v++) sum += alpha[j - 1][v] * kv[v];
            for (size_t v = starts[j]; v < starts[j + 1]; v++) sum += alpha[i][v] * kv[v];
            votes[sum > 0 ? i : j]++;
            if (likely) {
                r[i][j] = std::clamp(logistic(-(sum * a[p] + b[p])), 1e-7, 1 - 1e-7);
                r[j][i] = 1 - r[i][j];
            }
        }
        Features out;
        if (likely) {
            Row p = k == 2 ? Row{r[0][1], r[1][0]} : couple(r);
            spec::ModelDescription d2;
            d2.predictedFeatureName = name;
            d2.predictedProbabilitiesName = probabilities;
            classified(d2, labels, p, out);
        } else out[name] = labelAt(labels, std::max_element(votes.begin(), votes.end()) - votes.begin());
        return out;
    });
}

static Labels keysOf(const std::unique_ptr<spec::StringVector> &s, const std::unique_ptr<spec::Int64Vector> &i) {
    if (s) return Tensor::strings({static_cast<int64_t>(s->vector.size())}, s->vector);
    if (i) return Tensor::of<int64_t>({static_cast<int64_t>(i->vector.size())}, i->vector);
    fail("the model has no categories");
}
// Where each key is
struct Index {
    std::unordered_map<std::string, int64_t> strings;
    std::unordered_map<int64_t, int64_t> integers;
    bool text;
    explicit Index(const Labels &l) : text(l.type == DT::Str) {
        for (int64_t i = 0; i < l.count(); i++) {
            if (text) strings.emplace(l.strs()[static_cast<size_t>(i)], i);
            else integers.emplace(l.integer(i), i);
        }
    }
    int64_t find(const std::string &s) const { auto f = strings.find(s); return f == strings.end() ? -1 : f->second; }
    int64_t find(int64_t v) const { auto f = integers.find(v); return f == integers.end() ? -1 : f->second; }
    int64_t find(const Feature &f) const {
        if (text != (f.kind == Feature::String) || (!text && f.kind != Feature::Int)) fail("the input isn't of the categories' type");
        return text ? find(f.s) : find(f.i);
    }
};

// Each number of a feature, changed: f(value, its index, how many there are)
template <class F> static Feature each(const Feature &x, F f) {
    if (x.kind == Feature::Array) {
        Tensor y(DT::F64, x.t.shape);
        for (int64_t i = 0; i < y.count(); i++) y.data<double>()[i] = f(x.t.number(i), static_cast<size_t>(i));
        return Feature::of(y);
    }
    Row r;
    append(x, r);
    return Feature::of(f(r[0], size_t{0}));
}

static std::unique_ptr<Runner> imputer(const spec::Imputer &p, const std::string &in, const std::string &out) {
    using I = spec::Imputer;
    int what = p.ImputedValue_case, missing = p.ReplaceValue_case;
    Row values;
    if (p.imputedDoubleArray) values = p.imputedDoubleArray->vector;
    if (p.imputedInt64Array) values.assign(p.imputedInt64Array->vector.begin(), p.imputedInt64Array->vector.end());
    if (what == I::kImputedDoubleValue) values = {p.imputedDoubleValue};
    if (what == I::kImputedInt64Value) values = {static_cast<double>(p.imputedInt64Value)};
    double number = missing == I::kReplaceInt64Value ? static_cast<double>(p.replaceInt64Value) : missing == I::kReplaceDoubleValue ? p.replaceDoubleValue : NAN;
    std::string text = p.replaceStringValue, by = p.imputedStringValue;
    if (!what || what == I::kImputedStringDictionary || what == I::kImputedInt64Dictionary) fail("an imputer of dictionaries isn't supported");
    int64_t integer = p.imputedInt64Value;
    bool array = p.imputedDoubleArray || p.imputedInt64Array;
    return calling([=](const Features &f) {
        const Feature &x = given(f, in);
        Features o;
        if (what == I::kImputedStringValue) {
            if (x.kind != Feature::String) fail("the input isn't a string");
            o[out] = Feature::of(x.s == text ? by : x.s);
        } else if (x.kind == Feature::Int && what == I::kImputedInt64Value) o[out] = Feature::of(static_cast<double>(x.i) == number ? integer : x.i);
        else {
            // (one value for a whole array changes nothing in Apple's results)
            if (x.kind == Feature::Array && !array) {
                o[out] = x;
                return o;
            }
            if (x.kind == Feature::Array) expect(static_cast<size_t>(x.t.count()), values.size());
            o[out] = each(x, [&](double v, size_t i) { return v == number || (v != v && number != number) ? values[values.size() == 1 ? 0 : i] : v; });
        }
        return o;
    });
}

// Non-maximum suppression: boxes [n, 4] as (center x, center y, width, height), confidences [n, classes]
static std::unique_ptr<Runner> suppression(const spec::NonMaximumSuppression &p) {
    struct { std::string scores, boxes, iou, confidence, outScores, outBoxes; double iouDefault, confidenceDefault; bool perClass; } n{
        p.confidenceInputFeatureName, p.coordinatesInputFeatureName, p.iouThresholdInputFeatureName, p.confidenceThresholdInputFeatureName,
        p.confidenceOutputFeatureName, p.coordinatesOutputFeatureName, p.iouThreshold, p.confidenceThreshold, p.pickTop && p.pickTop->perClass};
    return calling([n](const Features &f) {
        const Tensor scores = given(f, n.scores).t.cast(DT::F64), boxes = given(f, n.boxes).t.cast(DT::F64);
        auto threshold = [&](const std::string &name, double missing) {
            auto i = f.find(name);
            if (i == f.end() || i->second.kind == Feature::None) return missing;
            Row r;
            append(i->second, r);
            if (r.size() != 1) fail("a threshold isn't one number");
            return r[0];
        };
        double iou = threshold(n.iou, n.iouDefault), least = threshold(n.confidence, n.confidenceDefault);
        if (scores.rank() != 2 || boxes.rank() != 2 || boxes.shape[1] != 4 || boxes.shape[0] != scores.shape[0] || !scores.shape[1])
            fail("the boxes and confidences have the wrong shapes");
        int64_t classes = scores.shape[1];
        struct Box { int64_t at, label; double score; };
        std::vector<Box> all, kept;
        for (int64_t i = 0; i < boxes.shape[0]; i++) {
            const double *s = scores.data<double>() + i * classes, *top = std::max_element(s, s + classes);
            if (*top >= least) all.push_back({i, top - s, *top});
        }
        std::stable_sort(all.begin(), all.end(), [](auto &a, auto &b) { return a.score > b.score; });
        auto overlap = [&](int64_t a, int64_t b) {
            const double *p = boxes.data<double>() + a * 4, *q = boxes.data<double>() + b * 4;
            double area = 1;
            for (int i = 0; i < 2; i++)
                area *= std::max(0.0, std::min(p[i] + p[i + 2] / 2, q[i] + q[i + 2] / 2) - std::max(p[i] - p[i + 2] / 2, q[i] - q[i + 2] / 2));
            double whole = p[2] * p[3] + q[2] * q[3] - area;
            return whole > 0 ? area / whole : 0;
        };
        for (auto &b : all) {
            bool keep = true;
            for (auto &k : kept) if ((!n.perClass || k.label == b.label) && overlap(k.at, b.at) > iou) { keep = false; break; }
            if (keep) kept.push_back(b);
        }
        auto count = static_cast<int64_t>(kept.size());
        Tensor s(DT::F64, {count, classes}), c(DT::F64, {count, 4});
        for (int64_t i = 0; i < count; i++) {
            std::copy_n(scores.data<double>() + kept[static_cast<size_t>(i)].at * classes, classes, s.data<double>() + i * classes);
            std::copy_n(boxes.data<double>() + kept[static_cast<size_t>(i)].at * 4, 4, c.data<double>() + i * 4);
        }
        return Features{{n.outScores, Feature::of(s)}, {n.outBoxes, Feature::of(c)}};
    });
}

static std::unique_ptr<Runner> neighbours(const spec::KNearestNeighborsClassifier &p, const spec::ModelDescription &d, const std::string &in) {
    if (!p.nearestNeighborsIndex || p.nearestNeighborsIndex->numberOfDimensions <= 0) fail("a nearest neighbour classifier has no index");
    auto size = static_cast<size_t>(p.nearestNeighborsIndex->numberOfDimensions);
    std::vector<std::vector<float>> samples;
    for (auto &s : p.nearestNeighborsIndex->floatSamples) {
        if (s.vector.size() != size) fail("a sample has the wrong length");
        samples.push_back(s.vector);
    }
    Labels labels;
    if (p.ClassLabels_case) labels = labelsOf(p);
    if ((labels ? static_cast<size_t>(labels.count()) : 0) != samples.size()) fail("there aren't as many labels as samples");
    Feature missing = p.DefaultClassLabel_case == 111 ? Feature::of(p.defaultInt64Label) : Feature::of(p.defaultStringLabel);
    int64_t k = p.numberOfNeighbors ? p.numberOfNeighbors->defaultValue : 1;
    if (k < 1) fail("a nearest neighbour classifier looks for no neighbours");
    bool inverse = p.WeightingScheme_case == 210;
    std::string label = d.predictedFeatureName, probabilities = d.predictedProbabilitiesName;
    return calling([=](const Features &f) {
        Row x = numbers(f, {in});
        expect(x.size(), size);
        Features out;
        if (samples.empty()) {
            out[label] = missing;
            if (!probabilities.empty()) fail("a nearest neighbour classifier without samples has no probabilities");
            return out;
        }
        std::vector<std::pair<double, int64_t>> near;
        for (size_t i = 0; i < samples.size(); i++) {
            double sum = 0;
            for (size_t j = 0; j < size; j++) sum += (x[j] - static_cast<double>(samples[i][j])) * (x[j] - static_cast<double>(samples[i][j]));
            near.push_back({sum, static_cast<int64_t>(i)});
        }
        size_t n = std::min(near.size(), static_cast<size_t>(k));
        std::partial_sort(near.begin(), near.begin() + static_cast<long>(n), near.end());
        // The labels in the order that they first come up in
        std::vector<int64_t> first;
        std::vector<double> weights;
        auto same = [&](int64_t a, int64_t b) {
            return labels.type == DT::Str ? labels.strs()[static_cast<size_t>(a)] == labels.strs()[static_cast<size_t>(b)] : labels.integer(a) == labels.integer(b);
        };
        std::vector<size_t> of(samples.size());
        for (size_t i = 0; i < samples.size(); i++) {
            size_t j = 0;
            while (j < first.size() && !same(first[j], static_cast<int64_t>(i))) j++;
            if (j == first.size()) {
                first.push_back(static_cast<int64_t>(i));
                weights.push_back(0);
            }
            of[i] = j;
        }
        double total = 0;
        for (size_t i = 0; i < n; i++) {
            double w = inverse ? 1 / (near[i].first + 1e-9) : 1;
            weights[of[static_cast<size_t>(near[i].second)]] += w;
            total += w;
        }
        for (auto &w : weights) w /= total;
        Labels unique;
        std::vector<std::string> s;
        std::vector<int64_t> v;
        for (auto i : first) if (labels.type == DT::Str) s.push_back(labels.strs()[static_cast<size_t>(i)]); else v.push_back(labels.integer(i));
        auto count = static_cast<int64_t>(first.size());
        spec::ModelDescription d2;
        d2.predictedFeatureName = label;
        d2.predictedProbabilitiesName = probabilities;
        classified(d2, labels.type == DT::Str ? Tensor::strings({count}, s) : Tensor::of<int64_t>({count}, v), weights, out);
        return out;
    });
}

std::unique_ptr<Runner> simpleRunner(const spec::Model &m) {
    static const spec::ModelDescription none;
    auto &d = m.description ? *m.description : none;
    auto in = namesOf(d.input), out = namesOf(d.output);
    std::string label = d.predictedFeatureName, probabilities = d.predictedProbabilitiesName;
    auto classify = [label, probabilities](const Labels &labels, const Row &p) {
        spec::ModelDescription d2;
        d2.predictedFeatureName = label;
        d2.predictedProbabilitiesName = probabilities;
        Features o;
        classified(d2, labels, p, o);
        return o;
    };
    switch (m.Type_case) {
    case M::kGlmRegressor: {
        auto [w, b] = linear(*m.glmRegressor);
        int after = m.glmRegressor->postEvaluationTransform;
        if (after < 0 || after > 2) fail("a linear model's transform isn't supported");
        return calling([=, w = w, b = b, y = only(out, "outputs")](const Features &f) {
            Row r = scores(w, b, numbers(f, in));
            for (auto &v : r) v = after == 1 ? logistic(v) : after == 2 ? normalCDF(v) : v;
            return Features{{y, numberOrArray(r)}};
        });
    }
    case M::kGlmClassifier: {
        auto &g = *m.glmClassifier;
        auto [w, b] = linear(g);
        Labels labels = labelsOf(g);
        auto k = static_cast<size_t>(labels.count());
        bool rest = g.classEncoding == 1, probit = g.postEvaluationTransform == 1;
        if (!(k == 2 && w.size() == 1) && ((probit && k != 2) || w.size() != (rest ? k : k - 1))) fail("a linear classifier has the wrong number of rows");
        return calling([=, w = w, b = b](const Features &f) {
            Row r = scores(w, b, numbers(f, in));
            if (k == 2 && r.size() == 1) {
                double p = probit ? normalCDF(r[0]) : logistic(r[0]);
                r = {1 - p, p};
            } else if (rest) {
                double sum = 0;
                for (auto &v : r) sum += v = probit ? normalCDF(v) : logistic(v);
                for (auto &v : r) v /= sum;
            } else {
                r.insert(r.begin(), 0);
                softmax(r);
            }
            return classify(labels, r);
        });
    }
    case M::kTreeEnsembleRegressor: {
        Trees trees(m.treeEnsembleRegressor->treeEnsemble);
        int after = m.treeEnsembleRegressor->postEvaluationTransform;
        if (after != 0 && after != 2) fail("a tree ensemble's transform isn't supported");
        return calling([=, y = only(out, "outputs")](const Features &f) {
            Row r = trees.run(numbers(f, in));
            if (after == 2) for (auto &v : r) v = logistic(v);
            return Features{{y, numberOrArray(r)}};
        });
    }
    case M::kTreeEnsembleClassifier: {
        Trees trees(m.treeEnsembleClassifier->treeEnsemble);
        int after = m.treeEnsembleClassifier->postEvaluationTransform;
        Labels labels = labelsOf(*m.treeEnsembleClassifier);
        auto k = static_cast<size_t>(labels.count());
        bool one = k == 2 && trees.base.size() == 1;
        if (after < 0 || after > 3 || (!one && trees.base.size() != k)) fail("a tree ensemble has the wrong number of classes");
        return calling([=](const Features &f) {
            Row r = trees.run(numbers(f, in));
            if (one && after) {
                double p = logistic(r[0]);
                r = {1 - p, p};
            } else if (one) r = {1 - r[0], r[0]};
            else if (after == 2) for (auto &v : r) v = logistic(v);
            else if (after) {
                softmax(r);
            }
            return classify(labels, r);
        });
    }
    case M::kSupportVectorRegressor: {
        auto &s = *m.supportVectorRegressor;
        Vectors v(s);
        Row a = s.coefficients ? s.coefficients->alpha : Row();
        if (a.size() != v.vectors.size()) fail("a support vector regressor has the wrong number of coefficients");
        return calling([=, rho = s.rho, y = only(out, "outputs")](const Features &f) {
            Row k = v.kernels(numbers(f, in));
            return Features{{y, Feature::of(std::inner_product(k.begin(), k.end(), a.begin(), -rho))}};
        });
    }
    case M::kSupportVectorClassifier: return svm(*m.supportVectorClassifier, d, in);
    case M::kKNearestNeighborsClassifier: return neighbours(*m.kNearestNeighborsClassifier, d, only(in, "inputs"));
    case M::kScaler: {
        Row shift = m.scaler->shiftValue, scale = m.scaler->scaleValue;
        return calling([=, x = only(in, "inputs"), y = only(out, "outputs")](const Features &f) {
            const Feature &v = given(f, x);
            if (v.kind == Feature::Array) for (auto *p : {&shift, &scale}) if (p->size() > 1) expect(static_cast<size_t>(v.t.count()), p->size());
            auto at = [](const Row &r, size_t i, double missing) { return r.empty() ? missing : r[r.size() == 1 ? 0 : i]; };
            return Features{{y, each(v, [&](double a, size_t i) { return at(scale, i, 1) * (a + at(shift, i, 0)); })}};
        });
    }
    case M::kNormalizer: {
        int norm = m.normalizer->normType;
        if (norm < 0 || norm > 2) fail("a normalizer's norm isn't supported");
        return calling([=, x = only(in, "inputs"), y = only(out, "outputs")](const Features &f) {
            const Feature &v = given(f, x);
            Row r;
            append(v, r);
            double z = norm ? 0 : -INFINITY;
            for (double a : r) z = norm == 0 ? std::max(z, a) : norm == 1 ? z + fabs(a) : z + a * a;
            if (norm == 2) z = sqrt(z);
            return Features{{y, each(v, [&](double a, size_t) { return z ? a / z : a; })}};
        });
    }
    case M::kImputer: return imputer(*m.imputer, only(in, "inputs"), only(out, "outputs"));
    case M::kOneHotEncoder: {
        auto &p = *m.oneHotEncoder;
        Labels keys = keysOf(p.stringCategories, p.int64Categories);
        return calling([=, index = Index(keys), sparse = p.outputSparse, ignore = p.handleUnknown == 1, x = only(in, "inputs"),
                        y = only(out, "outputs")](const Features &f) {
            int64_t at = index.find(given(f, x));
            if (at < 0 && !ignore) fail("MLOneHotEncoder: unknown category");
            Row r(static_cast<size_t>(keys.count()));
            if (at >= 0) r[static_cast<size_t>(at)] = 1;
            if (!sparse) return Features{{y, arrayOf(r)}};
            return Features{{y, Feature::of(at < 0 ? mil::Dict{Tensor(DT::I64, {0}), Tensor(DT::F64, {0})}
                                                   : mil::Dict{Tensor::of<int64_t>({1}, {at}), Tensor::of<double>({1}, {1})})}};
        });
    }
    case M::kDictVectorizer: {
        Labels keys = keysOf(m.dictVectorizer->stringToIndex, m.dictVectorizer->int64ToIndex);
        bool sparse = !d.output.empty() && d.output[0].type && d.output[0].type->dictionaryType;
        return calling([=, index = Index(keys), x = only(in, "inputs"), y = only(out, "outputs")](const Features &f) {
            const Feature &v = given(f, x);
            if (v.kind != Feature::Dictionary) fail("the input isn't a dictionary");
            Row r(static_cast<size_t>(keys.count())), found;
            std::vector<int64_t> at_;
            for (int64_t i = 0; i < v.dict.keys.count(); i++) {
                bool text = v.dict.keys.type == DT::Str;
                if (text != index.text) fail("the dictionary's keys are of the wrong type");
                int64_t at = text ? index.find(v.dict.keys.strs()[static_cast<size_t>(i)]) : index.find(v.dict.keys.integer(i));
                if (at < 0) continue;
                r[static_cast<size_t>(at)] = v.dict.values.number(i);
                at_.push_back(at);
                found.push_back(v.dict.values.number(i));
            }
            if (!sparse) return Features{{y, arrayOf(r)}};
            return Features{{y, Feature::of(mil::Dict{Tensor::of<int64_t>({static_cast<int64_t>(at_.size())}, at_), Tensor::of<double>({static_cast<int64_t>(at_.size())}, found)})}};
        });
    }
    case M::kFeatureVectorizer: {
        std::vector<std::pair<std::string, size_t>> columns;
        for (auto &c : m.featureVectorizer->inputList) columns.push_back({c.inputColumn, c.inputDimensions});
        return calling([=, y = only(out, "outputs")](const Features &f) {
            Row r;
            for (auto &[name, n] : columns) {
                const Feature &v = given(f, name);
                size_t before = r.size();
                if (v.kind == Feature::Dictionary) for (int64_t i = 0; i < v.dict.values.count(); i++) r.push_back(v.dict.values.number(i));
                else append(v, r);
                expect(r.size() - before, n);
            }
            return Features{{y, arrayOf(r)}};
        });
    }
    case M::kCategoricalMapping: {
        auto &c = *m.categoricalMapping;
        std::vector<std::string> strings;
        std::vector<int64_t> integers;
        if (c.stringToInt64Map) for (auto &[k, v] : c.stringToInt64Map->map) strings.push_back(k), integers.push_back(v);
        else if (c.int64ToStringMap) for (auto &[k, v] : c.int64ToStringMap->map) strings.push_back(v), integers.push_back(k);
        else fail("a categorical mapping has no map");
        bool text = c.stringToInt64Map != nullptr;
        auto n = static_cast<int64_t>(strings.size());
        Labels s = Tensor::strings({n}, strings), i = Tensor::of<int64_t>({n}, integers);
        Feature unknown;
        if (c.ValueOnUnknown_case) unknown = text ? Feature::of(c.int64Value) : Feature::of(c.strValue);
        return calling([=, index = Index(text ? s : i), x = only(in, "inputs"), y = only(out, "outputs")](const Features &f) {
            int64_t at = index.find(given(f, x));
            if (at < 0 && unknown.kind == Feature::None) fail("MLCategoricalMapping: Unknown input value.");
            return Features{{y, at < 0 ? unknown : labelAt(text ? i : s, at)}};
        });
    }
    case M::kArrayFeatureExtractor: {
        auto at = m.arrayFeatureExtractor->extractIndex;
        return calling([=, x = only(in, "inputs"), y = only(out, "outputs")](const Features &f) {
            Row v = numbers(f, {x}), r;
            for (auto i : at) {
                if (i >= v.size()) fail("the index %llu is out of the array's %zu values", i, v.size());
                r.push_back(v[i]);
            }
            return Features{{y, numberOrArray(r)}};
        });
    }
    case M::kNonMaximumSuppression: return suppression(*m.nonMaximumSuppression);
    case M::kIdentity: return calling([](const Features &f) { return f; });
    default: return nullptr;
    }
}

}  // namespace cm
